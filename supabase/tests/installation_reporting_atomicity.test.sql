begin;

select plan(16);

insert into auth.users(id, email, email_confirmed_at)
values
  ('12121212-1212-4212-8212-121212121212', 'installation-atomic-a@example.invalid', now()),
  ('13131313-1313-4313-8313-131313131313', 'installation-atomic-b@example.invalid', now())
on conflict (id) do nothing;

insert into public.devices(
  id, installation_id, workspace_id, device_name, status,
  app_version, app_version_code, app_build_number,
  manufacturer, model, android_version, last_seen_at
)
select
  '14141414-1414-4414-8414-141414141414',
  '15151515-1515-4515-8515-151515151515',
  w.id, 'Atomic report test device', 'active',
  '1.0.0', 100, 10, 'OriginalMaker', 'OriginalModel', '13',
  '2001-01-01T00:00:00Z'
from public.workspaces w
where w.owner_id = '12121212-1212-4212-8212-121212121212';

insert into public.device_tokens(device_id, token_hash)
values ('14141414-1414-4414-8414-141414141414', repeat('a', 64));

insert into public.app_releases(
  id, workspace_id, version_name, version_code, build_number,
  release_channel, release_status, release_tag, created_by
)
select
  '16161616-1616-4616-8616-161616161616', w.id, '1.0.1', 101, 11,
  'beta', 'published', 'atomic-report-a-1.0.1', '12121212-1212-4212-8212-121212121212'
from public.workspaces w
where w.owner_id = '12121212-1212-4212-8212-121212121212';

insert into public.app_releases(
  id, workspace_id, version_name, version_code, build_number,
  release_channel, release_status, release_tag, created_by
)
select
  '17171717-1717-4717-8717-171717171717', w.id, '9.9.9', 999, 999,
  'beta', 'published', 'atomic-report-b-9.9.9', '13131313-1313-4313-8313-131313131313'
from public.workspaces w
where w.owner_id = '13131313-1313-4313-8313-131313131313';

create or replace function public.pgtap_fail_installation_event_insert()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.details = 'force-rollback' then
    raise exception using errcode = 'P0001', message = 'forced_installation_event_failure';
  end if;
  return new;
end;
$$;

create trigger pgtap_fail_installation_event_insert
before insert on public.installation_events
for each row execute function public.pgtap_fail_installation_event_insert();

set local role service_role;

select ok(
  not has_function_privilege('anon', 'public.record_nexus3d_installation_report_atomically(uuid,text,text,text,bigint,bigint,uuid,text,text,jsonb)', 'EXECUTE'),
  'anon cannot execute installation report RPC'
);
select ok(
  not has_function_privilege('authenticated', 'public.record_nexus3d_installation_report_atomically(uuid,text,text,text,bigint,bigint,uuid,text,text,jsonb)', 'EXECUTE'),
  'authenticated cannot execute installation report RPC directly'
);
select ok(
  has_function_privilege('service_role', 'public.record_nexus3d_installation_report_atomically(uuid,text,text,text,bigint,bigint,uuid,text,text,jsonb)', 'EXECUTE'),
  'service_role can execute installation report RPC'
);

select is(
  public.record_nexus3d_installation_report_atomically(
    '15151515-1515-4515-8515-151515151515', repeat('a',64),
    'installed', '1.0.1', 101, 11,
    '16161616-1616-4616-8616-161616161616',
    'first report', null,
    '{"manufacturer":"UpdatedMaker","model":"UpdatedModel","androidVersion":"14"}'::jsonb
  ),
  true,
  'valid installation report is recorded'
);
select is(
  (select count(*)::integer from public.installation_events
    where device_id = '14141414-1414-4414-8414-141414141414' and event_type = 'installed'),
  1,
  'installation history event is inserted'
);
select is(
  (select count(*)::integer from public.release_assignments
    where device_id = '14141414-1414-4414-8414-141414141414'
      and release_id = '16161616-1616-4616-8616-161616161616'
      and download_status = 'installed'),
  1,
  'matching workspace release assignment is upserted'
);
select is(
  (select manufacturer || ':' || model || ':' || android_version
     from public.devices where id = '14141414-1414-4414-8414-141414141414'),
  'UpdatedMaker:UpdatedModel:14',
  'valid device metadata is updated'
);

select is(
  public.record_nexus3d_installation_report_atomically(
    '15151515-1515-4515-8515-151515151515', repeat('a',64),
    'launched', null, null, null, null, '', null, '{}'::jsonb
  ),
  true,
  'sparse report is accepted'
);
select is(
  (select app_version || ':' || app_version_code::text || ':' || app_build_number::text
        || ':' || manufacturer || ':' || model || ':' || android_version
     from public.devices where id = '14141414-1414-4414-8414-141414141414'),
  '1.0.1:101:11:UpdatedMaker:UpdatedModel:14',
  'sparse report preserves previously collected version and hardware metadata'
);

select throws_ok(
  $$select public.record_nexus3d_installation_report_atomically(
    '15151515-1515-4515-8515-151515151515', repeat('a',64),
    'verified', '2.0.0', 200, 20,
    '17171717-1717-4717-8717-171717171717',
    'wrong workspace release', null, '{}'::jsonb
  )$$,
  'P0001',
  'release_workspace_mismatch',
  'release from another workspace is rejected'
);
select is(
  (select app_version from public.devices where id = '14141414-1414-4414-8414-141414141414'),
  '1.0.1',
  'rejected cross-workspace release leaves device metadata unchanged'
);
select is(
  (select count(*)::integer from public.installation_events
    where device_id = '14141414-1414-4414-8414-141414141414'),
  2,
  'rejected report inserts no partial installation event'
);

select throws_ok(
  $$select public.record_nexus3d_installation_report_atomically(
    '15151515-1515-4515-8515-151515151515', repeat('a',64),
    'installed', '2.0.0', 200, 20,
    '16161616-1616-4616-8616-161616161616',
    'force-rollback', null, '{}'::jsonb
  )$$,
  'P0001',
  'forced_installation_event_failure',
  'event-write failure aborts the complete installation report transaction'
);
select is(
  (select app_version from public.devices where id = '14141414-1414-4414-8414-141414141414'),
  '1.0.1',
  'event-write failure rolls back the earlier device metadata update'
);
select is(
  (select installed_version from public.release_assignments
    where device_id = '14141414-1414-4414-8414-141414141414'
      and release_id = '16161616-1616-4616-8616-161616161616'),
  '1.0.1',
  'event-write failure rolls back the earlier release assignment upsert'
);
select is(
  (select count(*)::integer from public.installation_events
    where device_id = '14141414-1414-4414-8414-141414141414'),
  2,
  'event-write failure leaves no partial installation history row'
);

reset role;
drop trigger pgtap_fail_installation_event_insert on public.installation_events;
drop function public.pgtap_fail_installation_event_insert();
select * from finish();
rollback;
