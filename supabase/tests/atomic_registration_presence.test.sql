begin;

select plan(34);

insert into auth.users(id, email, email_confirmed_at)
values (
  '77777777-7777-4777-8777-777777777777',
  'nexus3d-atomic-rpc@example.invalid',
  now()
)
on conflict (id) do nothing;

insert into auth.users(id, email, email_confirmed_at)
values (
  '66666666-6666-4666-8666-666666666666',
  'nexus3d-other-workspace@example.invalid',
  now()
)
on conflict (id) do nothing;

insert into public.nexus3d_admin_accounts(auth_user_id, email, role, status)
values (
  '77777777-7777-4777-8777-777777777777',
  'nexus3d-atomic-rpc@example.invalid',
  'owner_admin',
  'active'
)
on conflict (auth_user_id) do nothing;

-- Auth-user trigger creates a private workspace for the fixture owner.
insert into public.enrollment_codes(workspace_id, code_hash, expires_at)
select w.id, repeat('a', 64), now() + interval '10 minutes'
  from public.workspaces w
 where w.owner_id = '77777777-7777-4777-8777-777777777777';

insert into public.enrollment_codes(workspace_id, code_hash, expires_at)
select w.id, repeat('b', 64), now() + interval '10 minutes'
  from public.workspaces w
 where w.owner_id = '77777777-7777-4777-8777-777777777777';

insert into public.nexus3d_auto_enrollment_challenges(
  workspace_id, installation_id, created_by_admin_id, code_hash, expires_at
)
select w.id,
       'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
       a.id,
       repeat('9', 64),
       now() + interval '10 minutes'
  from public.workspaces w
  join public.nexus3d_admin_accounts a
    on a.auth_user_id = '77777777-7777-4777-8777-777777777777'
 where w.owner_id = '77777777-7777-4777-8777-777777777777';

insert into public.nexus3d_auto_enrollment_challenges(
  workspace_id, installation_id, created_by_admin_id, code_hash, expires_at
)
select w.id,
       'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
       a.id,
       repeat('8', 64),
       now() + interval '10 minutes'
  from public.workspaces w
  join public.nexus3d_admin_accounts a
    on a.auth_user_id = '77777777-7777-4777-8777-777777777777'
 where w.owner_id = '77777777-7777-4777-8777-777777777777';

insert into public.nexus3d_auto_enrollment_challenges(
  workspace_id, installation_id, created_by_admin_id, code_hash, expires_at
)
select w.id,
       'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
       a.id,
       repeat('4', 64),
       now() + interval '10 minutes'
  from public.workspaces w
  join public.nexus3d_admin_accounts a
    on a.auth_user_id = '77777777-7777-4777-8777-777777777777'
 where w.owner_id = '77777777-7777-4777-8777-777777777777';

set local role service_role;

select ok(
  public.issue_nexus3d_auto_enrollment_challenge_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
    (select id from public.nexus3d_admin_accounts where auth_user_id = '77777777-7777-4777-8777-777777777777'),
    repeat('7', 64)
  ) > now(),
  'active Owner Admin can issue a time-limited enrollment challenge'
);

select is(
  (select count(*)::integer from public.nexus3d_auto_enrollment_challenges
    where installation_id = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
      and code_hash = repeat('7', 64)
      and expires_at <= created_at + interval '10 minutes'),
  1,
  'issued challenge is stored as a hash and expires within ten minutes'
);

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
  null,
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
  null,
  'invalid device credential is rejected'
);


select is(
  public.ingest_nexus3d_diagnostic_events(
    (select id from public.devices where installation_id = '88888888-8888-4888-8888-888888888888'),
    '[{"event_id":"99999999-9999-4999-8999-999999999999","session_id":"pgTapSession","sequence":1,"schema_version":1,"source":"RDS_LOGCAT","severity":"INFO","title":"Atomic ingest test","details":"first write","occurred_at":"2026-11-30T18:00:00Z"}]'::jsonb
  ),
  1,
  'diagnostic ingestion inserts a new report'
);

select is(
  public.ingest_nexus3d_diagnostic_events(
    (select id from public.devices where installation_id = '88888888-8888-4888-8888-888888888888'),
    '[{"event_id":"99999999-9999-4999-8999-999999999999","session_id":"pgTapSession","sequence":1,"schema_version":1,"source":"RDS_LOGCAT","severity":"INFO","title":"Atomic ingest test","details":"duplicate retry","occurred_at":"2026-11-30T18:00:00Z"}]'::jsonb
  ),
  0,
  'duplicate Event ID is acknowledged without inserting another report'
);

select is(
  (select count(*)::integer from public.diagnostic_reports
    where event_id = '99999999-9999-4999-8999-999999999999'),
  1,
  'duplicate retry leaves exactly one stored report'
);

