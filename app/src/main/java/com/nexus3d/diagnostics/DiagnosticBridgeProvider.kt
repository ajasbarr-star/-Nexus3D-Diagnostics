package com.nexus3d.diagnostics

import android.content.ContentProvider
import android.content.ContentValues
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.util.Log
import androidx.room.Room
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/**
 * Private-by-identity IPC endpoint for the Nexus3D Editor Test APK.
 * Every call validates the Binder caller UID, exact Editor package, and pinned signing certificate.
 */
class DiagnosticBridgeProvider : ContentProvider() {
    private val database by lazy {
        Room.databaseBuilder(
            requireNotNull(context).applicationContext,
            DiagnosticsDatabase::class.java,
            "nexus3d-diagnostics.db"
        ).addMigrations(
            DiagnosticsDatabase.MIGRATION_1_2,
            DiagnosticsDatabase.MIGRATION_2_3,
            DiagnosticsDatabase.MIGRATION_3_4,
            DiagnosticsDatabase.MIGRATION_4_5
        )
            .build()
    }

    override fun onCreate(): Boolean {
        Log.i(TAG, "Diagnostics IPC receiver initialized")
        return true
    }

    @Synchronized
    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        if (method != "ingestBatch" && method != "ping") reject("Unsupported bridge method: $method")
        val appContext = requireNotNull(context)
        val callerUid = Binder.getCallingUid()
        val callerPackages = appContext.packageManager.getPackagesForUid(callerUid).orEmpty()
        Log.i(TAG, "IPC call received uid=$callerUid packages=${callerPackages.joinToString(",")}")
        if (!callerPackages.contains(ALLOWED_EDITOR_PACKAGE) ||
            !hasTrustedEditorSignature(appContext.packageManager, ALLOWED_EDITOR_PACKAGE)
        ) {
            Log.w(TAG, "IPC caller rejected uid=$callerUid packages=${callerPackages.joinToString(",")}")
            throw SecurityException("Only the signed Nexus3D Editor Test APK may submit diagnostic events")
        }

        if (method == "ping") {
            val deviceId = extras?.getString("deviceId")?.trim().orEmpty()
            if (!isUuid(deviceId)) reject("Invalid installation ID in bridge heartbeat")
            val saved = appContext.getSharedPreferences("nexus3d_diagnostics_bridge", android.content.Context.MODE_PRIVATE)
                .edit()
                .putString("last_device_id", deviceId)
                .putLong("last_connected_at", System.currentTimeMillis())
                .commit()
            if (!saved) reject("Unable to persist bridge heartbeat")
            Log.i(TAG, "Authenticated Editor bridge heartbeat accepted deviceId=$deviceId")
            return Bundle().apply { putBoolean("ok", true); putLong("connectedAt", System.currentTimeMillis()) }
        }

        val payload = extras?.getString("eventsJson")
            ?: reject("Missing diagnostic event payload")
        if (payload.length > MAX_PAYLOAD_CHARS) {
            reject("Diagnostic batch exceeds the payload limit")
        }

        val array = try { JSONArray(payload) } catch (error: Exception) {
            Log.w(TAG, "IPC payload is not valid JSON", error)
            throw error
        }
        Log.i(TAG, "IPC payload parsed eventCount=${array.length()} payloadChars=${payload.length}")
        if (array.length() !in 1..MAX_BATCH_SIZE) {
            reject("Diagnostic batch must contain 1-$MAX_BATCH_SIZE events")
        }

