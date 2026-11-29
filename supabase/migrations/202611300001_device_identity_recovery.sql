-- Authenticated, one-time device identity recovery.
-- Stores only hashes of recovery grants and new installation credentials.
begin;

create table if not exists public.device_recovery_challenges (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.devices(id) on delete cascade,
  issued_by uuid not null references auth.users(id) on delete restrict,
  grant_hash text not null unique check (grant_hash ~ '^[a-f0-9]{64}$'),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  consumed_at timestamptz,
  check (expires_at > created_at)
);

create index if not exists device_recovery_challenges_device_idx
  on public.device_recovery_challenges(device_id, created_at desc);

create table if not exists public.device_recovery_audit (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.devices(id) on delete restrict,
  installation_id uuid not null,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  action text not null check (action in ('grant_issued', 'credential_rotated', 'grant_expired')),
  occurred_at timestamptz not null default now(),
  challenge_id uuid references public.device_recovery_challenges(id) on delete set null
);

create index if not exists device_recovery_audit_device_time_idx
  on public.device_recovery_audit(device_id, occurred_at desc);

alter table public.device_recovery_challenges enable row level security;
alter table public.device_recovery_audit enable row level security;
revoke all on public.device_recovery_challenges, public.device_recovery_audit
  from public, anon, authenticated;
grant select, insert, update, delete on public.device_recovery_challenges,
  public.device_recovery_audit to service_role;