update public.devices
   set last_seen_at = '2000-01-01T00:00:00Z'
 where installation_id = '88888888-8888-4888-8888-888888888888';

select throws_ok(
  $$select public.ingest_nexus3d_diagnostic_events(
    (select id from public.devices where installation_id = '88888888-8888-4888-8888-888888888888'),
    '[{"event_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","session_id":"pgTapSession","sequence":2,"schema_version":1,"source":"NOT_ALLOWED","severity":"INFO","title":"Invalid source","details":"","occurred_at":"2026-11-30T18:00:00Z"}]'::jsonb
  )$$,
  '23514',
  null,
  'invalid report constraint aborts the atomic ingestion transaction'
);

select is(
  (select last_seen_at from public.devices
    where installation_id = '88888888-8888-4888-8888-888888888888'),
  '2000-01-01T00:00:00Z'::timestamptz,
  'failed report insert rolls back the device last_seen_at update'
);


-- Automatic registration uses the same Editor payload identity and is atomic.
select is(
  (select device_status from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    repeat('f', 64),
    repeat('9', 64),
    'TestMaker',
    'AutoPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )),
  'active',
  'automatic registration creates an active device'
);

select is(
  (select count(*)::integer from public.devices
    where installation_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'),
  1,
  'automatic registration creates exactly one device record'
);

select is(
  (select registration_method from public.devices
    where installation_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'),
  'automatic',
  'automatic registration preserves the automatic registration method'
);

select is(
  (select count(*)::integer from public.device_tokens
    where token_hash = repeat('f', 64)),
  1,
  'automatic registration stores the credential hash atomically'
);

select is(
  (select count(*)::integer from public.device_identity_audit
    where installation_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      and action = 'new_installation_registered'),
  1,
  'automatic registration writes one identity audit event'
);

select ok(
  (select consumed_at is not null
     from public.nexus3d_auto_enrollment_challenges
    where code_hash = repeat('9', 64)),
  'successful new automatic registration consumes its Owner Admin challenge'
);

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    repeat('f', 64),
    repeat('4', 64),
    'TestMaker',
    'RollbackPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )$$,
  '23505',
  null,
  'token insertion failure rolls back new device and challenge consumption'
);

select ok(
  (select consumed_at is null
     from public.nexus3d_auto_enrollment_challenges
    where code_hash = repeat('4', 64))
  and not exists (
    select 1 from public.devices
     where installation_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
  ),
  'failed atomic registration leaves its challenge unused and no device record'
);

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    repeat('1', 64),
    repeat('9', 64),
    'TestMaker',
    'ReplayPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )$$,
  '42501',
  null,
  'an already-consumed challenge cannot register another Installation ID'
);

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    repeat('2', 64),
    repeat('8', 64),
    'TestMaker',
    'WrongTargetPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )$$,
  '42501',
  null,
  'a challenge bound to another Installation ID is rejected'
);

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
    repeat('3', 64),
    null,
    'TestMaker',
    'NoChallengePhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )$$,
  '42501',
  null,
  'a new installation cannot register without an Owner Admin challenge'
);

select is(
  (select was_created from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    repeat('f', 64),
    null,
    'TestMaker',
    'AutoPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )),
  false,
  'repeat registration with the same identity verifies the existing device'
);

select is(
  (select count(*)::integer from public.device_tokens
    where device_id = (select id from public.devices
      where installation_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')),
  1,
  'repeat automatic registration does not create a duplicate credential'
);

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '66666666-6666-4666-8666-666666666666'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    repeat('f', 64),
    null,
    'Attacker',
    'OtherWorkspace',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '9.9.9',
    999,
    999
  )$$,
  '42501',
  null,
  'automatic registration cannot move an existing installation to another workspace'
);

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    repeat('e', 64),
    null,
    'TestMaker',
    'AutoPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )$$,
  '42501',
  null,
  'automatic registration rejects a conflicting device credential'
);

update public.devices set status = 'archived', archived_at = now()
 where installation_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    repeat('f', 64),
    null,
    'TestMaker',
    'AutoPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )$$,
  'P0001',
  null,
  'automatic registration cannot bypass Owner Admin archive restore'
);

update public.devices set status = 'revoked', archived_at = null
 where installation_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

select throws_ok(
  $$select * from public.auto_register_nexus3d_device_atomically(
    (select id from public.workspaces where owner_id = '77777777-7777-4777-8777-777777777777'),
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    repeat('f', 64),
    null,
    'TestMaker',
    'AutoPhone',
    '13',
    'Test CPU',
    'Test GPU',
    4096,
    8192,
    '2.0.0',
    200,
    200
  )$$,
  'P0001',
  null,
  'automatic registration cannot reactivate a revoked installation'
);

reset role;
select * from finish();
rollback;
-- Trigger CI after SQL delimiter correction
