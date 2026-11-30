-- Atomic automatic device registration/verification.
-- Keeps the existing Editor request/response contract while making device,
-- credential and audit writes one PostgreSQL transaction.
begin;

create or replace function public.auto_register_nexus3d_device_atomically(
  p_workspace_id uuid,
  p_installation_id uuid,
  p_token_hash text,
  p_enrollment_challenge_hash text,
  p_manufacturer text,
  p_model text,
  p_android_version text,
  p_cpu_info text,
  p_gpu_info text,
  p_ram_bytes bigint,
  p_rom_bytes bigint,
  p_app_version text,
  p_build_number bigint,
  p_version_code bigint
)
returns table(
  device_record_id uuid,
  installation_id uuid,
  device_name text,
  device_status text,
  was_created boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_device public.devices%rowtype;
  v_token public.device_tokens%rowtype;
  v_device_name text;
begin
  if p_workspace_id is null
     or p_installation_id is null
     or p_installation_id = '00000000-0000-0000-0000-000000000000'
     or p_token_hash is null
     or length(p_token_hash) <> 64
     or p_token_hash !~ '^[a-f0-9]{64}'
     or (p_enrollment_challenge_hash is not null and (
       length(p_enrollment_challenge_hash) <> 64
       or p_enrollment_challenge_hash !~ '^[a-f0-9]{64}'
     ))
     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  -- New installations require an Owner Admin-issued, short-lived challenge
  -- bound to this exact workspace and Installation ID. Consumption is part of
  -- this transaction, so later device/token/audit failures roll it back.
  update public.nexus3d_auto_enrollment_challenges as challenge
     set consumed_at = now()
   where workspace_id = p_workspace_id
     and installation_id = p_installation_id
     and code_hash = p_enrollment_challenge_hash
     and consumed_at is null
     and expires_at > now()
     and exists (
       select 1 from public.nexus3d_admin_accounts a
        where a.id = challenge.created_by_admin_id
          and a.role = 'owner_admin'
          and a.status = 'active'
     );

  if not found then
    raise exception 'enrollment_challenge_required_or_invalid' using errcode = '42501';
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;

     or (p_enrollment_challenge_hash is not null and p_enrollment_challenge_hash !~ '^[a-f0-9]{64}     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;
)
     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;

     or (p_enrollment_challenge_hash is not null and p_enrollment_challenge_hash !~ '^[a-f0-9]{64}
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  -- New installations require an Owner Admin-issued, short-lived challenge
  -- bound to this exact workspace and Installation ID. Consumption is part of
  -- this transaction, so later device/token/audit failures roll it back.
  update public.nexus3d_auto_enrollment_challenges
     set consumed_at = now()
   where workspace_id = p_workspace_id
     and installation_id = p_installation_id
     and code_hash = p_enrollment_challenge_hash
     and consumed_at is null
     and expires_at > now();

  if not found then
    raise exception 'enrollment_challenge_required_or_invalid' using errcode = '42501';
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;

     or (p_enrollment_challenge_hash is not null and p_enrollment_challenge_hash !~ '^[a-f0-9]{64}     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;
)
     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;
)
     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  -- New installations require an Owner Admin-issued, short-lived challenge
  -- bound to this exact workspace and Installation ID. Consumption is part of
  -- this transaction, so later device/token/audit failures roll it back.
  update public.nexus3d_auto_enrollment_challenges
     set consumed_at = now()
   where workspace_id = p_workspace_id
     and installation_id = p_installation_id
     and code_hash = p_enrollment_challenge_hash
     and consumed_at is null
     and expires_at > now();

  if not found then
    raise exception 'enrollment_challenge_required_or_invalid' using errcode = '42501';
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;

     or (p_enrollment_challenge_hash is not null and p_enrollment_challenge_hash !~ '^[a-f0-9]{64}     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;
)
     or p_ram_bytes is not null and p_ram_bytes <= 0
     or p_rom_bytes is not null and p_rom_bytes <= 0 then
    raise exception 'invalid_device_identity' using errcode = '22023';
  end if;

  if not exists (select 1 from public.workspaces w where w.id = p_workspace_id) then
    raise exception 'automatic_registration_workspace_not_found' using errcode = 'P0001';
  end if;

  -- Serialize concurrent registration attempts for an existing installation.
  select * into v_device
    from public.devices d
   where d.installation_id = p_installation_id
   for update;

  if found then
    -- Installation IDs are globally unique; never allow a caller to move an
    -- existing installation into another workspace, even with its token.
    if v_device.workspace_id <> p_workspace_id then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    if v_device.status = 'revoked' then
      raise exception 'installation_revoked' using errcode = 'P0001';
    end if;
    if v_device.status = 'archived' then
      raise exception 'archived_requires_owner_admin_restore' using errcode = 'P0001';
    end if;

    select * into v_token
      from public.device_tokens t
     where t.device_id = v_device.id
     for update;

    if not found or v_token.revoked_at is not null or v_token.token_hash <> p_token_hash then
      raise exception 'identity_conflict' using errcode = '42501';
    end if;

    update public.devices
       set manufacturer = coalesce(p_manufacturer, ''),
           model = coalesce(p_model, ''),
           android_version = coalesce(p_android_version, ''),
           cpu_info = coalesce(p_cpu_info, ''),
           gpu_info = coalesce(p_gpu_info, ''),
           ram_bytes = p_ram_bytes,
           rom_bytes = p_rom_bytes,
           app_version = coalesce(nullif(p_app_version, ''), 'unknown'),
           app_build_number = p_build_number,
           app_version_code = p_version_code,
           status = 'active',
           archived_at = null,
           last_seen_at = now(),
           presence_state = 'offline',
           presence_updated_at = null
     where id = v_device.id
    returning * into v_device;

    return query select v_device.id, v_device.installation_id,
      v_device.device_name, v_device.status, false;
    return;
  end if;

  v_device_name := coalesce(
    nullif(left(concat_ws(' ', nullif(p_manufacturer, ''), nullif(p_model, '')), 100), ''),
    'Nexus3D device'
  );

  insert into public.devices(
    installation_id, workspace_id, device_name, manufacturer, model,
    android_version, cpu_info, gpu_info, ram_bytes, rom_bytes,
    app_version, app_build_number, app_version_code, platform,
    status, archived_at, last_seen_at, presence_state, presence_updated_at,
    registration_method
  ) values (
    p_installation_id, p_workspace_id, v_device_name,
    coalesce(p_manufacturer, ''), coalesce(p_model, ''),
    coalesce(p_android_version, ''), coalesce(p_cpu_info, ''), coalesce(p_gpu_info, ''),
    p_ram_bytes, p_rom_bytes, coalesce(nullif(p_app_version, ''), 'unknown'),
    p_build_number, p_version_code, 'android', 'active', null, now(),
    'offline', null, 'automatic'
  )
  returning * into v_device;

  insert into public.device_tokens(device_id, token_hash)
  values (v_device.id, p_token_hash);

  insert into public.device_identity_audit(
    device_id, installation_id, actor_user_id, action
  ) values (
    v_device.id, v_device.installation_id, null, 'new_installation_registered'
  );

  return query select v_device.id, v_device.installation_id,
    v_device.device_name, v_device.status, true;
end;
$$;

revoke all on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) from public, anon, authenticated;
grant execute on function public.auto_register_nexus3d_device_atomically(
  uuid, uuid, text, text, text, text, text, text, bigint, bigint, text, bigint, bigint
) to service_role;

commit;
