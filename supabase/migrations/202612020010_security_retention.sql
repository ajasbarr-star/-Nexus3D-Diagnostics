-- Bounded retention for rate-limit counters, one-time enrollment challenges,
-- and private Owner Admin security audit events.
begin;

create index if not exists nexus3d_device_api_rate_limits_updated_at_idx
  on public.nexus3d_device_api_rate_limits(updated_at);
create index if not exists nexus3d_owner_admin_setup_rate_limits_updated_at_idx
  on public.nexus3d_owner_admin_setup_rate_limits(updated_at);

create or replace function public.cleanup_nexus3d_security_retention()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_security_events bigint := 0;
  v_device_limits bigint := 0;
  v_owner_limits bigint := 0;
  v_challenges bigint := 0;
  v_now timestamptz := clock_timestamp();
begin
  delete from public.nexus3d_security_events
   where occurred_at < v_now - interval '180 days';
  get diagnostics v_security_events = row_count;

  delete from public.nexus3d_device_api_rate_limits
   where updated_at < v_now - interval '7 days';
  get diagnostics v_device_limits = row_count;

  delete from public.nexus3d_owner_admin_setup_rate_limits
   where updated_at < v_now - interval '1 day';
  get diagnostics v_owner_limits = row_count;

  delete from public.nexus3d_auto_enrollment_challenges
   where created_at < v_now - interval '30 days'
     and (consumed_at is not null or expires_at <= v_now);
  get diagnostics v_challenges = row_count;

  return jsonb_build_object(
    'security_events_deleted', v_security_events,
    'device_rate_limits_deleted', v_device_limits,
    'owner_admin_rate_limits_deleted', v_owner_limits,
    'enrollment_challenges_deleted', v_challenges,
    'retention_policy_days', jsonb_build_object(
      'security_events', 180,
      'device_rate_limits_inactive', 7,
      'owner_admin_rate_limits_inactive', 1,
      'expired_or_consumed_challenges', 30
    )
  );
end;
$$;

revoke all on function public.cleanup_nexus3d_security_retention() from public, anon, authenticated;
grant execute on function public.cleanup_nexus3d_security_retention() to service_role;

commit;
