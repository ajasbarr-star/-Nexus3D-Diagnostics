-- Enforce the confirmed Diagnostics access rule: only the active registered
-- Owner Admin account may read any diagnostic report. No report rows are changed.
drop policy if exists "owners and central admin read reports" on public.diagnostic_reports;
drop policy if exists "owners read own reports" on public.diagnostic_reports;
drop policy if exists "registered admin reads all reports" on public.diagnostic_reports;

create policy "registered admin reads all reports"
on public.diagnostic_reports
for select
to authenticated
using (public.is_nexus3d_owner_admin());

revoke select on public.diagnostic_reports from anon, authenticated;
grant select on public.diagnostic_reports to authenticated;

comment on policy "registered admin reads all reports" on public.diagnostic_reports is
'Only an authenticated account with an active owner_admin registration may read global and per-user diagnostic reports.';
