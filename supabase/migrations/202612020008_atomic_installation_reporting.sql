-- Atomically record a trusted installation report, its device metadata,
-- release assignment, and installation history in one database transaction.
create or replace function public.record_nexus3d_installation_report_atomically(
  p_installation_id uuid,
  p_device_code_hash text,
  p_event_type text,
  p_app_version text,
  p_version_code bigint,
  p_build_number bigint,
  p_release_id uuid,
  p_details text,
  p_failure_reason text,
  p_device_info jsonb
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_device public.devices%rowtype;
  v_token_hash text;
  v_release_workspace uuid;
  v_now timestamptz := now();
  v_version text;
  v_version_code bigint;
  v_build_number bigint;
  v_status text;
begin
  if p_installation_id is null
     or p_event_type is null
     or p_device_code_hash is null
     or p_device_code_hash !~ '^[a-f0-9]{64}$'
     or p_event_type not in ('launched','downloaded','installed','verified','failed') then
    raise exception using errcode = '22023', message = 'invalid_installation_report';
  end if;

  select d.*
    into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if not found or v_device.status <> 'active' then
    raise exception using errcode = '42501', message = 'device_not_active';
  end if;

  select t.token_hash
    into v_token_hash
    from public.device_tokens t
   where t.device_id = v_device.id
     and t.revoked_at is null
   for update;

  if not found or v_token_hash <> p_device_code_hash then
    raise exception using errcode = '42501', message = 'invalid_device_credential';
  end if;

  if p_release_id is not null then
    select r.workspace_id
      into v_release_workspace
      from public.app_releases r
     where r.id = p_release_id;

    if not found then
      raise exception using errcode = 'P0002', message = 'release_not_found';
    end if;
    if v_release_workspace <> v_device.workspace_id then
      raise exception using errcode = 'P0001', message = 'release_workspace_mismatch';
    end if;
  end if;

  v_version := coalesce(nullif(left(btrim(p_app_version), 40), ''), nullif(v_device.app_version, ''), 'unknown');
  v_version_code := coalesce(p_version_code, v_device.app_version_code);
  v_build_number := coalesce(p_build_number, v_device.app_build_number);

  if p_version_code is not null and p_version_code < 0 then
    raise exception using errcode = '22023', message = 'invalid_version_code';
  end if;
  if p_build_number is not null and p_build_number < 0 then
    raise exception using errcode = '22023', message = 'invalid_build_number';
  end if;

  update public.devices
     set last_seen_at = v_now,
         app_version = case when nullif(left(btrim(p_app_version), 40), '') is not null
                            then left(btrim(p_app_version), 40) else app_version end,
         app_version_code = coalesce(p_version_code, app_version_code),
         app_build_number = coalesce(p_build_number, app_build_number),
         manufacturer = coalesce(nullif(left(btrim(p_device_info->>'manufacturer'), 80), ''), manufacturer),
         model = coalesce(nullif(left(btrim(p_device_info->>'model'), 100), ''), model),
         android_version = coalesce(nullif(left(btrim(p_device_info->>'androidVersion'), 40), ''), android_version)
   where id = v_device.id;

  if p_release_id is not null then
    v_status := case p_event_type
      when 'failed' then 'failed'
      when 'verified' then 'verified'
      when 'installed' then 'installed'
      when 'downloaded' then 'downloaded'
      else 'assigned'
    end;

    insert into public.release_assignments(
      workspace_id, release_id, device_id, download_status,
      installed_version, installed_version_code, installed_build_number,
      last_reported_at, failure_reason
    ) values (
      v_device.workspace_id, p_release_id, v_device.id, v_status,
      v_version, v_version_code, v_build_number,
      v_now, case when p_event_type = 'failed' then left(coalesce(p_failure_reason, ''), 500) else null end
    )
    on conflict (release_id, device_id) do update
      set workspace_id = excluded.workspace_id,
          download_status = excluded.download_status,
          installed_version = excluded.installed_version,
          installed_version_code = excluded.installed_version_code,
          installed_build_number = excluded.installed_build_number,
          last_reported_at = excluded.last_reported_at,
          failure_reason = excluded.failure_reason;
  end if;

  insert into public.installation_events(
    workspace_id, device_id, release_id, event_type,
    app_version, version_code, build_number, details, occurred_at
  ) values (
    v_device.workspace_id, v_device.id, p_release_id, p_event_type,
    v_version, v_version_code, v_build_number,
    left(coalesce(p_details, ''), 1000), v_now
  );

  return true;
end;
$$;

revoke all on function public.record_nexus3d_installation_report_atomically(
  uuid,text,text,text,bigint,bigint,uuid,text,text,jsonb
) from public, anon, authenticated;
grant execute on function public.record_nexus3d_installation_report_atomically(
  uuid,text,text,text,bigint,bigint,uuid,text,text,jsonb
) to service_role;