        val accepted = ArrayList<DiagnosticEvent>(array.length())
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index)
                ?: reject("Invalid event at index $index")
            val source = item.optString("source")
            val severity = item.optString("severity").uppercase()
            val title = item.optString("title")
            val details = item.optString("details")
            val sessionId = item.optString("sessionId").takeIf { it.isNotBlank() }
            val timestamp = item.optLong("timestampEpochMs", System.currentTimeMillis())
            val eventId = item.optString("eventId").takeIf { it.isNotBlank() }
                ?: reject("Missing event ID at index $index")
            val deviceId = item.optString("deviceId").takeIf { it.isNotBlank() }
                ?: "local-bridge-unknown"
            val uniqueCode = item.optString("uniqueCode").trim()
            if (!uniqueCode.matches(Regex("(?i)^N3D-[0-9A-F]{32}$"))) {
                reject("Missing or invalid installation Unique Code at index $index")
            }
            val sequence = item.optLong("sequence", timestamp)
            val schemaVersion = item.optInt("schemaVersion", 1)

            if (!isUuid(eventId)) reject("Invalid event ID at index $index")
            if (deviceId != "local-bridge-unknown" && !isUuid(deviceId)) {
                reject("Invalid device ID at index $index")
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
                uniqueCode = uniqueCode
            )
        }

        // Idempotent delivery: retries of an already-stored event are acknowledged,
        // but never inserted a second time. The synchronized provider call serializes
        // this check-and-insert sequence within the Diagnostics process.
        val acknowledgedEventIds = ArrayList<String>(accepted.size)
        var inserted = 0
        var duplicates = 0
        try {
            runBlocking {
                withContext(Dispatchers.IO) {
                accepted.forEach { event ->
                    if (database.eventDao().insertIfAbsent(event)) {
                        inserted += 1
                    } else {
                        duplicates += 1
                    }
                    acknowledgedEventIds.add(event.eventId)
                }
                }
            }
        } catch (error: Exception) {
            Log.e(TAG, "IPC database insert failed eventCount=${accepted.size}", error)
            throw error
        }
        Log.i(TAG, "IPC batch stored inserted=$inserted duplicates=$duplicates acknowledged=${acknowledgedEventIds.size}")
        return Bundle().apply {
            putBoolean("ok", true)
            putInt("accepted", accepted.size)
            putInt("inserted", inserted)
            putInt("duplicates", duplicates)
            putStringArrayList("acknowledgedEventIds", acknowledgedEventIds)
        }
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? =
        throw UnsupportedOperationException("Query is not supported")

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("Insert is not supported")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Delete is not supported")

    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Update is not supported")

    private fun reject(message: String): Nothing {
        Log.w(TAG, "IPC batch rejected: $message")
        throw IllegalArgumentException(message)
    }

    companion object {
        private const val TAG = "Nexus3D-DiagBridge"
        private const val ALLOWED_EDITOR_PACKAGE = "com.nexus3d.studio.test"
        // SHA-256 signing-certificate digest from the verified Nexus3D Editor Test APK.
        // Update only when the Editor Test APK signing key is intentionally rotated.
        private const val ALLOWED_EDITOR_CERT_SHA256 = "99096295753f31b52fb01be570ab377ea61f4a64d40cd8d32e7e36ebc285472b"
        private const val MAX_BATCH_SIZE = 20
        private const val MAX_PAYLOAD_CHARS = 128 * 1024
        private const val MAX_DETAILS_CHARS = 24000
        private val ALLOWED_SOURCES = setOf("RDS_LOGCAT", "RIT_TRACE", "RUNTIME", "WEBGL_SHADER", "SHADOW_MAPS", "MATERIALS_TEXTURES", "DFI_CORE", "MESH_DFI", "ROOT_CAUSE", "SOURCE_AUDIT", "REPORTS")

        private fun hasTrustedEditorSignature(packageManager: PackageManager, packageName: String): Boolean {
            return runCatching {
                val expectedDigest = ALLOWED_EDITOR_CERT_SHA256.chunked(2)
                    .map { it.toInt(16).toByte() }.toByteArray()
                if (android.os.Build.VERSION.SDK_INT >= 28) {
                    packageManager.hasSigningCertificate(
                        packageName,
                        expectedDigest,
                        PackageManager.CERT_INPUT_SHA256
                    )
                } else {
                    @Suppress("DEPRECATION")
                    val signatures = packageManager.getPackageInfo(
                        packageName,
                        PackageManager.GET_SIGNATURES
                    ).signatures.orEmpty()
                    signatures.any { signature ->
                        val digest = MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
                        digest.contentEquals(expectedDigest)
                    }
                }
            }.getOrDefault(false)
        }

        private fun isUuid(value: String): Boolean =
            value.matches(Regex("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")) &&
                runCatching { java.util.UUID.fromString(value) }.isSuccess
        private val ALLOWED_SEVERITIES = setOf("VERBOSE", "DEBUG", "INFO", "WARN", "ERROR", "FATAL")
    }
}