create or replace function public.issue_nexus3d_device_recovery(
  p_installation_id uuid,
  p_issued_by uuid,
  p_grant_hash text
)
returns table(challenge_id uuid, device_record_id uuid, expires_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_device public.devices%rowtype;
  v_challenge_id uuid;
  v_expires_at timestamptz;
begin
  if p_installation_id is null or p_issued_by is null
     or p_grant_hash !~ '^[a-f0-9]{64}$' then
    raise exception 'invalid_recovery_request' using errcode = '22023';
  end if;

  select * into v_device
    from public.devices
   where installation_id = p_installation_id
   for update;

  if not found then
    raise exception 'device_not_found' using errcode = 'P0001';
  end if;
  if v_device.status = 'revoked' then
    raise exception 'installation_revoked' using errcode = 'P0001';
  end if;

  update public.device_recovery_challenges
     set consumed_at = now()
   where device_id = v_device.id
     and consumed_at is null;

  v_expires_at := now() + interval '5 minutes';
  insert into public.device_recovery_challenges(
    device_id, issued_by, grant_hash, expires_at
  ) values (
    v_device.id, p_issued_by, p_grant_hash, v_expires_at
  ) returning id into v_challenge_id;

  insert into public.device_recovery_audit(
    device_id, installation_id, actor_user_id, action, challenge_id
  ) values (
    v_device.id, v_device.installation_id, p_issued_by, 'grant_issued', v_challenge_id
  );

  return query select v_challenge_id, v_device.id, v_expires_at;
end;
$$;

revoke all on function public.issue_nexus3d_device_recovery(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.issue_nexus3d_device_recovery(uuid, uuid, text)
  to service_role;

create or replace function public.complete_nexus3d_device_recovery(
  p_grant_hash text,
  p_installation_id uuid,
  p_new_token_hash text
)
returns table(installation_id uuid, device_record_id uuid, device_status text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_challenge public.device_recovery_challenges%rowtype;
  v_device public.devices%rowtype;
  v_token public.device_tokens%rowtype;
begin
  if p_grant_hash !~ '^[a-f0-9]{64}
    raise exception 'invalid_recovery_request' using errcode = '22023';
  end if;

  -- Lock the device before the challenge, matching the issuance RPC lock order.
  -- This serializes simultaneous restores and avoids device/challenge deadlocks.
  select * into v_challenge
    from public.device_recovery_challenges
   where grant_hash = p_grant_hash;

  if not found then
    raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
  end if;

  select * into v_device
    from public.devices
   where id = v_challenge.device_id
   for update;

  if not found then
    raise exception 'installation_revoked_or_missing' using errcode = 'P0001';
  end if;

  select * into v_challenge
    from public.device_recovery_challenges
   where id = v_challenge.id
   for update;

  if v_challenge.consumed_at is not null then
    raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
  end if;
  if not exists (
    select 1 from public.devices d
     where d.id = v_challenge.device_id
       and d.installation_id = p_installation_id
  ) then
    raise exception 'recovery_device_mismatch' using errcode = 'P0001';
  end if;
  if v_challenge.expires_at <= now() then
    update public.device_recovery_challenges
       set consumed_at = now()
     where id = v_challenge.id;
    insert into public.device_recovery_audit(
      device_id, installation_id, actor_user_id, action, challenge_id
    )
    select d.id, d.installation_id, v_challenge.issued_by, 'grant_expired', v_challenge.id
      from public.devices d where d.id = v_challenge.device_id;
    raise exception 'recovery_grant_expired' using errcode = 'P0001';
  end if;

  if v_device.status = 'revoked' then
    raise exception 'installation_revoked_or_missing' using errcode = 'P0001';
  end if;

  select * into v_token
    from public.device_tokens
   where device_id = v_device.id
   for update;

  if not found then
    raise exception 'device_credential_missing' using errcode = 'P0001';
  end if;
  if v_token.revoked_at is not null then
    raise exception 'device_credential_revoked' using errcode = 'P0001';
  end if;

  update public.device_tokens
     set token_hash = p_new_token_hash
   where device_id = v_device.id;

  update public.devices
     set status = 'active',
         archived_at = null,
         last_seen_at = now(),
         presence_state = 'offline',
         presence_updated_at = null
   where id = v_device.id;

  update public.device_recovery_challenges
     set consumed_at = now()
   where id = v_challenge.id;

  insert into public.device_recovery_audit(
    device_id, installation_id, actor_user_id, action, challenge_id
  ) values (
    v_device.id, v_device.installation_id, v_challenge.issued_by,
    'credential_rotated', v_challenge.id
  );

  return query select v_device.installation_id, v_device.id, 'active'::text;
end;
$$;

revoke all on function public.complete_nexus3d_device_recovery(text, uuid, text)
  from public, anon, authenticated;
grant execute on function public.complete_nexus3d_device_recovery(text, uuid, text)
  to service_role;

commit;

     or p_installation_id is null
     or p_new_token_hash !~ '^[a-f0-9]{64}
    raise exception 'invalid_recovery_request' using errcode = '22023';
  end if;

  select * into v_challenge
    from public.device_recovery_challenges
   where grant_hash = p_grant_hash
   for update;

  if not found or v_challenge.consumed_at is not null then
    raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
  end if;
  if v_challenge.expires_at <= now() then
    update public.device_recovery_challenges
       set consumed_at = now()
     where id = v_challenge.id;
    insert into public.device_recovery_audit(
      device_id, installation_id, actor_user_id, action, challenge_id
    )
    select d.id, d.installation_id, v_challenge.issued_by, 'grant_expired', v_challenge.id
      from public.devices d where d.id = v_challenge.device_id;
    raise exception 'recovery_grant_expired' using errcode = 'P0001';
  end if;

  select * into v_device
    from public.devices
   where id = v_challenge.device_id
   for update;

  if not found or v_device.status = 'revoked' then
    raise exception 'installation_revoked_or_missing' using errcode = 'P0001';
  end if;

  select * into v_token
    from public.device_tokens
   where device_id = v_device.id
   for update;

  if not found then
    raise exception 'device_credential_missing' using errcode = 'P0001';
  end if;

  update public.device_tokens
     set token_hash = p_new_token_hash,
         revoked_at = null
   where device_id = v_device.id;

  update public.devices
     set status = 'active',
         archived_at = null,
         last_seen_at = now(),
         presence_state = 'offline',
         presence_updated_at = null
   where id = v_device.id;

  update public.device_recovery_challenges
     set consumed_at = now()
   where id = v_challenge.id;

  insert into public.device_recovery_audit(
    device_id, installation_id, actor_user_id, action, challenge_id
  ) values (
    v_device.id, v_device.installation_id, v_challenge.issued_by,
    'credential_rotated', v_challenge.id
  );

  return query select v_device.installation_id, v_device.id, 'active'::text;
end;
$$;

revoke all on function public.complete_nexus3d_device_recovery(text, text)
  from public, anon, authenticated;
grant execute on function public.complete_nexus3d_device_recovery(text, text)
  to service_role;

commit;
 then
    raise exception 'invalid_recovery_request' using errcode = '22023';
  end if;

  select * into v_challenge
    from public.device_recovery_challenges
   where grant_hash = p_grant_hash
   for update;

  if not found or v_challenge.consumed_at is not null then
    raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
  end if;
  if v_challenge.expires_at <= now() then
    update public.device_recovery_challenges
       set consumed_at = now()
     where id = v_challenge.id;
    insert into public.device_recovery_audit(
      device_id, installation_id, actor_user_id, action, challenge_id
    )
    select d.id, d.installation_id, v_challenge.issued_by, 'grant_expired', v_challenge.id
      from public.devices d where d.id = v_challenge.device_id;
    raise exception 'recovery_grant_expired' using errcode = 'P0001';
  end if;

  select * into v_device
    from public.devices
   where id = v_challenge.device_id
   for update;

  if not found or v_device.status = 'revoked' then
    raise exception 'installation_revoked_or_missing' using errcode = 'P0001';
  end if;

  select * into v_token
    from public.device_tokens
   where device_id = v_device.id
   for update;

  if not found then
    raise exception 'device_credential_missing' using errcode = 'P0001';
  end if;

  update public.device_tokens
     set token_hash = p_new_token_hash,
         revoked_at = null
   where device_id = v_device.id;

  update public.devices
     set status = 'active',
         archived_at = null,
         last_seen_at = now(),
         presence_state = 'offline',
         presence_updated_at = null
   where id = v_device.id;

  update public.device_recovery_challenges
     set consumed_at = now()
   where id = v_challenge.id;

  insert into public.device_recovery_audit(
    device_id, installation_id, actor_user_id, action, challenge_id
  ) values (
    v_device.id, v_device.installation_id, v_challenge.issued_by,
    'credential_rotated', v_challenge.id
  );

  return query select v_device.installation_id, v_device.id, 'active'::text;
end;
$$;

revoke all on function public.complete_nexus3d_device_recovery(text, text)
  from public, anon, authenticated;
grant execute on function public.complete_nexus3d_device_recovery(text, text)
  to service_role;

commit;
