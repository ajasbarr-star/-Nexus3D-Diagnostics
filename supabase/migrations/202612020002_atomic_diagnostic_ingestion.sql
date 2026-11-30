-- Atomic diagnostic report ingestion and device activity update.
-- The Edge Function validates the payload; this RPC provides the transaction boundary.
begin;

create or replace function public.ingest_nexus3d_diagnostic_events(
  p_device_id uuid,
  p_events jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_inserted integer := 0;
  v_count integer;
begin
  if p_device_id is null
     or p_events is null
     or jsonb_typeof(p_events) <> 'array' then
    raise exception 'invalid_diagnostic_ingest_request' using errcode = '22023';
  end if;

  v_count := jsonb_array_length(p_events);
  if v_count < 1 or v_count > 50 then
    raise exception 'diagnostic_batch_size_out_of_range' using errcode = '22023';
  end if;

  -- Lock and validate the device inside the same transaction as report writes.
  select d.status into v_status
    from public.devices d
   where d.id = p_device_id
   for update;

  if not found or v_status <> 'active' then
    raise exception 'device_not_active' using errcode = 'P0001';
  end if;

  insert into public.diagnostic_reports (
    device_id, event_id, session_id, sequence, schema_version,
    source, severity, title, details, occurred_at
  )
  select
    p_device_id, e.event_id, e.session_id, e.sequence, e.schema_version,
    e.source, e.severity, e.title, e.details, e.occurred_at
  from jsonb_to_recordset(p_events) as e(
    event_id uuid,
    session_id text,
    sequence bigint,
    schema_version integer,
    source text,
    severity text,
    title text,
    details text,
    occurred_at timestamptz
  )
  on conflict (device_id, event_id) do nothing;

  get diagnostics v_inserted = row_count;

  update public.devices
     set last_seen_at = now()
   where id = p_device_id
     and status = 'active';

  if not found then
    raise exception 'device_not_active' using errcode = 'P0001';
  end if;

  return v_inserted;
end;
$$;

revoke all on function public.ingest_nexus3d_diagnostic_events(uuid, jsonb)
  from public, anon, authenticated;
grant execute on function public.ingest_nexus3d_diagnostic_events(uuid, jsonb)
  to service_role;

commit;
