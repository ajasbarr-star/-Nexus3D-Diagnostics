begin;

select plan(10);

insert into auth.users(id, email, email_confirmed_at)
values (
  '77777777-7777-4777-8777-777777777777',
  'nexus3d-atomic-rpc@example.invalid',
  now()
)
on conflict (id) do nothing;

-- Auth-user trigger creates a private workspace for the fixture owner.
insert into public.enrollment_codes(workspace_id, code_hash, expires_at)
select w.id, repeat('a', 64), now() + interval '10 minutes'
  from public.workspaces w
 where w.owner_id = '77777777-7777-4777-8777-777777777777';

insert into public.enrollment_codes(workspace_id, code_hash, expires_at)
select w.id, repeat('b', 64), now() + interval '10 minutes'
  from public.workspaces w
 where w.owner_id = '77777777-7777-4777-8777-777777777777';

set local role service_role;

select is(
  (select device_status from public.register_nexus3d_device_atomically(
    repeat('a', 64),
    '88888888-8888-4888-8888-888888888888',
    'Atomic Test Device',
    '1.2.3',
    repeat('c', 64)
  )),
  'active',
  'registration creates an active device'
);

select is(
  (select count(*)::integer from public.device_tokens
    where token_hash = repeat('c', 64)),
  1,
  'registration creates the credential hash in the same transaction'
);

select is(
  (select count(*)::integer from public.device_identity_audit
    where installation_id = '88888888-8888-4888-8888-888888888888'
      and action = 'new_installation_registered'),
  1,
  'registration creates its audit event atomically'
);

select ok(
  (select consumed_at is not null from public.enrollment_codes where code_hash = repeat('a', 64)),
  'successful registration consumes the enrollment code'
);

select throws_ok(
  $$select * from public.register_nexus3d_device_atomically(
    repeat('b', 64),
    '88888888-8888-4888-8888-888888888888',
    'Duplicate Installation',
    '1.2.4',
    repeat('d', 64)
  )$$,
  '23505',
  'duplicate installation ID fails registration'
);

select ok(
  (select consumed_at is null from public.enrollment_codes where code_hash = repeat('b', 64)),
  'failed registration rolls back enrollment-code consumption'
);

select is(
  public.update_nexus3d_device_presence_atomically(
    '88888888-8888-4888-8888-888888888888',
    repeat('c', 64),
    'online',
    '{"manufacturer":"TestMaker","model":"TestPhone","androidVersion":"13","cpu":"Test CPU","gpu":"Test GPU","ramBytes":4096,"romBytes":8192}'::jsonb,
    '1.2.4',
    124,
    124
  ),
  true,
  'first authenticated APK version change is recorded'
);

select is(
  (select count(*)::integer from public.installation_events
    where device_id = (select id from public.devices where installation_id = '88888888-8888-4888-8888-888888888888')
      and event_type = 'verified'),
  1,
  'version change creates one installation history event'
);

select is(
  public.update_nexus3d_device_presence_atomically(
    '88888888-8888-4888-8888-888888888888',
    repeat('c', 64),
    'online',
    '{"manufacturer":"TestMaker","model":"TestPhone"}'::jsonb,
    '1.2.4',
    124,
    124
  ),
  false,
  'repeated heartbeat does not create another version event'
);

select throws_ok(
  $$select public.update_nexus3d_device_presence_atomically(
    '88888888-8888-4888-8888-888888888888',
    repeat('e', 64),
    'offline',
    '{}'::jsonb,
    '1.2.4',
    124,
    124
  )$$,
  '42501',
  'invalid device credential is rejected'
);

reset role;
select * from finish();
rollback;
