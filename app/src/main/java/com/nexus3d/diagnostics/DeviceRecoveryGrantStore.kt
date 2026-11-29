package com.nexus3d.diagnostics

import android.content.Context
import java.util.Locale

/**
 * Short-lived one-time recovery grants are encrypted at rest and consumed once
 * by the signature-verified Editor IPC caller.
 */
object DeviceRecoveryGrantStore {
    private const val PREFS = "nexus3d_device_recovery_grants"

    data class Grant(val installationId: String, val value: String, val expiresAtEpochMs: Long)

    fun save(context: Context, installationId: String, value: String, expiresAt: String): Boolean {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        require(normalizedId.matches(Regex("^[0-9a-f-]{36}$")))
        require(value.matches(Regex("(?i)^[0-9a-f]{64}$")))
        // Postgres may return microsecond fractions and an ISO +00:00 offset.
        val normalizedExpiry = expiresAt.replace(
            Regex("\\.(\\d{3})\\d+(?=Z$|[+-]\\d{2}:\\d{2}$)"),
            ".${'
        )
        // Use the legacy RFC-822 offset parser for compatibility with minSdk 23.
        val normalizedOffsetExpiry = normalizedExpiry
            .replace(Regex("Z$"), "+0000")
            .replace(Regex("([+-]\\d{2}):(\\d{2})$"), "${'
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        val expiresAtMs = runCatching { requireNotNull(parser.parse(normalizedOffsetExpiry)).time }.getOrElse {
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
            .commit()
    }

    @Synchronized
    fun consume(context: Context, installationId: String): Grant? {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$"))) return null
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null) ?: return null
        val ciphertext = prefs.getString(cipherKey, null) ?: return null
        val expiresAt = prefs.getLong(expiryKey, 0L)
        if (expiresAt <= System.currentTimeMillis()) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext)
        if (value == null || !value.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        if (!prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()) return null
        return Grant(normalizedId, value, expiresAt)
    }
}
}1"
        )
        // Use the legacy RFC-822 offset parser for compatibility with minSdk 23.
        val normalizedOffsetExpiry = normalizedExpiry
            .replace(Regex("Z$"), "+0000")
            .replace(Regex("([+-]\\d{2}):(\\d{2})$"), "$1$2")
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        val expiresAtMs = runCatching { requireNotNull(parser.parse(normalizedOffsetExpiry)).time }.getOrElse {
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
            .commit()
    }

    @Synchronized
    fun consume(context: Context, installationId: String): Grant? {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$"))) return null
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null) ?: return null
        val ciphertext = prefs.getString(cipherKey, null) ?: return null
        val expiresAt = prefs.getLong(expiryKey, 0L)
        if (expiresAt <= System.currentTimeMillis()) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext)
        if (value == null || !value.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        if (!prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()) return null
        return Grant(normalizedId, value, expiresAt)
    }
}
}1${'
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        val expiresAtMs = runCatching { requireNotNull(parser.parse(normalizedOffsetExpiry)).time }.getOrElse {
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
            .commit()
    }

    @Synchronized
    fun consume(context: Context, installationId: String): Grant? {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$"))) return null
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null) ?: return null
        val ciphertext = prefs.getString(cipherKey, null) ?: return null
        val expiresAt = prefs.getLong(expiryKey, 0L)
        if (expiresAt <= System.currentTimeMillis()) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext)
        if (value == null || !value.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        if (!prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()) return null
        return Grant(normalizedId, value, expiresAt)
    }
}
}1"
        )
        // Use the legacy RFC-822 offset parser for compatibility with minSdk 23.
        val normalizedOffsetExpiry = normalizedExpiry
            .replace(Regex("Z$"), "+0000")
            .replace(Regex("([+-]\\d{2}):(\\d{2})$"), "$1$2")
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        val expiresAtMs = runCatching { requireNotNull(parser.parse(normalizedOffsetExpiry)).time }.getOrElse {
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
            .commit()
    }

    @Synchronized
    fun consume(context: Context, installationId: String): Grant? {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$"))) return null
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null) ?: return null
        val ciphertext = prefs.getString(cipherKey, null) ?: return null
        val expiresAt = prefs.getLong(expiryKey, 0L)
        if (expiresAt <= System.currentTimeMillis()) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext)
        if (value == null || !value.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        if (!prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()) return null
        return Grant(normalizedId, value, expiresAt)
    }
}
}2")
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        val expiresAtMs = runCatching { requireNotNull(parser.parse(normalizedOffsetExpiry)).time }.getOrElse {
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
            .commit()
    }

    @Synchronized
    fun consume(context: Context, installationId: String): Grant? {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$"))) return null
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null) ?: return null
        val ciphertext = prefs.getString(cipherKey, null) ?: return null
        val expiresAt = prefs.getLong(expiryKey, 0L)
        if (expiresAt <= System.currentTimeMillis()) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext)
        if (value == null || !value.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        if (!prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()) return null
        return Grant(normalizedId, value, expiresAt)
    }
}
}1"
        )
        // Use the legacy RFC-822 offset parser for compatibility with minSdk 23.
        val normalizedOffsetExpiry = normalizedExpiry
            .replace(Regex("Z$"), "+0000")
            .replace(Regex("([+-]\\d{2}):(\\d{2})$"), "$1$2")
        val parser = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", java.util.Locale.US).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        val expiresAtMs = runCatching { requireNotNull(parser.parse(normalizedOffsetExpiry)).time }.getOrElse {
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
            .commit()
    }

    @Synchronized
    fun consume(context: Context, installationId: String): Grant? {
        val normalizedId = installationId.lowercase(Locale.ROOT)
        if (!normalizedId.matches(Regex("^[0-9a-f-]{36}$"))) return null
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivKey = "${normalizedId}_iv"
        val cipherKey = "${normalizedId}_cipher"
        val expiryKey = "${normalizedId}_expires"
        val iv = prefs.getString(ivKey, null) ?: return null
        val ciphertext = prefs.getString(cipherKey, null) ?: return null
        val expiresAt = prefs.getLong(expiryKey, 0L)
        if (expiresAt <= System.currentTimeMillis()) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        val value = BridgeIdentityCrypto.decrypt(iv, ciphertext)
        if (value == null || !value.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
            prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()
            return null
        }
        if (!prefs.edit().remove(ivKey).remove(cipherKey).remove(expiryKey).commit()) return null
        return Grant(normalizedId, value, expiresAt)
    }
}
