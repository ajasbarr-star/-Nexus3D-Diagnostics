import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  isEligibleForStaleArchive,
  validateInstallationReactivation,
  validateRecoveryGrant,
} from "../_shared/device-lifecycle.ts";

Deno.test("archives active device only when both activity timestamps exceed 30 days", () => {
  const now = new Date("2026-11-26T12:00:00.000Z");
  assertEquals(isEligibleForStaleArchive("active", "2026-10-26T11:59:59.000Z", null, now), true);
  assertEquals(isEligibleForStaleArchive("active", "2026-10-01T00:00:00.000Z", "2026-11-01T00:00:00.000Z", now), false);
  assertEquals(isEligibleForStaleArchive("active", null, "2026-11-25T00:00:00.000Z", now), false);
  assertEquals(isEligibleForStaleArchive("active", null, null, now), true);
});

Deno.test("does not archive devices that are not active", () => {
  const now = new Date("2026-11-26T12:00:00.000Z");
  assertEquals(isEligibleForStaleArchive("archived", null, null, now), false);
  assertEquals(isEligibleForStaleArchive("revoked", null, null, now), false);
});

Deno.test("rejects invalid inactivity thresholds", () => {
  const now = new Date("2026-11-26T12:00:00.000Z");
  let lowRejected = false;
  let highRejected = false;
  try { isEligibleForStaleArchive("active", null, null, now, 6); } catch { lowRejected = true; }
  try { isEligibleForStaleArchive("active", null, null, now, 366); } catch { highRejected = true; }
  assertEquals(lowRejected, true);
  assertEquals(highRejected, true);
});

Deno.test("does not automatically reactivate archived installations", () => {
  assertEquals(validateInstallationReactivation("archived", {
    tokenHash: "abc123",
    revokedAt: null,
  }, "abc123"), "archived_requires_owner_admin_restore");
});

Deno.test("allows active installation verification with the original valid credential", () => {
  assertEquals(validateInstallationReactivation("active", {
    tokenHash: "abc123",
    revokedAt: null,
  }, "abc123"), "allowed");
});

Deno.test("rejects revoked installation even if credential matches", () => {
  assertEquals(validateInstallationReactivation("revoked", {
    tokenHash: "abc123",
    revokedAt: null,
  }, "abc123"), "installation_revoked");
});

Deno.test("rejects missing, revoked, or mismatched credentials", () => {
  assertEquals(validateInstallationReactivation("active", null, "abc123"), "identity_conflict");
  assertEquals(validateInstallationReactivation("active", {
    tokenHash: "abc123",
    revokedAt: "2026-11-01T00:00:00.000Z",
  }, "abc123"), "identity_conflict");
  assertEquals(validateInstallationReactivation("active", {
    tokenHash: "different",
    revokedAt: null,
  }, "abc123"), "identity_conflict");
});

Deno.test("recovery grants require matching device, unexpired time and unused state", () => {
  const now = new Date("2026-11-30T12:00:00.000Z");
  const challenge = {
    installationId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    expiresAt: "2026-11-30T12:05:00.000Z",
    consumedAt: null,
  };
  assertEquals(validateRecoveryGrant(challenge, challenge.installationId, now), "allowed");
  assertEquals(validateRecoveryGrant(challenge, "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", now), "device_mismatch");
  assertEquals(validateRecoveryGrant({ ...challenge, consumedAt: now.toISOString() }, challenge.installationId, now), "already_used");
  assertEquals(validateRecoveryGrant({ ...challenge, expiresAt: "2026-11-30T11:59:59.000Z" }, challenge.installationId, now), "expired");
});
