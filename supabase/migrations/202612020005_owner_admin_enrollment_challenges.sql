-- Owner Admin-issued, installation-bound automatic enrollment challenges.
-- Challenges are short-lived, single-use, and consumed atomically with registration.
begin;

create table if not exists public.nexus3d_auto_enrollment_challenges (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  installation_id uuid not null,
  created_by_admin_id uuid not null references public.nexus3d_admin_accounts(id) on delete restrict,
  code_hash text not null unique check (length(code_hash) = 64 and code_hash ~ '^[a-f0-9]{64}'),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  consumed_at timestamptz,
  constraint nexus3d_auto_enrollment_challenge_expiry
    check (expires_at > created_at and expires_at <= created_at + interval '10 minutes')
);

create index if not exists nexus3d_auto_enrollment_challenges_installation_recent_idx
  on public.nexus3d_auto_enrollment_challenges(installation_id, created_at desc);

alter table public.nexus3d_auto_enrollment_challenges enable row level security;
revoke all on public.nexus3d_auto_enrollment_challenges from public, anon, authenticated;
grant select, insert, update, delete on public.nexus3d_auto_enrollment_challenges to service_role;

create or replace function public.issue_nexus3d_auto_enrollment_challenge_atomically(
  p_workspace_id uuid,
  p_installation_id uuid,
  p_created_by_admin_id uuid,
  p_code_hash text
)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_expires_at timestamptz;
begin
  if p_workspace_id is null
     or p_installation_id is null
     or p_installation_id = '00000000-0000-0000-0000-000000000000'
     or p_created_by_admin_id is null
     or p_code_hash is null
     or length(p_code_hash) <> 64
     or p_code_hash !~ '^[a-f0-9]{64}$' then
    raise exception 'invalid_enrollment_challenge_request' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.nexus3d_admin_accounts a
     where a.id = p_created_by_admin_id
       and a.role = 'owner_admin'
       and a.status = 'active'
  ) then
    raise exception 'owner_admin_required' using errcode = '42501';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'enrollment_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize rate-limit checks for this target installation.
  perform pg_advisory_xact_lock(hashtextextended(p_installation_id::text, 0));

  -- Serialize the Owner Admin-wide quota too, including requests targeting
  -- different Installation IDs concurrently.
  perform pg_advisory_xact_lock(hashtextextended('admin:' || p_created_by_admin_id::text, 0));

  if (
    select count(*) from public.nexus3d_auto_enrollment_challenges c
     where c.installation_id = p_installation_id
       and c.created_at > now() - interval '30 minutes'
  ) >= 3 then
    raise exception 'enrollment_challenge_installation_rate_limited' using errcode = 'P0001';
  end if;

  if (
    select count(*) from public.nexus3d_auto_enrollment_challenges c
     where c.created_by_admin_id = p_created_by_admin_id
       and c.created_at > now() - interval '1 hour'
  ) >= 20 then
    raise exception 'enrollment_challenge_admin_rate_limited' using errcode = 'P0001';
  end if;

  v_expires_at := now() + interval '10 minutes';
  insert into public.nexus3d_auto_enrollment_challenges(
    workspace_id, installation_id, created_by_admin_id, code_hash, expires_at
  ) values (
    p_workspace_id, p_installation_id, p_created_by_admin_id, p_code_hash, v_expires_at
  );

  return v_expires_at;
end;
$$;

revoke all on function public.issue_nexus3d_auto_enrollment_challenge_atomically(uuid, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.issue_nexus3d_auto_enrollment_challenge_atomically(uuid, uuid, uuid, text)
  to service_role;

commit;
 then
    raise exception 'invalid_enrollment_challenge_request' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.nexus3d_admin_accounts a
     where a.id = p_created_by_admin_id
       and a.role = 'owner_admin'
       and a.status = 'active'
  ) then
    raise exception 'owner_admin_required' using errcode = '42501';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'enrollment_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize rate-limit checks for this target installation.
  perform pg_advisory_xact_lock(hashtextextended(p_installation_id::text, 0));

  -- Serialize the Owner Admin-wide quota too, including requests targeting
  -- different Installation IDs concurrently.
  perform pg_advisory_xact_lock(hashtextextended('admin:' || p_created_by_admin_id::text, 0));

  if (
    select count(*) from public.nexus3d_auto_enrollment_challenges c
     where c.installation_id = p_installation_id
       and c.created_at > now() - interval '30 minutes'
  ) >= 3 then
    raise exception 'enrollment_challenge_installation_rate_limited' using errcode = 'P0001';
  end if;

  if (
    select count(*) from public.nexus3d_auto_enrollment_challenges c
     where c.created_by_admin_id = p_created_by_admin_id
       and c.created_at > now() - interval '1 hour'
  ) >= 20 then
    raise exception 'enrollment_challenge_admin_rate_limited' using errcode = 'P0001';
  end if;

  v_expires_at := now() + interval '10 minutes';
  insert into public.nexus3d_auto_enrollment_challenges(
    workspace_id, installation_id, created_by_admin_id, code_hash, expires_at
  ) values (
    p_workspace_id, p_installation_id, p_created_by_admin_id, p_code_hash, v_expires_at
  );

  return v_expires_at;
end;
$$;

revoke all on function public.issue_nexus3d_auto_enrollment_challenge_atomically(uuid, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.issue_nexus3d_auto_enrollment_challenge_atomically(uuid, uuid, uuid, text)
  to service_role;

commit;
