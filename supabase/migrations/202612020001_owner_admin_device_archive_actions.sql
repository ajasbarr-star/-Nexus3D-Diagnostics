-- Owner Admin-controlled device archive and restore.
-- Device rows, credentials, local recovery records, and diagnostic reports are retained.

alter table public.device_identity_audit
  drop constraint if exists device_identity_audit_action_check;

alter table public.device_identity_audit
  add constraint device_identity_audit_action_check
  check (action in (
    'recovery_grant_issued',
    'identity_restored',
    'recovery_grant_expired',
    'new_installation_registered',
    'device_archived',
    'device_restored'
  ));

create or replace function public.set_nexus3d_device_archive_status(
  p_installation_id uuid,
  p_actor_user_id uuid,
  p_target_status text
)
returns table(installation_id uuid, device_status text, changed boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_device public.devices%rowtype;
  v_changed boolean := false;
  v_action text;
begin
  if p_installation_id is null or p_actor_user_id is null or p_target_status is null
     or p_target_status not in ('active', 'archived') then
    raise exception 'invalid_device_archive_request' using errcode = '22023';
  end if;

  if not exists (
    select 1
      from public.nexus3d_admin_accounts a
      join public.nexus3d_admin_consents c
        on c.auth_user_id = a.auth_user_id
     where a.auth_user_id = p_actor_user_id
       and a.role = 'owner_admin'
       and a.status = 'active'
       and c.accepted_at is not null
       and c.consent_version = '2026-11-27-v1'
  ) then
    raise exception 'active_owner_admin_consent_required' using errcode = '42501';
  end if;

  select * into v_device
    from public.devices
   where public.devices.installation_id = p_installation_id
   for update;

  if not found then
    raise exception 'device_not_found' using errcode = 'P0002';
  end if;
  if v_device.status = 'revoked' then
    raise exception 'device_revoked' using errcode = '42501';
  end if;

  if v_device.status <> p_target_status then
    v_changed := true;
    v_action := case when p_target_status = 'archived' then 'device_archived' else 'device_restored' end;

    update public.devices
       set status = p_target_status,
           archived_at = case when p_target_status = 'archived' then now() else null end,
           -- A manual restore starts a fresh inactivity window so the daily
           -- stale-device job cannot immediately archive this restored device.
           last_seen_at = case when p_target_status = 'active' then now() else last_seen_at end,
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id;

    if p_target_status = 'archived' then
      -- A grant prepared before archiving must not be usable to reactivate the device.
      update public.device_recovery_challenges
         set consumed_at = now()
       where device_id = v_device.id
         and consumed_at is null;
    end if;

    insert into public.device_identity_audit(
      device_id, installation_id, actor_user_id, action
    ) values (
      v_device.id, v_device.installation_id, p_actor_user_id, v_action
    );
  end if;

  return query select p_installation_id, p_target_status, v_changed;
end;
$$;

revoke all on function public.set_nexus3d_device_archive_status(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.set_nexus3d_device_archive_status(uuid, uuid, text)
  to service_role;

comment on function public.set_nexus3d_device_archive_status(uuid, uuid, text) is
'Owner Admin-controlled soft archive/restore. Retains device credentials and all historical reports; archive invalidates outstanding recovery grants.';


-- Recovery grants may be issued only for active devices. Archiving and grant
-- issuance both lock the device row, so their operations cannot race past this check.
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
  v_token public.device_tokens%rowtype;
  v_challenge_id uuid;
  v_expires_at timestamptz;
begin
  if p_installation_id is null or p_issued_by is null
     or p_grant_hash is null or p_grant_hash !~ '^[a-f0-9]{64}$' then
    raise exception 'invalid_recovery_request' using errcode = '22023';
  end if;

  select * into v_device
    from public.devices
   where installation_id = p_installation_id
   for update;
  if not found then
    raise exception 'device_not_found' using errcode = 'P0001';
  end if;
  if v_device.status = 'archived' then
    raise exception 'device_archived_requires_owner_admin_restore' using errcode = 'P0001';
  end if;
  if v_device.status = 'revoked' then
    raise exception 'installation_revoked' using errcode = 'P0001';
  end if;

  select * into v_token
    from public.device_tokens t
   where t.device_id = v_device.id
   for update;
  if not found then
    raise exception 'device_credential_missing' using errcode = 'P0001';
  end if;
  if v_token.revoked_at is not null then
    raise exception 'device_credential_revoked' using errcode = 'P0001';
  end if;

  update public.device_recovery_challenges
     set consumed_at = now()
   where device_id = v_device.id
     and consumed_at is null;

  v_expires_at := now() + interval '5 minutes';
  insert into public.device_recovery_challenges(device_id, issued_by, grant_hash, expires_at)
  values (v_device.id, p_issued_by, p_grant_hash, v_expires_at)
  returning id into v_challenge_id;

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action, challenge_id
  ) values (
    v_device.id, v_device.installation_id, p_issued_by, 'recovery_grant_issued', v_challenge_id
  );

  return query select v_challenge_id, v_device.id, v_expires_at;
end;
$$;

revoke all on function public.issue_nexus3d_device_recovery(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.issue_nexus3d_device_recovery(uuid, uuid, text)
  to service_role;


-- Defense in depth: automatic stale archival must invalidate recovery grants too.
-- Device-row locking serializes this operation with recovery issuance/completion.
create or replace function public.archive_stale_nexus3d_devices(p_inactive_days integer default 30)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_device record;
  v_archived_count integer := 0;
begin
  if p_inactive_days is null or p_inactive_days < 7 or p_inactive_days > 365 then
    raise exception 'p_inactive_days must be between 7 and 365';
  end if;

  for v_device in
    select d.id, d.installation_id
      from public.devices d
     where d.status = 'active'
       -- Match the established production rule and the TypeScript helper:
       -- archive only when the newest of last_seen_at / last_active_at is stale.
       and greatest(
         coalesce(d.last_seen_at, '-infinity'::timestamptz),
         coalesce(d.last_active_at, '-infinity'::timestamptz)
       ) < now() - make_interval(days => p_inactive_days)
     order by d.id
     for update skip locked
  loop
    update public.devices
       set status = 'archived',
           archived_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id;

    update public.device_recovery_challenges
       set consumed_at = now()
     where device_id = v_device.id
       and consumed_at is null;

    insert into public.device_identity_audit(
      device_id, installation_id, actor_user_id, action
    ) values (
      v_device.id, v_device.installation_id, null, 'device_archived'
    );

    v_archived_count := v_archived_count + 1;
  end loop;

  return v_archived_count;
end;
$$;

revoke all on function public.archive_stale_nexus3d_devices(integer)
  from public, anon, authenticated;
grant execute on function public.archive_stale_nexus3d_devices(integer)
  to service_role;


-- Recovery completion must never bypass the Owner Admin archive/restore gate.
-- This also protects against legacy grants issued before an automatic archive.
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
  if p_grant_hash is null
     or p_grant_hash !~ '^[a-f0-9]{64}$'
     or p_installation_id is null
     or p_new_token_hash is null
     or p_new_token_hash !~ '^[a-f0-9]{64}$' then
    raise exception 'invalid_recovery_request' using errcode = '22023';
  end if;

  select * into v_challenge
    from public.device_recovery_challenges c
   where c.grant_hash = p_grant_hash;

  if not found then
    raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
  end if;

  -- Lock order matches grant issuance and archive: device first, challenge second.
  select * into v_device
    from public.devices d
   where d.id = v_challenge.device_id
   for update;

  if not found then
    raise exception 'installation_revoked_or_missing' using errcode = 'P0001';
  end if;

  select * into v_challenge
    from public.device_recovery_challenges c
   where c.id = v_challenge.id
   for update;

  if not found then
    raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
  end if;

  if v_device.installation_id <> p_installation_id then
    raise exception 'recovery_device_mismatch' using errcode = 'P0001';
  end if;

  -- Idempotent acknowledgement/retry path: after a successful rotation the
  -- challenge is consumed. Permit only the exact same device and token hash
  -- that the first transaction persisted. Any different retry remains rejected.
  if v_challenge.consumed_at is not null then
    if v_device.status <> 'active' then
      raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null
       or v_token.token_hash <> p_new_token_hash then
      raise exception 'recovery_grant_invalid_or_used' using errcode = 'P0001';
    end if;

    return query select v_device.installation_id, v_device.id, 'active'::text;
    return;
  end if;

  if v_challenge.expires_at <= now() then
    update public.device_recovery_challenges
       set consumed_at = now()
     where id = v_challenge.id;

    insert into public.device_identity_audit(
      device_id, installation_id, actor_user_id, action, challenge_id
    ) values (
      v_device.id, v_device.installation_id, v_challenge.issued_by,
      'recovery_grant_expired', v_challenge.id
    );

    return query select v_device.installation_id, v_device.id, 'expired'::text;
    return;
  end if;

  if v_device.status = 'revoked' then
    raise exception 'installation_revoked_or_missing' using errcode = 'P0001';
  end if;
  if v_device.status = 'archived' then
    raise exception 'device_archived_requires_owner_admin_restore' using errcode = 'P0001';
  end if;

  select * into v_token
    from public.device_tokens t
   where t.device_id = v_device.id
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

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action, challenge_id
  ) values (
    v_device.id, v_device.installation_id, v_challenge.issued_by,
    'identity_restored', v_challenge.id
  );

  return query select v_device.installation_id, v_device.id, 'active'::text;
end;
$$;

revoke all on function public.complete_nexus3d_device_recovery(text, uuid, text)
  from public, anon, authenticated;
grant execute on function public.complete_nexus3d_device_recovery(text, uuid, text)
  to service_role;
