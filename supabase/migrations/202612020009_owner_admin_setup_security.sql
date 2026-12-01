-- Owner Admin setup-code brute-force protection and private security audit log.
-- All writes are performed through service-role-only SECURITY DEFINER RPCs.
begin;

create table if not exists public.nexus3d_owner_admin_setup_rate_limits (
  auth_user_id uuid primary key references auth.users(id) on delete cascade,
  window_started_at timestamptz not null,
  attempt_count bigint not null check (attempt_count > 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.nexus3d_security_events (
  id uuid primary key default gen_random_uuid(),
  actor_auth_user_id uuid references auth.users(id) on delete set null,
  event_type text not null check (event_type in (
    'owner_admin_setup_attempt',
    'owner_admin_setup_rate_limited',
    'owner_admin_setup_code_rejected',
    'owner_admin_setup_code_accepted',
    'owner_admin_setup_claim_conflict'
  )),
  occurred_at timestamptz not null default now(),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object')
);

create index if not exists nexus3d_security_events_occurred_at_idx
  on public.nexus3d_security_events(occurred_at desc);
create index if not exists nexus3d_security_events_actor_time_idx
  on public.nexus3d_security_events(actor_auth_user_id, occurred_at desc);

alter table public.nexus3d_owner_admin_setup_rate_limits enable row level security;
alter table public.nexus3d_security_events enable row level security;
revoke all on public.nexus3d_owner_admin_setup_rate_limits from public, anon, authenticated;
revoke all on public.nexus3d_security_events from public, anon, authenticated;
grant select, insert, update, delete on public.nexus3d_owner_admin_setup_rate_limits to service_role;
grant select, insert, update, delete on public.nexus3d_security_events to service_role;

create or replace function public.consume_nexus3d_owner_admin_setup_attempt(
  p_auth_user_id uuid,
  p_max_attempts integer,
  p_window_seconds integer
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_count bigint;
  v_allowed boolean;
begin
  if p_auth_user_id is null
     or p_max_attempts not between 1 and 10
     or p_window_seconds not between 60 and 3600 then
    raise exception 'invalid_owner_admin_setup_rate_limit_request' using errcode = '22023';
  end if;

  insert into public.nexus3d_owner_admin_setup_rate_limits(
    auth_user_id, window_started_at, attempt_count, updated_at
  ) values (p_auth_user_id, v_now, 1, v_now)
  on conflict (auth_user_id) do update
     set window_started_at = case
           when public.nexus3d_owner_admin_setup_rate_limits.window_started_at
             <= v_now - make_interval(secs => p_window_seconds)
           then v_now
           else public.nexus3d_owner_admin_setup_rate_limits.window_started_at
         end,
         attempt_count = case
           when public.nexus3d_owner_admin_setup_rate_limits.window_started_at
             <= v_now - make_interval(secs => p_window_seconds)
           then 1
           else public.nexus3d_owner_admin_setup_rate_limits.attempt_count + 1
         end,
         updated_at = v_now
  returning attempt_count into v_count;

  v_allowed := v_count <= p_max_attempts;

  if v_allowed then
    insert into public.nexus3d_security_events(actor_auth_user_id, event_type, details)
    values (
      p_auth_user_id,
      'owner_admin_setup_attempt',
      jsonb_build_object('attempt_number', v_count, 'window_seconds', p_window_seconds)
    );
  elsif v_count = p_max_attempts + 1 then
    -- Log only the first blocked request in each window to avoid audit-log flooding.
    insert into public.nexus3d_security_events(actor_auth_user_id, event_type, details)
    values (
      p_auth_user_id,
      'owner_admin_setup_rate_limited',
      jsonb_build_object('attempt_limit', p_max_attempts, 'window_seconds', p_window_seconds)
    );
  end if;

  return v_allowed;
end;
$$;

create or replace function public.record_nexus3d_owner_admin_security_event(
  p_auth_user_id uuid,
  p_event_type text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_auth_user_id is null
     or p_event_type is null
     or p_event_type not in (
       'owner_admin_setup_code_rejected',
       'owner_admin_setup_code_accepted',
       'owner_admin_setup_claim_conflict'
     ) then
    raise exception 'invalid_owner_admin_security_event' using errcode = '22023';
  end if;

  insert into public.nexus3d_security_events(actor_auth_user_id, event_type)
  values (p_auth_user_id, p_event_type);
end;
$$;

revoke all on function public.consume_nexus3d_owner_admin_setup_attempt(uuid, integer, integer)
  from public, anon, authenticated;
grant execute on function public.consume_nexus3d_owner_admin_setup_attempt(uuid, integer, integer)
  to service_role;

revoke all on function public.record_nexus3d_owner_admin_security_event(uuid, text)
  from public, anon, authenticated;
grant execute on function public.record_nexus3d_owner_admin_security_event(uuid, text)
  to service_role;

commit;
