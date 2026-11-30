package com.nexus3d.diagnostics

import android.content.ContentProvider
import android.content.ContentValues
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.util.Log
import androidx.room.withTransaction
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

/**
 * Authenticated local IPC endpoint for the Nexus3D Editor Test APK.
 * The Binder package/signature check identifies the trusted app; the persistent
 * Device ID + Unique Code pair identifies one installation across both APKs.
 */
class DiagnosticBridgeProvider : ContentProvider() {
    private val database by lazy {
        DiagnosticsDatabase.open(requireNotNull(context).applicationContext)
    }

    override fun onCreate(): Boolean {
        Log.i(TAG, "Diagnostics IPC receiver initialized")
        return true
    }

    @Synchronized
    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        if (method != "ingestBatch" && method != "ping" && method != "getRecoveryGrant" && method != "ackRecoveryGrant") reject("Unsupported bridge method: $method")
        val appContext = requireNotNull(context)
        val callerUid = Binder.getCallingUid()
        val callerPackages = appContext.packageManager.getPackagesForUid(callerUid).orEmpty()
        if (!callerPackages.contains(ALLOWED_EDITOR_PACKAGE) ||
            !hasTrustedEditorSignature(appContext.packageManager, ALLOWED_EDITOR_PACKAGE)
        ) {
            Log.w(TAG, "IPC caller rejected uid=$callerUid packages=${callerPackages.joinToString(",")}")
            throw SecurityException("Only the signed Nexus3D Editor Test APK may submit diagnostic events")
        }

        val arguments = extras ?: reject("Missing IPC arguments")
        if (method == "ackRecoveryGrant") {
            val requestedDeviceId = arguments.getString("deviceId")?.trim().orEmpty()
            val expectedGrant = arguments.getString("recoveryGrant")?.trim().orEmpty()
            if (!isUuid(requestedDeviceId) || !expectedGrant.matches(Regex("(?i)^[0-9a-f]{64}$"))) {
                reject("Invalid recovery grant acknowledgement")
            }
            val acknowledged = DeviceRecoveryGrantStore.acknowledge(appContext, requestedDeviceId, expectedGrant)
            return Bundle().apply { putBoolean("acknowledged", acknowledged) }
        }
        if (method == "getRecoveryGrant") {
            val requestedDeviceId = arguments.getString("deviceId")?.trim().orEmpty()
            if (!isUuid(requestedDeviceId)) reject("Invalid recovery Device ID")
            val registration = runBlocking {
                withContext(Dispatchers.IO) {
                    database.deviceRegistrationDao().findByDeviceId(requestedDeviceId)
                }
            } ?: reject("This Diagnostics installation has no local recovery record for the selected Device ID.")
            val uniqueCode = BridgeIdentityCrypto.decrypt(
                registration.uniqueCodeIv,
                registration.uniqueCodeCiphertext
            ) ?: reject("The encrypted local Unique Code is unavailable; recovery is not possible from this Diagnostics installation.")
            if (!uniqueCode.matches(Regex("(?i)^N3D-[0-9A-F]{32}$"))
                || !constantTimeEquals(registration.uniqueCodeHash, sha256(uniqueCode))
            ) {
                reject("The local recovery identity failed integrity verification.")
            }
            val grant = DeviceRecoveryGrantStore.peek(appContext, requestedDeviceId)
                ?: reject("No valid recovery grant is prepared for this Device ID. Prepare a new grant in Device Inventory.")
            return Bundle().apply {
                putBoolean("ok", true)
                putString("deviceId", requestedDeviceId)
                putString("uniqueCode", uniqueCode)
                putString("recoveryGrant", grant.value)
                putLong("expiresAtEpochMs", grant.expiresAtEpochMs)
            }
        }
        val deviceId = arguments.getString("deviceId")?.trim().orEmpty()
        val uniqueCode = arguments.getString("uniqueCode")?.trim().orEmpty()
        if (!isUuid(deviceId)) reject("Invalid or missing installation Device ID")
        if (!isUniqueCode(uniqueCode)) reject("Missing or invalid installation Unique Code")

