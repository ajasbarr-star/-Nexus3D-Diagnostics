package com.nexus3d.diagnostics

import android.content.Context
import android.net.Uri
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import org.json.JSONArray
import java.net.HttpURLConnection
import java.net.URLEncoder
import java.net.URL

data class EnrollmentCode(
    val code: String,
    val expiresAt: String,
    val expiresInSeconds: Int
)

data class AutoEnrollmentChallenge(
    val installationId: String,
    val challenge: String,
    val expiresAt: String,
    val expiresInSeconds: Int
)

data class DeviceRecoveryGrant(
    val installationId: String,
    val grant: String,
    val expiresAt: String,
    val expiresInSeconds: Int
)

class SupabaseAccountRepository(context: Context) {
    companion object {
        private const val SUPABASE_URL = "https://rupftghvjmalntjoesnv.supabase.co"
        private const val SUPABASE_KEY = "sb_publishable_t3-BF5smZ21bzc59TVrYIw_4MHGG3Dq"
        private const val AUTH_REDIRECT_URI = "com.nexus3d.diagnostics://auth-callback"
        private const val PREFS = "nexus3d_cloud_auth"
        private const val ACCESS = "access_token"
        private const val REFRESH = "refresh_token"
        private const val EXPIRES = "expires_at"
        private const val REMEMBER_ME = "remember_me"
        private const val RECOVERY_PENDING = "password_recovery_pending"
    }

