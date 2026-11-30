-- Atomic per-installation API rate limits for public device endpoints.
-- One row per Installation ID + endpoint; concurrent calls serialize via UPSERT.
begin;

create table if not exists public.nexus3d_device_api_rate_limits (
  installation_id uuid not null,
  endpoint text not null check (endpoint in ('auto-register', 'presence', 'ingest-events', 'report-installation')),
  window_started_at timestamptz not null,
  request_count integer not null check (request_count > 0),
  updated_at timestamptz not null default now(),
  primary key (installation_id, endpoint)
);

alter table public.nexus3d_device_api_rate_limits enable row level security;
revoke all on public.nexus3d_device_api_rate_limits from public, anon, authenticated;
grant select, insert, update, delete on public.nexus3d_device_api_rate_limits to service_role;

create or replace function public.consume_nexus3d_device_api_rate_limit(
  p_installation_id uuid,
  p_endpoint text,
  p_max_requests integer,
  p_window_seconds integer
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_allowed boolean := false;
begin
  if p_installation_id is null
     or p_endpoint not in ('auto-register', 'presence', 'ingest-events', 'report-installation')
     or p_max_requests not between 1 and 1000
     or p_window_seconds not between 1 and 3600 then
    raise exception 'invalid_device_rate_limit_request' using errcode = '22023';
  end if;

  insert into public.nexus3d_device_api_rate_limits(
    installation_id, endpoint, window_started_at, request_count, updated_at
  ) values (
    p_installation_id, p_endpoint, v_now, 1, v_now
  )
  on conflict (installation_id, endpoint) do update
     set window_started_at = case
           when public.nexus3d_device_api_rate_limits.window_started_at
             <= v_now - make_interval(secs => p_window_seconds)
           then v_now
           else public.nexus3d_device_api_rate_limits.window_started_at
         end,
         request_count = case
           when public.nexus3d_device_api_rate_limits.window_started_at
             <= v_now - make_interval(secs => p_window_seconds)
           then 1
           else public.nexus3d_device_api_rate_limits.request_count + 1
         end,
         updated_at = v_now
  returning request_count <= p_max_requests into v_allowed;

  return v_allowed;
end;
$$;

revoke all on function public.consume_nexus3d_device_api_rate_limit(uuid, text, integer, integer)
  from public, anon, authenticated;
grant execute on function public.consume_nexus3d_device_api_rate_limit(uuid, text, integer, integer)
  to service_role;

commit;
