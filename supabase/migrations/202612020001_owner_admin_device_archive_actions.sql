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
  if p_installation_id is null or p_actor_user_id is null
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
   where installation_id = p_installation_id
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