    private val preferences by lazy {
        val masterKey = MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context,
            PREFS,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        )
    }

    fun hasSession(): Boolean = !preferences.getString(ACCESS, null).isNullOrBlank() &&
        !preferences.getString(REFRESH, null).isNullOrBlank()

    fun shouldRememberSession(): Boolean = preferences.getBoolean(REMEMBER_ME, true)

    fun isPasswordRecoveryPending(): Boolean = preferences.getBoolean(RECOVERY_PENDING, false)

    fun setRememberMe(enabled: Boolean) {
        preferences.edit().putBoolean(REMEMBER_ME, enabled).apply()
    }

    suspend fun signUp(email: String, password: String): String = withContext(Dispatchers.IO) {
        val result = request(
            path = "/auth/v1/signup?redirect_to=" + URLEncoder.encode(AUTH_REDIRECT_URI, "UTF-8"),
            method = "POST",
            body = JSONObject().put("email", email.trim()).put("password", password)
        )
        saveSessionIfPresent(result)
        val identities = result.optJSONObject("user")?.optJSONArray("identities")
        val repeatedSignup = identities != null && identities.length() == 0
        if (repeatedSignup) {
            "An account may already exist for this email. Sign in, or use Resend Confirmation if the email is not verified. No new account was created."
        } else if (result.optString("access_token").isBlank()) {
            "Registration request accepted. Check your email to confirm it, then sign in here."
        } else {
            "Account created and signed in."
        }
    }

    suspend fun resendSignupConfirmation(email: String): String = withContext(Dispatchers.IO) {
        val normalizedEmail = email.trim()
        require(normalizedEmail.contains("@")) { "Enter a valid email address first." }
        request(
            path = "/auth/v1/resend?redirect_to=" + URLEncoder.encode(AUTH_REDIRECT_URI, "UTF-8"),
            method = "POST",
            body = JSONObject().put("type", "signup").put("email", normalizedEmail)
        )
        "If this account is eligible for confirmation, a new confirmation email has been requested. Check your inbox and spam folder."
    }

    suspend fun signIn(email: String, password: String, rememberMe: Boolean = true) = withContext(Dispatchers.IO) {
        val result = request(
            path = "/auth/v1/token?grant_type=password",
            method = "POST",
            body = JSONObject().put("email", email.trim()).put("password", password)
        )
        saveSessionIfPresent(result)
        setRememberMe(rememberMe)
        if (!hasSession()) error("Sign-in did not return a valid session. Confirm your email, then try again.")
    }

    suspend fun requestPasswordReset(email: String): String = withContext(Dispatchers.IO) {
        val normalizedEmail = email.trim()
        require(normalizedEmail.contains("@")) { "Enter the registered email address first." }
        request(
            path = "/auth/v1/recover?redirect_to=" + URLEncoder.encode(AUTH_REDIRECT_URI, "UTF-8"),
            method = "POST",
            body = JSONObject().put("email", normalizedEmail)
        )
        "If this email belongs to an account, a password reset link has been sent. Check your inbox and spam folder."
    }

    suspend fun updatePassword(newPassword: String) = withContext(Dispatchers.IO) {
        require(newPassword.length >= 6) { "New password must contain at least 6 characters." }
        request(
            path = "/auth/v1/user",
            method = "PUT",
            body = JSONObject().put("password", newPassword),
            bearer = freshAccessToken()
        )
        preferences.edit().putBoolean(RECOVERY_PENDING, false).apply()
    }

    suspend fun createEnrollmentCode(): EnrollmentCode = withContext(Dispatchers.IO) {
        var accessToken = preferences.getString(ACCESS, null)
            ?: error("Please sign in first.")
        val expiresAtMillis = preferences.getLong(EXPIRES, 0L)
        if (System.currentTimeMillis() >= expiresAtMillis - 60_000L) {
            val refreshToken = preferences.getString(REFRESH, null)
                ?: error("Your session expired. Please sign in again.")
            val refreshed = request(
                path = "/auth/v1/token?grant_type=refresh_token",
                method = "POST",
                body = JSONObject().put("refresh_token", refreshToken)
            )
            saveSessionIfPresent(refreshed)
            accessToken = preferences.getString(ACCESS, null)
                ?: error("Session refresh failed. Please sign in again.")
        }

        val result = request(
            path = "/functions/v1/create-enrollment-code",
            method = "POST",
            body = JSONObject(),
            bearer = accessToken
        )
        val code = result.optString("code")
        val expiresAt = result.optString("expiresAt")
        if (code.length != 48 || expiresAt.isBlank()) {
            error("The server returned an invalid enrollment code response.")
        }
        EnrollmentCode(code, expiresAt, result.optInt("expiresInSeconds", 600))
    }


    suspend fun issueAutoEnrollmentChallenge(installationId: String): AutoEnrollmentChallenge = withContext(Dispatchers.IO) {
        require(installationId.matches(Regex("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"))) {
            "Enter a valid new Editor Installation ID."
        }
        val result = request(
            path = "/functions/v1/issue-auto-enrollment-challenge",
            method = "POST",
            body = JSONObject().put("installationId", installationId.lowercase()),
            bearer = freshAccessToken()
        )
        val returnedId = result.optString("installationId")
        val challenge = result.optString("challenge")
        val expiresAt = result.optString("expiresAt")
        if (!returnedId.equals(installationId, ignoreCase = true)
            || !challenge.matches(Regex("(?i)^[0-9a-f]{48}$"))
            || expiresAt.isBlank()
            || !result.optBoolean("singleUse", false)
        ) {
            error("The server returned an invalid automatic enrollment challenge.")
        }
        AutoEnrollmentChallenge(
            installationId = returnedId,
            challenge = challenge,
            expiresAt = expiresAt,
            expiresInSeconds = result.optInt("expiresInSeconds", 600)
        )
    }

    suspend fun issueDeviceRecoveryGrant(installationId: String): DeviceRecoveryGrant = withContext(Dispatchers.IO) {
        require(installationId.matches(Regex("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"))) {
            "Select a valid registered Device ID."
        }
        val result = request(
            path = "/functions/v1/issue-device-recovery",
            method = "POST",
            body = JSONObject().put("installationId", installationId),
            bearer = freshAccessToken()
        )
        val returnedId = result.optString("installationId")
        val grant = result.optString("recoveryGrant")
        val expiresAt = result.optString("expiresAt")
        if (!returnedId.equals(installationId, ignoreCase = true)
            || !grant.matches(Regex("(?i)^[0-9a-f]{64}$"))
            || expiresAt.isBlank()
        ) {
            error("The server returned an invalid device recovery grant.")
        }
        DeviceRecoveryGrant(
            installationId = returnedId,
            grant = grant,
            expiresAt = expiresAt,
            expiresInSeconds = result.optInt("expiresInSeconds", 300)
        )
    }

    suspend fun setDeviceArchived(installationId: String, archived: Boolean) = withContext(Dispatchers.IO) {
        require(installationId.matches(Regex("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"))) {
            "Select a valid registered Device ID."
        }
        val targetStatus = if (archived) "archived" else "active"
        val result = request(
            path = "/functions/v1/manage-device-archive",
            method = "POST",
            body = JSONObject()
                .put("installationId", installationId)
                .put("action", if (archived) "archive" else "restore"),
            bearer = freshAccessToken()
        )
        if (!result.optBoolean("ok", false)
            || !result.optString("installationId").equals(installationId, ignoreCase = true)
            || !result.optString("status").equals(targetStatus, ignoreCase = true)
        ) {
            error("The server did not confirm the requested device archive action.")
        }
    }

    suspend fun fetchOwnerAdminStatus(): OwnerAdminStatus = withContext(Dispatchers.IO) {
        val result = request(
            path = "/functions/v1/owner-admin",
            method = "POST",
            body = JSONObject().put("action", "status"),
            bearer = freshAccessToken()
        )
        ownerAdminStatusFrom(result)
    }

    suspend fun submitOwnerAdminConsent(): OwnerAdminStatus = withContext(Dispatchers.IO) {
        val result = request(
            path = "/functions/v1/owner-admin",
            method = "POST",
            body = JSONObject().put("action", "consent").put("accepted", true),
            bearer = freshAccessToken()
        )
        ownerAdminStatusFrom(result)
    }

    suspend fun registerOwnerAdmin(setupCode: String): OwnerAdminStatus = withContext(Dispatchers.IO) {
        val normalizedCode = setupCode.trim()
        require(normalizedCode.length in 20..256) { "Enter the valid one-time Admin Setup Code." }
        val result = request(
            path = "/functions/v1/owner-admin",
            method = "POST",
            body = JSONObject().put("action", "bootstrap").put("setupCode", normalizedCode),
            bearer = freshAccessToken()
        )
        ownerAdminStatusFrom(result)
    }

    private fun ownerAdminStatusFrom(json: JSONObject): OwnerAdminStatus = OwnerAdminStatus(
        registered = json.optBoolean("registered", false),
        adminId = json.optString("adminId").takeUnless { it.isBlank() || it == "null" },
        role = json.optString("role").takeUnless { it.isBlank() || it == "null" },
        status = json.optString("status").takeUnless { it.isBlank() || it == "null" },
        eligible = json.optBoolean("eligible", false),
        emailVerified = json.optBoolean("emailVerified", false),
        consentAccepted = json.optBoolean("consentAccepted", false)
    )

    private fun freshAccessToken(): String {
        var accessToken = preferences.getString(ACCESS, null)
            ?: error("Please sign in first.")
        val expiresAtMillis = preferences.getLong(EXPIRES, 0L)
        if (System.currentTimeMillis() >= expiresAtMillis - 60_000L) {
            val refreshToken = preferences.getString(REFRESH, null)
                ?: error("Your session expired. Please sign in again.")
            val refreshed = request(
                path = "/auth/v1/token?grant_type=refresh_token",
                method = "POST",
                body = JSONObject().put("refresh_token", refreshToken)
            )
            saveSessionIfPresent(refreshed)
            accessToken = preferences.getString(ACCESS, null)
                ?: error("Session refresh failed. Please sign in again.")
        }
        return accessToken
    }


    suspend fun fetchRegisteredDevices(): List<RegisteredDevice> = withContext(Dispatchers.IO) {
        var accessToken = preferences.getString(ACCESS, null)
            ?: error("Please sign in to view registered devices.")
        val expiresAtMillis = preferences.getLong(EXPIRES, 0L)
        if (System.currentTimeMillis() >= expiresAtMillis - 60_000L) {
            val refreshToken = preferences.getString(REFRESH, null)
                ?: error("Your session expired. Please sign in again.")
            val refreshed = request(
                path = "/auth/v1/token?grant_type=refresh_token",
                method = "POST",
                body = JSONObject().put("refresh_token", refreshToken)
            )
            saveSessionIfPresent(refreshed)
            accessToken = preferences.getString(ACCESS, null)
                ?: error("Session refresh failed. Please sign in again.")
        }

        val connection = (URL(SUPABASE_URL + "/rest/v1/devices?select=id,installation_id,device_name,manufacturer,model,android_version,cpu_info,gpu_info,ram_bytes,rom_bytes,app_version,app_build_number,app_version_code,status,registration_method,created_at,last_seen_at,presence_state,last_active_at&status=in.(active,archived,revoked)&order=last_active_at.desc.nullslast,last_seen_at.desc")
            .openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15_000
            readTimeout = 20_000
            setRequestProperty("apikey", SUPABASE_KEY)
            setRequestProperty("Authorization", "Bearer $accessToken")
            setRequestProperty("Accept", "application/json")
        }
        val baseDevices = try {
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val responseText = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (status !in 200..299) error("Unable to load device inventory (HTTP $status).")
            val rows = JSONArray(responseText)
            (0 until rows.length()).map { index ->
                val row = rows.getJSONObject(index)
                RegisteredDevice(
                    recordId = row.optString("id"),
                    id = row.optString("installation_id"),
                    name = row.optString("device_name", "Nexus3D device"),
                    manufacturer = row.optString("manufacturer").takeUnless { it == "null" }.orEmpty(),
                    model = row.optString("model").takeUnless { it == "null" }.orEmpty(),
                    androidVersion = row.optString("android_version").takeUnless { it == "null" }.orEmpty(),
                    cpuInfo = row.optString("cpu_info").takeUnless { it == "null" }.orEmpty(),
                    gpuInfo = row.optString("gpu_info").takeUnless { it == "null" }.orEmpty(),
                    ramBytes = if (row.isNull("ram_bytes")) null else row.optLong("ram_bytes"),
                    romBytes = if (row.isNull("rom_bytes")) null else row.optLong("rom_bytes"),
                    appVersion = row.optString("app_version", "unknown"),
                    buildNumber = if (row.isNull("app_build_number")) null else row.optLong("app_build_number"),
                    versionCode = if (row.isNull("app_version_code")) null else row.optLong("app_version_code"),
                    status = row.optString("status", "unknown"),
                    registrationMethod = row.optString("registration_method", "enrollment"),
                    installationDate = row.optString("created_at").takeUnless { it.isBlank() || it == "null" },
                    lastSeenAt = row.optString("last_seen_at"),
                    presenceState = row.optString("presence_state", "offline"),
                    lastActiveAt = row.optString("last_active_at").takeUnless { it.isBlank() || it == "null" }
                )
            }
        } finally {
            connection.disconnect()
        }

        // Version history is sourced only from actual installed/verified reports.
        // If history is unavailable, keep the device inventory visible without inventing dates.
        val versionHistoryByDevice = runCatching {
            val recordIds = baseDevices.map { it.recordId }.filter { it.isNotBlank() && it != "null" }
            if (recordIds.isEmpty()) {
                emptyMap()
            } else {
                val historyUrl = SUPABASE_URL +
                    "/rest/v1/installation_events?select=device_id,app_version,version_code,build_number,event_type,occurred_at" +
                    "&device_id=in.(" + recordIds.joinToString(",") + ")" +
                    "&event_type=in.(installed,verified)&order=occurred_at.desc&limit=250"
                val historyConnection = (URL(historyUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 15_000
                    readTimeout = 20_000
                    setRequestProperty("apikey", SUPABASE_KEY)
                    setRequestProperty("Authorization", "Bearer $accessToken")
                    setRequestProperty("Accept", "application/json")
                }
                try {
                    val historyStatus = historyConnection.responseCode
                    val historyStream = if (historyStatus in 200..299) historyConnection.inputStream else historyConnection.errorStream
                    val historyText = historyStream?.bufferedReader()?.use { it.readText() }.orEmpty()
                    if (historyStatus !in 200..299) error("Installation history unavailable (HTTP $historyStatus).")
                    val historyRows = JSONArray(historyText)
                    val result = mutableMapOf<String, MutableList<InstallationVersion>>()
                    for (index in 0 until historyRows.length()) {
                        val row = historyRows.getJSONObject(index)
                        val deviceRecordId = row.optString("device_id")
                        val version = row.optString("app_version").takeUnless { it.isBlank() || it == "null" } ?: continue
                        val entries = result.getOrPut(deviceRecordId) { mutableListOf() }
                        val build = if (row.isNull("build_number")) null else row.optLong("build_number")
                        if (entries.none { it.appVersion == version && it.buildNumber == build }) {
                            entries += InstallationVersion(
                                appVersion = version,
                                versionCode = if (row.isNull("version_code")) null else row.optLong("version_code"),
                                buildNumber = build,
                                eventType = row.optString("event_type"),
                                occurredAt = row.optString("occurred_at").takeUnless { it.isBlank() || it == "null" }
                            )
                        }
                    }
                    result.mapValues { it.value.toList() }
                } finally {
                    historyConnection.disconnect()
                }
            }
        }.getOrDefault(emptyMap())

        baseDevices.map { device ->
            device.copy(versionHistory = versionHistoryByDevice[device.recordId].orEmpty())
        }
    }


    /**
     * Fetches system-wide diagnostic reports. The backend RLS policy must restrict
     * this query to the registered Owner Admin; the client never uses a service key.
     * A null cursor requests the historical snapshot; a timestamp requests new rows.
     */
    suspend fun fetchGlobalDiagnosticReports(
        afterReceivedAt: String? = null,
        pageSize: Int = 1000,
        offset: Int = 0
    ): List<CloudDiagnosticReport> = withContext(Dispatchers.IO) {
        require(pageSize in 1..1000) { "Invalid report page size." }
        require(offset >= 0) { "Invalid report offset." }
        val accessToken = freshAccessToken()
        val cursorFilter = afterReceivedAt?.let {
            "&received_at=gt." + URLEncoder.encode(it, "UTF-8")
        }.orEmpty()
        val path = "/rest/v1/diagnostic_reports" +
            "?select=id,device_id,event_id,session_id,sequence,schema_version,source,severity,title,details,occurred_at,received_at," +
            "devices!inner(installation_id,device_name,workspace_id,workspaces!inner(owner_id,name))" +
            "&order=received_at.asc,event_id.asc&limit=$pageSize&offset=$offset$cursorFilter"
        val connection = (URL(SUPABASE_URL + path).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15_000
            readTimeout = 30_000
            setRequestProperty("apikey", SUPABASE_KEY)
            setRequestProperty("Authorization", "Bearer $accessToken")
            setRequestProperty("Accept", "application/json")
        }
        try {
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val responseText = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (status !in 200..299) {
                error("Unable to load GLOBAL REPORT (HTTP $status): " + responseText.take(220))
            }
            val rows = JSONArray(responseText)
            (0 until rows.length()).map { index ->
                val row = rows.getJSONObject(index)
                val device = row.optJSONObject("devices") ?: JSONObject()
                val workspace = device.optJSONObject("workspaces") ?: JSONObject()
                CloudDiagnosticReport(
                    id = row.optString("id"),
                    deviceRecordId = row.optString("device_id"),
                    deviceId = device.optString("installation_id"),
                    deviceName = device.optString("device_name", "Nexus3D device"),
                    workspaceId = device.optString("workspace_id"),
                    workspaceName = workspace.optString("name", "Nexus3D Workspace"),
                    ownerId = workspace.optString("owner_id"),
                    eventId = row.optString("event_id"),
                    sessionId = row.optString("session_id"),
                    sequence = row.optLong("sequence"),
                    schemaVersion = row.optInt("schema_version", 1),
                    source = row.optString("source"),
                    severity = row.optString("severity"),
                    title = row.optString("title"),
                    details = row.optString("details"),
                    occurredAt = row.optString("occurred_at"),
                    receivedAt = row.optString("received_at")
                )
            }
        } finally {
            connection.disconnect()
        }
    }


    fun signOut() {
        preferences.edit().clear().apply()
    }


    /**
     * Handles the Supabase implicit-flow callback delivered by the Android deep link.
     * The access and refresh tokens are stored in the existing encrypted session store.
     */
    fun handleAuthCallback(uri: Uri): String? {
        if (uri.scheme != "com.nexus3d.diagnostics" || uri.host != "auth-callback") return null

        val fragmentParams = Uri.parse("https://callback.invalid/?${uri.fragment.orEmpty()}")
        fun parameter(name: String): String? =
            uri.getQueryParameter(name) ?: fragmentParams.getQueryParameter(name)

        val errorCode = parameter("error_code")
        if (!errorCode.isNullOrBlank()) {
            val description = parameter("error_description").orEmpty()
                .replace("+", " ")
                .take(240)
            return "$errorCode: " + description.ifBlank { "Email confirmation failed. Request a new confirmation email." }
        }

        val callbackType = parameter("type")
        val accessToken = parameter("access_token")
        val refreshToken = parameter("refresh_token")
        if (accessToken.isNullOrBlank() || refreshToken.isNullOrBlank()) {
            return "The confirmation callback did not contain a valid session. Sign in again or request a new confirmation email."
        }

        val expiresIn = parameter("expires_in")?.toLongOrNull()?.coerceAtLeast(60L) ?: 3600L
        saveSessionIfPresent(
            JSONObject()
                .put("access_token", accessToken)
                .put("refresh_token", refreshToken)
                .put("expires_in", expiresIn)
        )
        if (callbackType.equals("recovery", ignoreCase = true)) {
            preferences.edit().putBoolean(RECOVERY_PENDING, true).putBoolean(REMEMBER_ME, true).apply()
            return "Password reset link verified. Enter and save your new password in Nexus3D Diagnostics."
        }
        return "Email confirmed. Your Diagnostics session is ready."
    }

    private fun saveSessionIfPresent(json: JSONObject) {
        val access = json.optString("access_token")
        val refresh = json.optString("refresh_token")
        if (access.isBlank() || refresh.isBlank()) return
        val expiresIn = json.optLong("expires_in", 3600L).coerceAtLeast(60L)
        preferences.edit()
            .putString(ACCESS, access)
            .putString(REFRESH, refresh)
            .putLong(EXPIRES, System.currentTimeMillis() + expiresIn * 1000L)
            .apply()
    }

    private fun request(
        path: String,
        method: String,
        body: JSONObject,
        bearer: String? = null
    ): JSONObject {
        val connection = (URL(SUPABASE_URL + path).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 15_000
            readTimeout = 20_000
            setRequestProperty("apikey", SUPABASE_KEY)
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("Accept", "application/json")
            if (bearer != null) setRequestProperty("Authorization", "Bearer $bearer")
            doOutput = true
        }

        try {
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val responseText = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            val json = runCatching {
                if (responseText.isBlank()) JSONObject() else JSONObject(responseText)
            }.getOrElse { JSONObject() }
            if (status !in 200..299) {
                val serverMessage = json.optString("msg").ifBlank {
                    json.optString("message").ifBlank {
                        json.optString("error_description").ifBlank {
                            json.optString("error").ifBlank { responseText.trim().take(220) }
                        }
                    }
                }
                val safeMessage = serverMessage.ifBlank { "No error details were returned by the server." }
                error("Supabase request failed (HTTP $status) at $path: $safeMessage")
            }
            if (responseText.isNotBlank() && json.length() == 0) {
                error("Supabase returned an unreadable response (HTTP $status) at $path.")
            }
            return json
        } finally {
            connection.disconnect()
        }
    }
}

 
data class OwnerAdminStatus(
    val registered: Boolean,
    val adminId: String?,
    val role: String?,
    val status: String?,
    val eligible: Boolean,
    val emailVerified: Boolean,
    val consentAccepted: Boolean
)

