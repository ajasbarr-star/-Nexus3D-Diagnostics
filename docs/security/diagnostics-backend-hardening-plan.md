# Diagnostics backend hardening plan

## Scope and safety

This branch is based on the protected Diagnostics branch and contains no live Supabase changes. It does not deploy migrations or Edge Functions, alter production data, merge PRs, or change Editor APK behavior. Preserve all existing Device IDs, device credentials, report history, offline queues, and archive/recovery rules.

## Findings and planned corrections

### P0 — automatic registration abuse
- Current `auto-register-device` accepts a caller-selected Installation ID and 64-character Device Code without an Owner Admin-issued enrollment proof.
- Risk: public inventory pollution and forged telemetry for attacker-created device records. Existing device credentials are not thereby disclosed.
- Additional correction implemented in this branch: an existing Installation ID is now rejected if a registration request presents a different workspace, even when the caller has the matching device credential. A dedicated pgTAP regression test covers the cross-workspace attempt.
- Owner Admin challenge backend is now implemented on this branch: a new authenticated Edge Function issues a 10-minute, single-use 48-hex challenge bound to the exact Installation ID and configured enrollment workspace. Issuance is limited to 3 challenges per target installation per 30 minutes and 20 per Owner Admin per hour, with advisory locks protecting concurrent quota checks. The raw challenge is returned once; only its SHA-256 hash is stored.
- New auto-registration now consumes the matching challenge in the same PostgreSQL transaction as device, credential, and audit creation. Existing registered installations continue to authenticate with their existing credential without a new challenge. A new installation without a valid challenge is rejected.
- Diagnostics app integration is implemented on this branch: Device Inventory has an Owner Admin challenge issuer that accepts the new Installation ID, displays/copies the one-time challenge, and uses the authenticated challenge endpoint.
- Editor integration is implemented on `feat/owner-admin-enrollment-challenge-client-20261202`: the native identity plugin shows the Installation ID, accepts the 48-hex challenge, encrypts it with Android Keystore, sends it only with the registration request, retains it for transient retries, and clears it only after registration succeeds. Expired/invalid challenges are cleared and the prompt is shown again.
- Deployment remains blocked until both branch CI suites pass, the Editor/Diagnostics branches are reviewed and integrated through protected PRs, and the actual Test APKs are verified on devices. No live migration or deployment has occurred.
- Remaining plan: require a short-lived, single-use server-issued enrollment challenge bound to the installation ID and workspace; consume it atomically with device + credential + audit creation. Add per-source/IP and workspace quotas where supported, and audit rejected/accepted enrollment attempts without storing raw secrets.
- Do not silently remove automatic registration until Editor compatibility and the approved enrollment UX are verified.

### P0 — one-time enrollment registration atomicity
- Current `register-device` consumes the enrollment code before inserting the device, token, and audit record.
- Implemented in this branch: one service-role-only SQL RPC transaction validates/consumes the enrollment code and creates the device, token hash, and audit event together. The plaintext token is returned only by the Edge Function response and is never persisted.

### P1 — Device Info/version history atomicity
- Current `device-presence` updates the device row before inserting an APK version-history event. A history insert failure leaves the version updated, so a retry may not recreate the missing event.
- Implemented in this branch: one service-role-only SQL RPC transaction updates presence/metadata and inserts the version-history event when the version tuple changes. Heartbeats remain idempotent and unchanged versions do not create history rows.

### P1 — report ingestion/activity atomicity
- Current `ingest-events` upserts reports, then separately updates `last_seen_at` and ignores the update error.
- Implemented in this branch: one service-role-only SQL RPC transaction upserts the deduplicated event batch and updates `last_seen_at`. It preserves the existing (device_id,event_id) idempotency key and acknowledges only after transaction success. Older reports are not deleted.

### P1 — Owner Admin brute-force controls
- Implemented on this branch: setup-code submissions from the verified, email-confirmed, consented Owner Admin identity are limited to 5 attempts per 15-minute window. The limit is enforced atomically in PostgreSQL and is independent per Auth user.
- Every permitted submission is logged; the first blocked request in each window is logged once to prevent audit-log flooding. Rejected, accepted, malformed-length, and claim-conflict outcomes use an allowlisted event vocabulary. Raw setup codes are never written to the audit log.
- A blocked user can retry after the 15-minute window expires; no permanent lockout or manual counter reset is required. Concurrent pgbench coverage verifies exactly five allowed attempts from 80 concurrent requests and checks counter integrity.

### P1 — security log and rate-limit retention
- Implemented on this branch: a service-role-only retention RPC deletes security audit events older than 180 days, inactive device API rate-limit rows older than 7 days, inactive Owner Admin setup-rate-limit rows older than 1 day, and expired/consumed enrollment challenges older than 30 days.
- Retention cleanup is idempotent and returns per-table deletion counts. pgTAP coverage checks the retention boundaries and preservation of recent records.
- Operational requirement before production use: schedule `public.cleanup_nexus3d_security_retention()` to run daily through the Supabase Cron facility, then monitor its result. This branch does not enable a production scheduler or execute cleanup against live data.

### P1 — timestamp validation
- Implemented in this branch: reject malformed timestamps and timestamps more than five minutes in the future.
- Historical timestamps remain accepted so legitimate offline report queues can upload later. No arbitrary maximum age is imposed.

## Required regression tests before PR is marked ready

1. Enrollment code is consumed only when device, credential hash, and audit row are all committed.
2. Any registration transaction failure rolls back all rows and leaves a retryable enrollment code when it was not successfully committed.
3. Concurrent attempts using one enrollment code create at most one device.
4. Device presence metadata and version-history row commit or roll back together.
5. Repeated unchanged heartbeats do not create duplicate version-history rows.
6. Diagnostic report batch and `last_seen_at` commit or roll back together.
7. Duplicate event IDs remain idempotent; no duplicate report rows are created.
8. Invalid and excessively future timestamps are rejected; valid old offline timestamps remain accepted.
9. Archived/revoked devices remain unable to ingest or reactivate through automatic registration.
10. Existing recovery retry idempotency and archive invalidation tests remain passing.

## Verification gates

- Deno unit tests and Edge Function type checks.
- SQL migration tests/pgTAP against a disposable local database, including concurrent/rollback cases.
- Full existing Diagnostics CI validation.
- No production migration, Edge Function deployment, APK build/install, or PR merge without separate explicit authorization.
