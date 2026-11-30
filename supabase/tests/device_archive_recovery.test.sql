begin;

select plan(31);

select ok(
  not has_function_privilege('anon', 'public.set_nexus3d_device_archive_status(uuid,uuid,text)', 'EXECUTE'),
  'anon cannot execute archive RPC'
);
select ok(
  not has_function_privilege('authenticated', 'public.set_nexus3d_device_archive_status(uuid,uuid,text)', 'EXECUTE'),
  'authenticated cannot execute archive RPC directly'
);
select ok(
  has_function_privilege('service_role', 'public.set_nexus3d_device_archive_status(uuid,uuid,text)', 'EXECUTE'),
  'service_role can execute archive RPC'
);
select ok(
  not has_function_privilege('anon', 'public.archive_stale_nexus3d_devices(integer)', 'EXECUTE'),
  'anon cannot execute stale archive RPC'
);
select ok(
  not has_function_privilege('anon', 'public.complete_nexus3d_device_recovery(text,uuid,text)', 'EXECUTE'),
  'anon cannot execute recovery completion RPC'
);

-- A local-only Owner Admin and four isolated test devices.
insert into auth.users (id, email, email_confirmed_at)
values (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'nexus3d-pgtap-owner@example.invalid',
  now()
)
on conflict (id) do nothing;

insert into auth.users (id, email, email_confirmed_at)
values (
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  'nexus3d-pgtap-nonadmin@example.invalid',
  now()
)
on conflict (id) do nothing;

insert into public.nexus3d_admin_accounts(auth_user_id, email, role, status)
values (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'nexus3d-pgtap-owner@example.invalid',
  'owner_admin',
  'active'
);

insert into public.nexus3d_admin_consents(auth_user_id, email, consent_version, accepted_at)
values (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'nexus3d-pgtap-owner@example.invalid',
  '2026-11-27-v1',
  now()
);