        val registration = runBlocking {
            withContext(Dispatchers.IO) {
                registerOrVerifyInstallation(deviceId, uniqueCode, System.currentTimeMillis())
            }
        }

        if (method == "ping") {
            val now = System.currentTimeMillis()
            val saved = appContext.getSharedPreferences(BRIDGE_PREFS, android.content.Context.MODE_PRIVATE)
                .edit()
                .putString("last_device_id", deviceId)
                .putLong("last_device_record_id", registration.id)
                .putLong("last_connected_at", now)
                .putBoolean("last_auth_verified", true)
                .commit()
            if (!saved) reject("Unable to persist authenticated bridge heartbeat")
            Log.i(TAG, "Authenticated heartbeat accepted deviceId=$deviceId recordId=${registration.id}")
            return Bundle().apply {
                putBoolean("ok", true)
                putBoolean("authenticated", true)
                putString("deviceId", deviceId)
                putLong("recordId", registration.id)
                putString("connectionStatus", "ACTIVE")
                putLong("connectedAt", now)
            }
        }

        val payload = arguments.getString("eventsJson")
            ?: reject("Missing diagnostic event payload")
        if (payload.length > MAX_PAYLOAD_CHARS) reject("Diagnostic batch exceeds the payload limit")

        val array = try {
            JSONArray(payload)
        } catch (error: Exception) {
            Log.w(TAG, "IPC payload is not valid JSON", error)
            throw IllegalArgumentException("Diagnostic payload is not valid JSON", error)
        }
        if (array.length() !in 1..MAX_BATCH_SIZE) {
            reject("Diagnostic batch must contain 1-$MAX_BATCH_SIZE events")
        }

        val accepted = ArrayList<DiagnosticEvent>(array.length())
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: reject("Invalid event at index $index")
            val source = item.optString("source")
            val severity = item.optString("severity").uppercase()
            val title = item.optString("title")
            val details = item.optString("details")
            val sessionId = item.optString("sessionId").takeIf { it.isNotBlank() }
            val timestamp = item.optLong("timestampEpochMs", System.currentTimeMillis())
            val eventId = item.optString("eventId").takeIf { it.isNotBlank() }
                ?: reject("Missing event ID at index $index")
            val eventDeviceId = item.optString("deviceId").trim()
            val eventUniqueCode = item.optString("uniqueCode").trim()
            val sequence = item.optLong("sequence", timestamp)
            val schemaVersion = item.optInt("schemaVersion", 1)

            if (!isUuid(eventId)) reject("Invalid event ID at index $index")
            if (eventDeviceId != deviceId) reject("Event Device ID does not match the authenticated installation at index $index")
            if (!eventUniqueCode.equals(uniqueCode, ignoreCase = true)) {
                reject("Event Unique Code does not match the authenticated installation at index $index")
            }
            if (sequence < 0L) reject("Invalid event sequence at index $index")
            if (schemaVersion != 1) reject("Unsupported event schema version at index $index")
            if (source !in ALLOWED_SOURCES) reject("Unsupported event source=$source at index $index")
            if (severity !in ALLOWED_SEVERITIES) reject("Unsupported event severity=$severity at index $index")
            if (title.isBlank() || title.length > 240) reject("Invalid event title at index $index")
            if (details.length > MAX_DETAILS_CHARS) reject("Event details exceed the limit at index $index")
            if (sessionId != null && sessionId.length > 128) reject("Invalid session ID at index $index")

