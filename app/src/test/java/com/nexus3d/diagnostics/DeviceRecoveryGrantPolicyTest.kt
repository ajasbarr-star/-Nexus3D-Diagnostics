package com.nexus3d.diagnostics

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceRecoveryGrantPolicyTest {
    @Test
    fun expiredGrantCannotStartOrAuthorizeANewRestore() {
        val now = 1_800_000_000_000L
        val expiredAt = now - 1L

        assertFalse(canReadRecoveryGrant(expiredAt, now))
    }

    @Test
    fun exactExpiredGrantCanStillBeAcknowledgedAfterPersistedRestore() {
        val now = 1_800_000_000_000L
        val expiredAt = now - 60_000L

        assertTrue(canAcknowledgeRecoveryGrant(
            expectedGrantMatches = true,
            expiresAtEpochMs = expiredAt,
            nowEpochMs = now,
        ))
    }

    @Test
    fun acknowledgementRejectsDifferentGrantAndInvalidExpiryMetadata() {
        val now = 1_800_000_000_000L

        assertFalse(canAcknowledgeRecoveryGrant(false, now - 60_000L, now))
        assertFalse(canAcknowledgeRecoveryGrant(true, 0L, now))
    }
}
