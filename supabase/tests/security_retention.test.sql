begin;

select plan(14);

select ok(
  not has_function_privilege('anon', 'public.cleanup_nexus3d_security_retention()', 'EXECUTE'),
  'anon cannot execute retention cleanup'
);
select ok(
  not has_function_privilege('authenticated', 'public.cleanup_nexus3d_security_retention()', 'EXECUTE'),
  'authenticated cannot execute retention cleanup'
);
select ok(
  has_function_privilege('service_role', 'public.cleanup_nexus3d_security_retention()', 'EXECUTE'),
  'service_role can execute retention cleanup'
);

insert into auth.users(id, email, email_confirmed_at)
values ('a4444444-4444-4444-8444-444444444444', 'retention-test@example.invalid', now())
on conflict (id) do nothing;

set local role service_role;

insert into public.nexus3d_security_events(actor_auth_user_id,event_type,occurred_at)
values
 ('a4444444-4444-4444-8444-444444444444','owner_admin_setup_attempt',now()-interval '181 days'),
 ('a4444444-4444-4444-8444-444444444444','owner_admin_setup_attempt',now()-interval '179 days');

insert into public.nexus3d_device_api_rate_limits(
 installation_id,endpoint,window_started_at,request_count,updated_at
) values
 ('a4444444-4444-4444-8444-444444444444','presence',now()-interval '8 days',1,now()-interval '8 days'),
 ('a4444444-4444-4444-8444-444444444444','ingest-events',now(),1,now());

insert into public.nexus3d_owner_admin_setup_rate_limits(
 auth_user_id,window_started_at,attempt_count,updated_at
) values
 ('a4444444-4444-4444-8444-444444444444',now()-interval '2 days',1,now()-interval '2 days');

select is(
 (public.cleanup_nexus3d_security_retention()->>'security_events_deleted')::integer,
 1,
 'security audit events older than 180 days are deleted'
);
select is(
 (select count(*)::integer from public.nexus3d_security_events
  where actor_auth_user_id='a4444444-4444-4444-8444-444444444444'),
 1,
 'security audit events within 180 days are retained'
);
select is(
 (select count(*)::integer from public.nexus3d_device_api_rate_limits
  where installation_id='a4444444-4444-4444-8444-444444444444'),
 1,
 'inactive device rate-limit rows are cleaned while recent rows remain'
);
select is(
 (select count(*)::integer from public.nexus3d_owner_admin_setup_rate_limits
  where auth_user_id='a4444444-4444-4444-8444-444444444444'),
 0,
 'inactive Owner Admin rate-limit rows are cleaned after one day'
);
select is(
 (public.cleanup_nexus3d_security_retention()->>'security_events_deleted')::integer,
 0,
 'retention cleanup is safe to run repeatedly'
);
select is(
 (public.cleanup_nexus3d_security_retention()->>'device_rate_limits_deleted')::integer,
 0,
 'second cleanup does not delete recent device rate-limit state'
);

reset role;
select * from finish();
rollback;
