-- Atomic device registration and authenticated presence/version-history updates.
-- All operations remain service-role-only and run in a single PostgreSQL transaction.
begin;

create or replace function public.register_nexus3d_device_atomically(
  p_code_hash text,
  p_installation_id uuid,
  p_device_name text,
  p_app_version text,
  p_token_hash text
)
returns table(
  device_id uuid,
  installation_id uuid,
  registered_device_name text,
  device_status text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_device public.devices%rowtype;
begin
  if p_code_hash is null or p_code_hash !~ '^[a-f0-9]{64}$'
     or p_installation_id is null
     or p_installation_id = '00000000-0000-0000-0000-000000000000'
     or p_token_hash is null or p_token_hash !~ '^[a-f0-9]{64}$'
     or p_device_name is null or char_length(trim(p_device_name)) not between 1 and 100
     or p_app_version is null or char_length(trim(p_app_version)) not between 1 and 40 then
    raise exception 'invalid_enrollment_request' using errcode = '22023';
  end if;

  -- Consume the enrollment code and create every dependent row in this
  -- function's transaction. Any later error rolls the code consumption back.
  update public.enrollment_codes
     set consumed_at = now()
   where code_hash = p_code_hash
     and consumed_at is null
     and expires_at > now()
  returning workspace_id into v_workspace_id;

  if v_workspace_id is null then
    raise exception 'invalid_or_expired_enrollment_code' using errcode = 'P0001';
  end if;

  insert into public.devices(
    installation_id, workspace_id, device_name, app_version,
    platform, status, last_seen_at
  ) values (
    p_installation_id, v_workspace_id, trim(p_device_name), trim(p_app_version),
    'android', 'active', now()
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select
    v_device.id, v_device.installation_id, v_device.device_name, v_device.status;
end;
$$;

revoke all on function public.register_nexus3d_device_atomically(text, uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.register_nexus3d_device_atomically(text, uuid, text, text, text)
  to service_role;


create or replace function public.update_nexus3d_device_presence_atomically(
  p_installation_id uuid,
  p_device_code_hash text,
  p_state text,
  p_device_info jsonb,
  p_app_version text,
  p_build_number bigint,
  p_version_code bigint
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_device public.devices%rowtype;
  v_token public.device_tokens%rowtype;
  v_version_changed boolean := false;
  v_manufacturer text;
  v_model text;
  v_android_version text;
  v_cpu text;
  v_gpu text;
  v_ram_bytes bigint;
  v_rom_bytes bigint;
  v_device_name text;
begin
  if p_installation_id is null
     or p_device_code_hash is null or p_device_code_hash !~ '^[a-f0-9]{64}$'
     or p_state not in ('online', 'offline')
     or (p_device_info is not null and jsonb_typeof(p_device_info) <> 'object')
     or (p_build_number is not null and p_build_number < 0)
     or (p_version_code is not null and p_version_code < 0)
     or (p_app_version is not null and char_length(trim(p_app_version)) > 40) then
    raise exception 'invalid_device_presence_request' using errcode = '22023';
  end if;

  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if not found or v_device.status <> 'active' then
    raise exception 'device_not_registered' using errcode = 'P0001';
  end if;

  select * into v_token
    from public.device_tokens t
   where t.device_id = v_device.id
   for update;

  if not found or v_token.revoked_at is not null
     or v_token.token_hash <> p_device_code_hash then
    raise exception 'device_credential_invalid' using errcode = '42501';
  end if;

  v_manufacturer := nullif(left(trim(coalesce(p_device_info->>'manufacturer', '')), 80), '');
  v_model := nullif(left(trim(coalesce(p_device_info->>'model', '')), 100), '');
  v_android_version := nullif(left(trim(coalesce(p_device_info->>'androidVersion', '')), 40), '');
  v_cpu := nullif(left(trim(coalesce(p_device_info->>'cpu', '')), 180), '');
  v_gpu := nullif(left(trim(coalesce(p_device_info->>'gpu', '')), 180), '');
  v_ram_bytes := case
    when coalesce(p_device_info->>'ramBytes', '') ~ '^[1-9][0-9]{0,17}$'
      then (p_device_info->>'ramBytes')::bigint
    else null end;
  v_rom_bytes := case
    when coalesce(p_device_info->>'romBytes', '') ~ '^[1-9][0-9]{0,17}$'
      then (p_device_info->>'romBytes')::bigint
    else null end;

  v_version_changed := coalesce(nullif(trim(p_app_version), '') is not null, false)
    and (
      trim(p_app_version) is distinct from v_device.app_version
      or (p_build_number is not null and p_build_number is distinct from v_device.app_build_number)
      or (p_version_code is not null and p_version_code is distinct from v_device.app_version_code)
    );

  v_device_name := nullif(left(concat_ws(' ', v_manufacturer, v_model), 100), '');

  update public.devices
     set presence_state = p_state,
         presence_updated_at = now(),
         last_seen_at = now(),
         last_active_at = case when p_state = 'online' then now() else last_active_at end,
         manufacturer = coalesce(v_manufacturer, manufacturer),
         model = coalesce(v_model, model),
         android_version = coalesce(v_android_version, android_version),
         cpu_info = coalesce(v_cpu, cpu_info),
         gpu_info = coalesce(v_gpu, gpu_info),
         ram_bytes = coalesce(v_ram_bytes, ram_bytes),
         rom_bytes = coalesce(v_rom_bytes, rom_bytes),
         app_version = coalesce(nullif(trim(p_app_version), ''), app_version),
         app_build_number = coalesce(p_build_number, app_build_number),
         app_version_code = coalesce(p_version_code, app_version_code),
         device_name = coalesce(v_device_name, device_name)
   where id = v_device.id;

  if v_version_changed then
    insert into public.installation_events(
      workspace_id, device_id, event_type, app_version,
      version_code, build_number, details, occurred_at
    ) values (
      v_device.workspace_id, v_device.id, 'verified', trim(p_app_version),
      p_version_code, p_build_number,
      'Installed Nexus3D APK version/build confirmed by authenticated device heartbeat.',
      now()
    );
  end if;

  return v_version_changed;
end;
$$;

revoke all on function public.update_nexus3d_device_presence_atomically(uuid, text, text, jsonb, text, bigint, bigint)
  from public, anon, authenticated;
grant execute on function public.update_nexus3d_device_presence_atomically(uuid, text, text, jsonb, text, bigint, bigint)
  to service_role;

commit;
