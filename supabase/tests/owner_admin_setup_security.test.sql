begin;

select plan(23);

insert into auth.users(id, email, email_confirmed_at)
values
  ('a1111111-1111-4111-8111-111111111111', 'owner-setup-limit-a@example.invalid', now()),
  ('a2222222-2222-4222-8222-222222222222', 'owner-setup-limit-b@example.invalid', now())
on conflict (id) do nothing;

select ok(
  (select relrowsecurity from pg_class where oid = 'public.nexus3d_owner_admin_setup_rate_limits'::regclass),
  'Owner Admin setup rate-limit table has RLS enabled'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'public.nexus3d_security_events'::regclass),
  'security event table has RLS enabled'
);
select ok(
  not has_function_privilege('anon', 'public.consume_nexus3d_owner_admin_setup_attempt(uuid,integer,integer)', 'EXECUTE'),
  'anon cannot execute Owner Admin setup rate-limit RPC'
);
select ok(
  not has_function_privilege('authenticated', 'public.consume_nexus3d_owner_admin_setup_attempt(uuid,integer,integer)', 'EXECUTE'),
  'authenticated cannot execute Owner Admin setup rate-limit RPC directly'
);
select ok(
  has_function_privilege('service_role', 'public.consume_nexus3d_owner_admin_setup_attempt(uuid,integer,integer)', 'EXECUTE'),
  'service_role can execute Owner Admin setup rate-limit RPC'
);
select ok(
  not has_function_privilege('anon', 'public.record_nexus3d_owner_admin_security_event(uuid,text)', 'EXECUTE'),
  'anon cannot execute security event RPC'
);
select ok(
  not has_function_privilege('authenticated', 'public.record_nexus3d_owner_admin_security_event(uuid,text)', 'EXECUTE'),
  'authenticated cannot execute security event RPC directly'
);
select ok(
  has_function_privilege('service_role', 'public.record_nexus3d_owner_admin_security_event(uuid,text)', 'EXECUTE'),
  'service_role can execute security event RPC'
);
select ok(
  not has_table_privilege('authenticated', 'public.nexus3d_security_events', 'SELECT'),
  'authenticated cannot read private security events'
);

set local role service_role;

select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a1111111-1111-4111-8111-111111111111', 5, 900),
  true,
  'first setup-code attempt is allowed'
);
select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a1111111-1111-4111-8111-111111111111', 5, 900),
  true,
  'second setup-code attempt is allowed'
);
select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a1111111-1111-4111-8111-111111111111', 5, 900),
  true,
  'third setup-code attempt is allowed'
);
select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a1111111-1111-4111-8111-111111111111', 5, 900),
  true,
  'fourth setup-code attempt is allowed'
);
select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a1111111-1111-4111-8111-111111111111', 5, 900),
  true,
  'fifth setup-code attempt is allowed'
);
select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a1111111-1111-4111-8111-111111111111', 5, 900),
  false,
  'sixth setup-code attempt is blocked'
);
select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a2222222-2222-4222-8222-222222222222', 5, 900),
  true,
  'a separate verified account has an independent rate-limit bucket'
);
select is(
  (select count(*)::integer from public.nexus3d_security_events
    where actor_auth_user_id = 'a1111111-1111-4111-8111-111111111111'
      and event_type = 'owner_admin_setup_attempt'),
  5,
  'the five permitted attempts are logged'
);
select is(
  (select count(*)::integer from public.nexus3d_security_events
    where actor_auth_user_id = 'a1111111-1111-4111-8111-111111111111'
      and event_type = 'owner_admin_setup_rate_limited'),
  1,
  'only the first blocked attempt in a window creates a rate-limit event'
);

update public.nexus3d_owner_admin_setup_rate_limits
   set window_started_at = now() - interval '16 minutes'
 where auth_user_id = 'a1111111-1111-4111-8111-111111111111';

select is(
  public.consume_nexus3d_owner_admin_setup_attempt('a1111111-1111-4111-8111-111111111111', 5, 900),
  true,
  'setup-code attempts are allowed again after the 15-minute window expires'
);
select is(
  (select attempt_count::integer from public.nexus3d_owner_admin_setup_rate_limits
    where auth_user_id = 'a1111111-1111-4111-8111-111111111111'),
  1,
  'expired setup-code rate-limit counter resets atomically'
);
select lives_ok(
  $$select public.record_nexus3d_owner_admin_security_event(
    'a1111111-1111-4111-8111-111111111111',
    'owner_admin_setup_code_rejected'
  )$$,
  'failed setup-code verification can be recorded'
);
select is(
  (select count(*)::integer from public.nexus3d_security_events
    where actor_auth_user_id = 'a1111111-1111-4111-8111-111111111111'
      and event_type = 'owner_admin_setup_code_rejected'),
  1,
  'failed setup-code event is persisted'
);
select throws_ok(
  $$select public.record_nexus3d_owner_admin_security_event(
    'a1111111-1111-4111-8111-111111111111',
    'arbitrary_event'
  )$$,
  '22023',
  'invalid_owner_admin_security_event',
  'security event RPC rejects unapproved event types'
);

reset role;
select * from finish();
rollback;