insert into public.devices(id, installation_id, workspace_id, device_name, status, last_seen_at, last_active_at, presence_state)
values
(
  '11111111-1111-4111-8111-111111111112',
  '11111111-1111-4111-8111-111111111111',
  (select id from public.workspaces where owner_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
  'pgTAP manual archive',
  'active',
  now() - interval '60 days',
  null,
  'online'
),
(
  '22222222-2222-4222-8222-222222222222',
  '22222222-2222-4222-8222-222222222221',
  (select id from public.workspaces where owner_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
  'pgTAP stale archive',
  'active',
  now() - interval '60 days',
  null,
  'online'
),
(
  '33333333-3333-4333-8333-333333333332',
  '33333333-3333-4333-8333-333333333331',
  (select id from public.workspaces where owner_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
  'pgTAP revoked device',
  'revoked',
  now(),
  null,
  'offline'
),
(
  '66666666-6666-4666-8666-666666666662',
  '66666666-6666-4666-8666-666666666661',
  (select id from public.workspaces where owner_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
  'pgTAP recently active stale last_seen',
  'active',
  now() - interval '60 days',
  now() - interval '1 day',
  'online'
);

insert into public.device_tokens(device_id, token_hash)
values
('11111111-1111-4111-8111-111111111112', repeat('1', 64)),
('22222222-2222-4222-8222-222222222222', repeat('2', 64)),
('33333333-3333-4333-8333-333333333332', repeat('3', 64)),
('66666666-6666-4666-8666-666666666662', repeat('6', 64));

insert into public.device_recovery_challenges(device_id, issued_by, grant_hash, expires_at)
values
('11111111-1111-4111-8111-111111111112', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', repeat('a', 64), now() + interval '5 minutes'),
('22222222-2222-4222-8222-222222222222', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', repeat('b', 64), now() + interval '5 minutes');

insert into public.diagnostic_reports(
  device_id, event_id, session_id, sequence, schema_version, source, severity, title, details, occurred_at
)
values
(
  '11111111-1111-4111-8111-111111111112',
  '44444444-4444-4444-8444-444444444444',
  'pgtap-manual-archive', 1, 1, 'RUNTIME', 'INFO', 'Retained manual archive report', '', now()
),
(
  '22222222-2222-4222-8222-222222222222',
  '55555555-5555-4555-8555-555555555555',
  'pgtap-stale-archive', 1, 1, 'RUNTIME', 'INFO', 'Retained stale archive report', '', now()
);

set local role service_role;

select throws_ok(
  $q$select * from public.set_nexus3d_device_archive_status(
    '11111111-1111-4111-8111-111111111111',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'archived'
  )$q$,
  '42501',
  'active_owner_admin_consent_required',
  'non-admin actor cannot archive a device'
);

select is(
  (select changed from public.set_nexus3d_device_archive_status(
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'archived'
  )),
  true,
  'Owner Admin archive changes an active device'
);
select is(
  (select status from public.devices where installation_id = '11111111-1111-4111-8111-111111111111'),
  'archived',
  'manual archive sets archived status'
);
select ok(
  (select consumed_at is not null from public.device_recovery_challenges where grant_hash = repeat('a', 64)),
  'manual archive invalidates outstanding recovery grant'
);
select is(
  (select count(*)::integer from public.diagnostic_reports where device_id = '11111111-1111-4111-8111-111111111112'),
  1,
  'manual archive retains diagnostic reports'
);
select is(
  (select count(*)::integer from public.device_identity_audit where installation_id = '11111111-1111-4111-8111-111111111111' and action = 'device_archived'),
  1,
  'manual archive writes one audit event'
);
select is(
  (select changed from public.set_nexus3d_device_archive_status(
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'archived'
  )),
  false,
  'repeating archive is idempotent'
);
select is(
  (select count(*)::integer from public.device_identity_audit where installation_id = '11111111-1111-4111-8111-111111111111' and action = 'device_archived'),
  1,
  'idempotent archive does not duplicate audit event'
);
select throws_ok(
  $$select * from public.issue_nexus3d_device_recovery(
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    repeat('c', 64)
  )$$,
  'P0001',
  'device_archived_requires_owner_admin_restore',
  'recovery grant issuance rejects archived device'
);

-- Simulate a legacy/outstanding challenge and verify the final recovery RPC
-- still refuses to reactivate an archived device even if such a row exists.
insert into public.device_recovery_challenges(device_id, issued_by, grant_hash, expires_at)
values (
  '11111111-1111-4111-8111-111111111112',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  repeat('d', 64),
  now() + interval '5 minutes'
);
select throws_ok(
  $$select * from public.complete_nexus3d_device_recovery(
    repeat('d', 64),
    '11111111-1111-4111-8111-111111111111',
    repeat('e', 64)
  )$$,
  'P0001',
  'device_archived_requires_owner_admin_restore',
  'recovery completion cannot bypass archived state'
);
update public.device_recovery_challenges
   set consumed_at = now()
 where grant_hash = repeat('d', 64);

select is(
  (select changed from public.set_nexus3d_device_archive_status(
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'active'
  )),
  true,
  'Owner Admin can restore archived device'
);
select is(
  (select status from public.devices where installation_id = '11111111-1111-4111-8111-111111111111'),
  'active',
  'manual restore returns device to active'
);
select ok(
  (select last_seen_at > now() - interval '1 minute'
     from public.devices
    where installation_id = '11111111-1111-4111-8111-111111111111'),
  'manual restore resets last_seen_at and starts a fresh inactivity window'
);

-- A successful recovery can be retried after the client loses the response.
-- The same grant + same rotated token hash must return success without a
-- second rotation or duplicate audit entry.
insert into public.device_recovery_challenges(device_id, issued_by, grant_hash, expires_at)
values (
  '11111111-1111-4111-8111-111111111112',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  repeat('f', 64),
  now() + interval '5 minutes'
);

select is(
  (select device_status from public.complete_nexus3d_device_recovery(
    repeat('f', 64),
    '11111111-1111-4111-8111-111111111111',
    repeat('9', 64)
  )),
  'active',
  'first recovery completion rotates credential and succeeds'
);
select is(
  (select device_status from public.complete_nexus3d_device_recovery(
    repeat('f', 64),
    '11111111-1111-4111-8111-111111111111',
    repeat('9', 64)
  )),
  'active',
  'identical recovery retry succeeds idempotently after challenge consumption'
);
select is(
  (select token_hash from public.device_tokens where device_id = '11111111-1111-4111-8111-111111111112'),
  repeat('9', 64),
  'idempotent retry preserves the exact credential hash from first completion'
);
select is(
  (select count(*)::integer from public.device_identity_audit
    where installation_id = '11111111-1111-4111-8111-111111111111'
      and action = 'identity_restored'),
  1,
  'idempotent retry does not duplicate identity-restored audit'
);
select throws_ok(
  $$select * from public.complete_nexus3d_device_recovery(
    repeat('f', 64),
    '11111111-1111-4111-8111-111111111111',
    repeat('8', 64)
  )$$,
  'P0001',
  'recovery_grant_invalid_or_used',
  'same consumed grant cannot authorize a different credential hash'
);

select throws_ok(
  $$select * from public.set_nexus3d_device_archive_status(
    '33333333-3333-4333-8333-333333333331',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'archived'
  )$$,
  '42501',
  'device_revoked',
  'revoked device cannot be archived/restored through this action'
);

select is(
  public.archive_stale_nexus3d_devices(30),
  1,
  'stale archive reports one device archived'
);
select is(
  (select status from public.devices where installation_id = '22222222-2222-4222-8222-222222222221'),
  'archived',
  'stale archive changes device status'
);
select ok(
  (select consumed_at is not null from public.device_recovery_challenges where grant_hash = repeat('b', 64)),
  'stale archive invalidates outstanding recovery grant'
);
select is(
  (select count(*)::integer from public.device_identity_audit where installation_id = '22222222-2222-4222-8222-222222222221' and action = 'device_archived'),
  1,
  'stale archive writes a system audit event'
);
select is(
  (select count(*)::integer from public.diagnostic_reports where device_id = '22222222-2222-4222-8222-222222222222'),
  1,
  'stale archive retains diagnostic reports'
);
select is(
  (select presence_state from public.devices where installation_id = '22222222-2222-4222-8222-222222222221'),
  'offline',
  'stale archive marks presence offline'
);
select is(
  (select status from public.devices where installation_id = '66666666-6666-4666-8666-666666666661'),
  'active',
  'recent last_active_at prevents stale archive despite old last_seen_at'
);

reset role;
select * from finish();
rollback;
