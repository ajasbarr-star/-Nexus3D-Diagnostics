export type ExistingCredential = {
  tokenHash: string;
  revokedAt: string | null;
};

export type RecoveryChallenge = {
  installationId: string;
  expiresAt: string;
  consumedAt: string | null;
};

export function validateRecoveryGrant(
  challenge: RecoveryChallenge | null,
  requestedInstallationId: string,
  now: Date,
): "allowed" | "device_mismatch" | "already_used" | "expired" | "not_found" {
  if (!challenge) return "not_found";
  if (challenge.installationId.toLowerCase() !== requestedInstallationId.toLowerCase()) {
    return "device_mismatch";
  }
  if (challenge.consumedAt !== null) return "already_used";
  const expiresAt = Date.parse(challenge.expiresAt);
  if (!Number.isFinite(expiresAt) || expiresAt <= now.getTime()) return "expired";
  return "allowed";
}

/**
 * Active installations may be verified with their original credential.
 * Archived installations require an explicit Owner Admin restore action;
 * revoked installations cannot be reactivated.
 */
export function validateInstallationReactivation(
  deviceStatus: string,
  credential: ExistingCredential | null,
  presentedTokenHash: string,
): "allowed" | "installation_revoked" | "archived_requires_owner_admin_restore" | "identity_conflict" {
  if (deviceStatus === "revoked") return "installation_revoked";
  if (deviceStatus === "archived") return "archived_requires_owner_admin_restore";
  if (!credential || credential.revokedAt || credential.tokenHash !== presentedTokenHash) {
    return "identity_conflict";
  }
  return "allowed";
}

/**
 * Archive eligibility mirrors the SQL function: use the newest activity
 * timestamp, and archive only active devices strictly older than the cutoff.
 */
export function isEligibleForStaleArchive(
  status: string,
  lastSeenAt: string | null,
  lastActiveAt: string | null,
  now: Date,
  inactiveDays = 30,
): boolean {
  if (!Number.isInteger(inactiveDays) || inactiveDays < 7 || inactiveDays > 365) {
    throw new RangeError("inactiveDays must be an integer between 7 and 365");
  }
  if (status !== "active") return false;
  const timestamps = [lastSeenAt, lastActiveAt]
    .filter((value): value is string => value !== null)
    .map((value) => Date.parse(value))
    .filter((value) => Number.isFinite(value));
  const newestActivity = timestamps.length ? Math.max(...timestamps) : Number.NEGATIVE_INFINITY;
  const cutoff = now.getTime() - inactiveDays * 24 * 60 * 60 * 1000;
  return newestActivity < cutoff;
}