            accepted += DiagnosticEvent(
                source = source,
                severity = severity,
                title = title,
                details = details,
                sessionId = sessionId,
                createdAtEpochMs = timestamp,
                eventId = eventId,
                deviceId = deviceId,
                sequence = sequence,
                schemaVersion = schemaVersion,
                // Unique Code authenticates the IPC call only; never copy it into reports.
                uniqueCode = ""
            )
        }

        val acknowledgedEventIds = ArrayList<String>(accepted.size)
        var inserted = 0
        var duplicates = 0
        try {
            runBlocking {
                withContext(Dispatchers.IO) {
                    database.withTransaction {
                        accepted.forEach { event ->
                            if (database.eventDao().insertIfAbsent(event)) inserted++ else duplicates++
                            acknowledgedEventIds.add(event.eventId)
                        }
                        database.deviceRegistrationDao().updateLastSeen(registration.id, System.currentTimeMillis())
                    }
                }
            }
        } catch (error: Exception) {
            Log.e(TAG, "IPC database insert failed eventCount=${accepted.size}", error)
            throw error
        }

        val now = System.currentTimeMillis()
        val heartbeatSaved = appContext.getSharedPreferences(BRIDGE_PREFS, android.content.Context.MODE_PRIVATE)
            .edit()
            .putString("last_device_id", deviceId)
            .putLong("last_device_record_id", registration.id)
            .putLong("last_connected_at", now)
            .putBoolean("last_auth_verified", true)
            .commit()
        if (!heartbeatSaved) reject("Reports were saved but connection status could not be refreshed")
        Log.i(TAG, "IPC batch stored inserted=$inserted duplicates=$duplicates acknowledged=${acknowledgedEventIds.size} deviceId=$deviceId recordId=${registration.id}")
        return Bundle().apply {
            putBoolean("ok", true)
            putBoolean("authenticated", true)
            putString("deviceId", deviceId)
            putLong("recordId", registration.id)
            putInt("accepted", accepted.size)
            putInt("inserted", inserted)
            putInt("duplicates", duplicates)
            putStringArrayList("acknowledgedEventIds", acknowledgedEventIds)
        }
    }

    /**
     * Bind Device ID and Unique Code one-to-one. The database stores only a hash of
     * the authentication code. A changed code for an existing ID, or reuse of one
     * code by a different ID, is rejected instead of silently creating a duplicate.
     */
    private suspend fun registerOrVerifyInstallation(
        deviceId: String,
        uniqueCode: String,
        now: Long
    ): DeviceRegistration {
        val dao = database.deviceRegistrationDao()
        val codeHash = sha256(uniqueCode)
        val byDeviceId = dao.findByDeviceId(deviceId)
        if (byDeviceId != null) {
            if (!constantTimeEquals(byDeviceId.uniqueCodeHash, codeHash)) {
                reject("Unique Code mismatch for an already registered Device ID")
            }
            dao.updateLastSeen(byDeviceId.id, now)
            if (byDeviceId.uniqueCodeIv.isBlank() || byDeviceId.uniqueCodeCiphertext.isBlank()) {
                val encrypted = BridgeIdentityCrypto.encrypt(uniqueCode)
                dao.updateEncryptedUniqueCode(byDeviceId.id, encrypted.iv, encrypted.ciphertext)
                return byDeviceId.copy(
                    lastSeenAtEpochMs = now,
                    uniqueCodeIv = encrypted.iv,
                    uniqueCodeCiphertext = encrypted.ciphertext
                )
            }
            return byDeviceId.copy(lastSeenAtEpochMs = now)
        }

        val byCode = dao.findByUniqueCodeHash(codeHash)
        if (byCode != null && byCode.deviceId != deviceId) {
            reject("Unique Code is already bound to a different Device ID")
        }

        val encrypted = BridgeIdentityCrypto.encrypt(uniqueCode)
        val proposed = DeviceRegistration(
            deviceId = deviceId,
            uniqueCodeHash = codeHash,
            firstSeenAtEpochMs = now,
            lastSeenAtEpochMs = now,
            uniqueCodeIv = encrypted.iv,
            uniqueCodeCiphertext = encrypted.ciphertext
        )
        val insertedId = dao.insert(proposed)
        if (insertedId > 0L) return proposed.copy(id = insertedId)

        // Resolve a concurrent insert by re-reading both unique keys and verifying
        // that the winner registered the exact same identity pair.
        val afterRace = dao.findByDeviceId(deviceId)
        if (afterRace != null && constantTimeEquals(afterRace.uniqueCodeHash, codeHash)) {
            dao.updateLastSeen(afterRace.id, now)
            return afterRace.copy(lastSeenAtEpochMs = now)
        }
        reject("Device identity registration conflict; no report was accepted")
    }

    private fun sha256(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(StandardCharsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte) }

    private fun constantTimeEquals(left: String, right: String): Boolean =
        MessageDigest.isEqual(left.toByteArray(StandardCharsets.UTF_8), right.toByteArray(StandardCharsets.UTF_8))

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? =
        throw UnsupportedOperationException("Query is not supported")

    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException("Insert is not supported")
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("Delete is not supported")
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("Update is not supported")

    private fun reject(message: String): Nothing {
        // Return only a stable, non-sensitive diagnostic code across Binder.
        // Never include Device ID, Unique Code, hashes, or payload contents.
        val code = when {
            message.startsWith("Unsupported bridge method") -> "UNSUPPORTED_METHOD"
            message == "Missing IPC arguments" -> "MISSING_ARGUMENTS"
            message.contains("Device ID") && message.contains("Invalid or missing") -> "INVALID_DEVICE_ID"
            message.contains("Unique Code") && message.contains("Missing or invalid") -> "INVALID_UNIQUE_CODE"
            message.contains("mismatch for an already registered Device ID", ignoreCase = true) -> "DEVICE_ID_CODE_MISMATCH"
            message.contains("already bound to a different Device ID", ignoreCase = true) -> "UNIQUE_CODE_ALREADY_BOUND"
            message.contains("registration conflict", ignoreCase = true) -> "REGISTRATION_CONFLICT"
            message.contains("persist authenticated bridge heartbeat", ignoreCase = true) -> "HEARTBEAT_SAVE_FAILED"
            else -> "REQUEST_VALIDATION_FAILED"
        }
        Log.w(TAG, "IPC request rejected code=$code")
        throw IllegalArgumentException("N3D_BRIDGE_REJECTED:$code")
    }

    companion object {
        private const val TAG = "Nexus3D-DiagBridge"
        private const val BRIDGE_PREFS = "nexus3d_diagnostics_bridge"
        private const val ALLOWED_EDITOR_PACKAGE = "com.nexus3d.studio.test"
        private const val ALLOWED_EDITOR_CERT_SHA256 = "99096295753f31b52fb01be570ab377ea61f4a64d40cd8d32e7e36ebc285472b"
        private const val MAX_BATCH_SIZE = 20
        private const val MAX_PAYLOAD_CHARS = 128 * 1024
        private const val MAX_DETAILS_CHARS = 24000
        private val ALLOWED_SOURCES = setOf("RDS_LOGCAT", "RIT_TRACE", "RUNTIME", "WEBGL_SHADER", "SHADOW_MAPS", "MATERIALS_TEXTURES", "DFI_CORE", "MESH_DFI", "ROOT_CAUSE", "SOURCE_AUDIT", "REPORTS")
        private val ALLOWED_SEVERITIES = setOf("VERBOSE", "DEBUG", "INFO", "WARN", "ERROR", "FATAL")

        private fun isUuid(value: String): Boolean =
            value.matches(Regex("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")) &&
                runCatching { java.util.UUID.fromString(value) }.isSuccess

        private fun isUniqueCode(value: String): Boolean =
            value.matches(Regex("(?i)^N3D-[0-9A-F]{32}$"))

        private fun hasTrustedEditorSignature(packageManager: PackageManager, packageName: String): Boolean {
            return runCatching {
                val expectedDigest = ALLOWED_EDITOR_CERT_SHA256.chunked(2)
                    .map { it.toInt(16).toByte() }.toByteArray()
                if (android.os.Build.VERSION.SDK_INT >= 28) {
                    packageManager.hasSigningCertificate(packageName, expectedDigest, PackageManager.CERT_INPUT_SHA256)
                } else {
                    @Suppress("DEPRECATION")
                    val signatures = packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures.orEmpty()
                    signatures.any { signature ->
                        val digest = MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
                        digest.contentEquals(expectedDigest)
                    }
                }
            }.getOrDefault(false)
        }
    }
}