data class RegisteredDevice(
    val recordId: String,
    val id: String,
    val name: String,
    val manufacturer: String,
    val model: String,
    val androidVersion: String,
    val cpuInfo: String,
    val gpuInfo: String,
    val ramBytes: Long?,
    val romBytes: Long?,
    val appVersion: String,
    val buildNumber: Long?,
    val versionCode: Long?,
    val status: String,
    val registrationMethod: String,
    val installationDate: String?,
    val lastSeenAt: String,
    val presenceState: String,
    val lastActiveAt: String?,
    val versionHistory: List<InstallationVersion> = emptyList()
)

data class InstallationVersion(
    val appVersion: String,
    val versionCode: Long?,
    val buildNumber: Long?,
    val eventType: String,
    val occurredAt: String?
)


data class CloudDiagnosticReport(
    val id: String,
    val deviceRecordId: String,
    val deviceId: String,
    val deviceName: String,
    val workspaceId: String,
    val workspaceName: String,
    val ownerId: String,
    val eventId: String,
    val sessionId: String,
    val sequence: Long,
    val schemaVersion: Int,
    val source: String,
    val severity: String,
    val title: String,
    val details: String,
    val occurredAt: String,
    val receivedAt: String
) {
    fun asDiagnosticEvent(): DiagnosticEvent {
        val timestamp = runCatching {
            java.time.Instant.parse(occurredAt).toEpochMilli()
        }.getOrDefault(0L)
        return DiagnosticEvent(
            id = runCatching { java.util.UUID.fromString(eventId).mostSignificantBits }.getOrDefault(eventId.hashCode().toLong()),
            source = source,
            severity = severity,
            title = title,
            details = details,
            sessionId = sessionId,
            createdAtEpochMs = timestamp,
            eventId = eventId,
            deviceId = deviceId,
            sequence = sequence,
            schemaVersion = schemaVersion
        )
    }
}

