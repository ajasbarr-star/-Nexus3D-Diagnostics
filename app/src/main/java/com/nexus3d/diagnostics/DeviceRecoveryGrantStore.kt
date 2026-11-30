package com.nexus3d.diagnostics

import android.content.Context
import java.security.MessageDigest
import java.util.Locale

/**
 * Short-lived recovery grants are encrypted at rest.
 * The signed Editor may read a grant, but it is removed only after the Editor
 * confirms that the restored identity was durably persisted.
 */
/**
 * Recovery expiry blocks a new restore attempt, but does not block a signed
 * Editor from acknowledging a restore it already persisted.
 */
internal fun canReadRecoveryGrant(expiresAtEpochMs: Long, nowEpochMs: Long): Boolean =
    expiresAtEpochMs > nowEpochMs

internal fun canAcknowledgeRecoveryGrant(
    expectedGrantMatches: Boolean,
    expiresAtEpochMs: Long,
    nowEpochMs: Long,
): Boolean = expectedGrantMatches && expiresAtEpochMs > 0L && nowEpochMs > 0L

object DeviceRecoveryGrantStore {
    private const val PREFS = "nexus3d_device_recovery_grants"
    private const val ACK_HASH_SUFFIX = "_ack_hash"

    data class Grant(val installationId: String, val value: String, val expiresAtEpochMs: Long)

    fun save(context: Context, installationId: String, value: String, expiresAt: String): Boolean {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        require(normalizedId.matches(Regex("^[0-9a-f-]{36}$")))
        require(value.matches(Regex("(?i)^[0-9a-f]{64}$")))

        // Supabase/Postgres may return microsecond fractions and an ISO +00:00 offset.
        val normalizedExpiry = expiresAt.replace(
            Regex("\\.(\\d{3})\\d+(?=Z$|[+-]\\d{2}:\\d{2}$)")
        ) { match ->
            "." + match.groupValues[1]
        }
        val normalizedOffsetExpiry = normalizedExpiry
            .replace(Regex("Z$"), "+0000")
            .replace(Regex("([+-]\\d{2}):(\\d{2})$")) { match ->
                match.groupValues[1] + match.groupValues[2]
            }

        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        val expiresAtMs = runCatching {
            requireNotNull(parser.parse(normalizedOffsetExpiry)).time
        }.getOrElse {
            val fallback = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ssZ", java.util.Locale.US).apply {
                timeZone = java.util.TimeZone.getTimeZone("UTC")
                isLenient = false
            }
            requireNotNull(fallback.parse(normalizedOffsetExpiry)).time
        }
        require(expiresAtMs > System.currentTimeMillis())

        val encrypted = BridgeIdentityCrypto.encrypt(value)
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("${normalizedId}_iv", encrypted.iv)
            .putString("${normalizedId}_cipher", encrypted.ciphertext)
            .putLong("${normalizedId}_expires", expiresAtMs)
            .remove(normalizedId + ACK_HASH_SUFFIX)
            .commit()
    }

    @Synchronized
    fun peek(context: Context, installationId: String): Grant? =
        read(context, installationId, expectedValue = null, consume = false)

    @Synchronized
    fun consume(context: Context, installationId: String, expectedValue: String? = null): Grant? =
        read(context, installationId, expectedValue, consume = true)

    /**
     * Acknowledgement is idempotent for the last consumed grant. Only a SHA-256
     * digest is retained, never the recovery secret itself.
     *
     * Grant expiry limits recovery authorization, not acknowledgement of an
     * identity that the trusted Editor has already persisted. Keep the encrypted
     * grant until that exact acknowledgement arrives, even after the five-minute
     * recovery window, so a delayed IPC retry can complete safely.
     */
    @Synchronized
    fun acknowledge(context: Context, installationId: String, expectedValue: String): Boolean {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$")) ||
            !expectedValue.matches(Regex("(?i)^[0-9a-f]{64}$"))
        ) return false

        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null)
        val ciphertext = prefs.getString(cipherKey, null)
        val expectedHash = sha256(expectedValue.lowercase(Locale.ROOT))
        if (iv == null || ciphertext == null) {
            val priorAck = prefs.getString(normalizedId + ACK_HASH_SUFFIX, null) ?: return false
            return MessageDigest.isEqual(
                priorAck.toByteArray(Charsets.US_ASCII),
                expectedHash.toByteArray(Charsets.US_ASCII)
            )
        }

        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext) ?: return false
        val grantMatches = MessageDigest.isEqual(
            value.lowercase(Locale.ROOT).toByteArray(Charsets.US_ASCII),
            expectedValue.lowercase(Locale.ROOT).toByteArray(Charsets.US_ASCII)
        )
        val expiresAt = prefs.getLong(expiryKey, 0L)
        if (!canAcknowledgeRecoveryGrant(grantMatches, expiresAt, System.currentTimeMillis())) return false

        return prefs.edit()
            .remove(ivKey)
            .remove(cipherKey)
            .remove(expiryKey)
            .putString(normalizedId + ACK_HASH_SUFFIX, expectedHash)
            .commit()
    }

    private fun sha256(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(Charsets.US_ASCII))
            .joinToString("") { "%02x".format(it) }

    private fun read(
        context: Context,
        installationId: String,
        expectedValue: String?,
        consume: Boolean
    ): Grant? {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$"))) return null

        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null) ?: return null
        val ciphertext = prefs.getString(cipherKey, null) ?: return null
        val expiresAt = prefs.getLong(expiryKey, 0L)

        fun clearInvalid(): Boolean =
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()

        // Expired grants cannot be read or consumed for recovery. Do not delete
        // them here: the trusted Editor may still need to acknowledge a restore
        // that it persisted before expiry but whose IPC ACK was delayed.
        if (!canReadRecoveryGrant(expiresAt, System.currentTimeMillis())) return null

        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext)
        if (value == null || !value.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
            clearInvalid()
            return null
        }
        if (expectedValue != null && !MessageDigest.isEqual(
                value.lowercase(Locale.ROOT).toByteArray(),
                expectedValue.trim().lowercase(Locale.ROOT).toByteArray()
            )
        ) return null

        if (consume && !clearInvalid()) return null
        return Grant(normalizedId, value, expiresAt)
    }
}
