package com.nexus3d.diagnostics

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.flowOf
import androidx.compose.runtime.collectAsState
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@Composable
fun DeviceInventoryScreen(
    repository: SupabaseAccountRepository,
    database: DiagnosticsDatabase? = null,
    onBack: () -> Unit,
    onOpenCloudAccount: () -> Unit,
    inline: Boolean = false,
    events: List<DiagnosticEvent> = emptyList(),
    onEventSelected: (DiagnosticEvent) -> Unit = {}
) {
    var devices by remember { mutableStateOf<List<RegisteredDevice>>(emptyList()) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var loaded by remember { mutableStateOf(false) }
    var cloudInventoryConnected by remember { mutableStateOf(false) }
    val localRegistrations by remember(database) {
        database?.deviceRegistrationDao()?.observeAll() ?: flowOf<List<DeviceRegistration>>(emptyList())
    }.collectAsState(initial = emptyList())
    var listExpanded by remember { mutableStateOf(true) }
    var archivedExpanded by remember { mutableStateOf(false) }
    var revokedExpanded by remember { mutableStateOf(false) }
    var pendingDeviceAction by remember { mutableStateOf<Pair<RegisteredDevice, String>?>(null) }
    var deviceActionBusy by remember { mutableStateOf(false) }
    var deviceActionMessage by remember { mutableStateOf<String?>(null) }
    var challengeInstallationId by remember { mutableStateOf("") }
    var issuedChallenge by remember { mutableStateOf<String?>(null) }
    var challengeBusy by remember { mutableStateOf(false) }
    var challengeMessage by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    fun refresh() {
        if (loading) return
        scope.launch {
            loading = true
            error = null
            try {
                devices = repository.fetchRegisteredDevices()
                loaded = true
                cloudInventoryConnected = true
            } catch (exception: Exception) {
                cloudInventoryConnected = false
                error = exception.message ?: "Unable to load device inventory."
            } finally {
                loading = false
            }
        }
    }

    LaunchedEffect(Unit) {
        while (true) {
            refresh()
            delay(5_000L)
        }
    }

    Column(
        modifier = Modifier.fillMaxWidth().then(if (inline) Modifier else Modifier.fillMaxSize()),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!inline) OutlinedButton(onClick = onBack) { Text("← Back") }
            Button(onClick = { refresh() }, enabled = !loading) { Text("Refresh") }
        }
        Text("Device Inventory", style = MaterialTheme.typography.titleMedium)
        Text("Registered Nexus3D Editor installations. Each device contains its own information and report records.", style = MaterialTheme.typography.bodySmall)
        Card(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Authorize a New Editor Installation", style = MaterialTheme.typography.titleSmall)
                Text(
                    "Enter the Installation ID shown by the new Nexus3D Editor installation. The Owner Admin challenge will be bound to that exact ID and expires after 10 minutes.",
                    style = MaterialTheme.typography.bodySmall
                )
                OutlinedTextField(
                    value = challengeInstallationId,
                    onValueChange = {
                        challengeInstallationId = it.trim()
                        issuedChallenge = null
                        challengeMessage = null
                    },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                    label = { Text("New Editor Installation ID") },
                    placeholder = { Text("xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx") }
                )
                Button(
                    onClick = {
                        scope.launch {
                            challengeBusy = true
                            issuedChallenge = null
                            challengeMessage = null
                            try {
                                val challenge = repository.issueAutoEnrollmentChallenge(challengeInstallationId)
                                issuedChallenge = challenge.challenge
                                challengeMessage = "Challenge issued. It expires in ${challenge.expiresInSeconds / 60} minutes and can be used once by this Installation ID."
                            } catch (exception: Exception) {
                                challengeMessage = exception.message ?: "Unable to issue enrollment challenge."
                            } finally {
                                challengeBusy = false
                            }
                        }
                    },
                    enabled = !challengeBusy && challengeInstallationId.isNotBlank()
                ) {
                    Text(if (challengeBusy) "Issuing…" else "Issue Enrollment Challenge")
                }
                issuedChallenge?.let { challenge ->
                    Text("One-time Enrollment Challenge", style = MaterialTheme.typography.labelMedium)
                    Text(challenge, style = MaterialTheme.typography.titleMedium)
                    OutlinedButton(onClick = {
                        val clipboard = context.getSystemService(android.content.Context.CLIPBOARD_SERVICE)
                            as android.content.ClipboardManager
                        clipboard.setPrimaryClip(android.content.ClipData.newPlainText("Nexus3D Enrollment Challenge", challenge))
                        challengeMessage = "Challenge copied. Paste it into the new Nexus3D Editor installation."
                    }) {
                        Text("Copy Challenge")
                    }
                }
                challengeMessage?.let {
                    Text(
                        it,
                        style = MaterialTheme.typography.bodySmall,
                        color = if (issuedChallenge != null) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error
                    )
                }
            }
        }
        InventoryCollapsePanel(
            title = "Device Inventory List",
            subtitle = "${devices.count { it.status.equals("active", true) }} active device(s)",
            expanded = listExpanded,
            onToggle = { listExpanded = !listExpanded }
        ) {
            if (loading) CircularProgressIndicator()
            error?.let {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(it, color = MaterialTheme.colorScheme.error)
                        Button(onClick = onOpenCloudAccount) { Text("Open Admin Profile") }
                    }
                }
            }
            if (loaded && devices.none { it.status.equals("active", ignoreCase = true) } && error == null && !loading) {
                Text("No active Editor installations found.")
                Text("New registrations will appear here. Archived installations remain available in the Archived Devices section.", style = MaterialTheme.typography.bodySmall)
            }
            devices.filter { it.status.equals("active", ignoreCase = true) }.forEachIndexed { index, device ->
                val deviceExpandedKey = "device_${device.id}"
                val deviceEvents = events.filter { it.deviceId == device.id }
                var registeredExpanded by remember(deviceExpandedKey) { mutableStateOf(false) }
                var nameExpanded by remember(deviceExpandedKey) { mutableStateOf(false) }
                var infoExpanded by remember(deviceExpandedKey) { mutableStateOf(false) }
                var apkExpanded by remember(deviceExpandedKey) { mutableStateOf(false) }
                var reportsExpanded by remember(deviceExpandedKey) { mutableStateOf(false) }
                var recoveryMessage by remember(deviceExpandedKey) { mutableStateOf<String?>(null) }
                var preparingRecovery by remember(deviceExpandedKey) { mutableStateOf(false) }
                val online = isDevicePresenceOnline(device.presenceState, device.lastActiveAt)
                val localRegistration = localRegistrations.firstOrNull { it.deviceId.equals(device.id, ignoreCase = true) }
                // Use each installation's own persisted heartbeat, never one global last-device slot.
                val localHeartbeatAge = localRegistration?.let {
                    System.currentTimeMillis() - it.lastSeenAtEpochMs
                }
                val diagnosticsBridgeConnected = localHeartbeatAge != null &&
                    localHeartbeatAge in -60_000L..75_000L
                val installationUniqueCode = "PROTECTED ••••••••••••"
                val registered = device.status.equals("active", ignoreCase = true)
                val latestUpdate = device.versionHistory.firstOrNull()
                val previousUpdate = device.versionHistory.drop(1).firstOrNull()
                InventoryCollapsePanel(
                    title = "Registered Device [${index + 1}]",
                    subtitle = if (device.name.isBlank()) device.id else device.name,
                    expanded = registeredExpanded,
                    onToggle = { registeredExpanded = !registeredExpanded }
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text("ACTIVE • REGISTERED", style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.primary)
                        IconButton(
                            onClick = { deviceActionMessage = null; pendingDeviceAction = device to "archive" },
                            enabled = !deviceActionBusy
                        ) {
                            Text("🗑", color = MaterialTheme.colorScheme.error)
                        }
                    }
                    InventoryCollapsePanel(
                        title = device.name.ifBlank { "Unnamed Device" },
                        subtitle = "Device ID: ${device.id}",
                        expanded = nameExpanded,
                        onToggle = { nameExpanded = !nameExpanded }
                    ) {
                        InventoryCollapsePanel("Device Info", "Hardware and installation identity", infoExpanded, { infoExpanded = !infoExpanded }) {
                            Text("Nexus3D Unique ID No.: ${device.id}")
                            OutlinedButton(onClick = {
                                val clipboard = context.getSystemService(android.content.Context.CLIPBOARD_SERVICE)
                                    as android.content.ClipboardManager
                                clipboard.setPrimaryClip(android.content.ClipData.newPlainText("Nexus3D Device ID", device.id))
                                recoveryMessage = "Device ID copied. Paste it into the Editor Restore Existing Device screen."
                            }) {
                                Text("Copy Device ID")
                            }
                            Text("Nexus3D Unique Code: ${installationUniqueCode}")
                            Text("Nexus3D APK Diagnostics Record ID: ${localRegistration?.id?.toString() ?: "NOT RECEIVED YET"}")
                            Text("Manufacturer / Model: ${listOf(device.manufacturer, device.model).filter { it.isNotBlank() }.joinToString(" ").ifBlank { "Not reported" }}")
                            Text("Android Version: ${device.androidVersion.ifBlank { "Not reported" }}")
                            Text("CPU: ${device.cpuInfo.ifBlank { "Not reported" }}")
                            Text("GPU: ${device.gpuInfo.ifBlank { "Not reported" }}")
                            Text("RAM: ${formatHardwareBytes(device.ramBytes)}")
                            Text("ROM: ${formatHardwareBytes(device.romBytes)}")
                            OutlinedButton(
                                onClick = {
                                    scope.launch {
                                        preparingRecovery = true
                                        recoveryMessage = null
                                        try {
                                            val local = localRegistration
                                                ?: error("This phone has no local Diagnostics identity record for this installation.")
                                            val localCode = BridgeIdentityCrypto.decrypt(
                                                local.uniqueCodeIv,
                                                local.uniqueCodeCiphertext
                                            ) ?: error("The encrypted Unique Code is unavailable on this phone.")
                                            require(localCode.matches(Regex("(?i)^N3D-[0-9A-F]{32}$"))) {
                                                "The local Unique Code failed integrity validation."
                                            }
                                            val grant = repository.issueDeviceRecoveryGrant(device.id)
                                            require(DeviceRecoveryGrantStore.save(
                                                context,
                                                grant.installationId,
                                                grant.grant,
                                                grant.expiresAt
                                            )) { "Unable to securely save the one-time recovery grant." }
                                            recoveryMessage = "Restore prepared for this device. Open Nexus3D Editor on this same phone and choose Restore Existing Device within 5 minutes."
                                        } catch (exception: Exception) {
                                            recoveryMessage = exception.message ?: "Unable to prepare device recovery."
                                        } finally {
                                            preparingRecovery = false
                                        }
                                    }
                                },
                                enabled = localRegistration != null && !preparingRecovery
                                    && localRegistration.uniqueCodeIv.isNotBlank()
                                    && localRegistration.uniqueCodeCiphertext.isNotBlank()
                            ) {
                                Text(if (preparingRecovery) "Preparing…" else "Prepare Restore")
                            }
                            recoveryMessage?.let {
                                Text(it, style = MaterialTheme.typography.bodySmall,
                                    color = if (it.startsWith("Restore prepared")) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error)
                            }
                        }
                        InventoryCollapsePanel("Nexus3D APK INFO", "Version, status and activity", apkExpanded, { apkExpanded = !apkExpanded }) {
                            Text("User Status: ${if (online) "ONLINE" else "OFFLINE"}", color = if (online) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("Last Seen: ${formatLastActive(device.lastSeenAt)}")
                            Text("Apk Name: Nexus3D")
                            Text("Nexus3D Apk Active Time: ${formatActiveTime(device.lastActiveAt)}")
                            Text("Installation Device Time: ${formatInstallationDate(device.installationDate)}")
                            Text("Apk Version: ${device.appVersion}")
                            Text("Apk Build No.: ${device.buildNumber?.toString() ?: "—"}")
                            Text("Nexus3D Unique ID No.: ${device.id}")
                            Text("Nexus3D Unique Code: ${installationUniqueCode}")
                            Text("Nexus3D APK Diagnostics Record ID: ${localRegistration?.id?.toString() ?: "NOT RECEIVED YET"}")
                            // Test APK workflow maps GitHub run numbers to product build numbers with a +477 offset.
                            Text("GitHub Action Run No.: ${device.buildNumber?.minus(477L)?.takeIf { it > 0L }?.toString() ?: "—"}")
                            Text("New Update Version: ${latestUpdate?.let { formatVersionEvent(it) } ?: "Not recorded"}")
                            Text("Old Version: ${formatVersionEvent(previousUpdate)}")
                            Text("Registration: ${if (registered) "ACTIVE" else device.status.uppercase()}")
                            Text("Registration Method: ${device.registrationMethod}")
                            Text("Connection: Nexus3D Editor APK is ${if (diagnosticsBridgeConnected) "CONNECTED" else "DISCONNECTED"} to Nexus3D Diagnostics APK")
                            Text("Realtime Report Receiver: ${if (diagnosticsBridgeConnected) "ACTIVE • READY TO RECEIVE REALTIME REPORTS" else "WAITING FOR VERIFIED EDITOR CONNECTION"}")
                            Text("Cloud Inventory: ${if (cloudInventoryConnected) "CONNECTED" else "DISCONNECTED"} • Editor Cloud Presence: ${if (online) "ONLINE" else "OFFLINE"}")
                        }
                        InventoryCollapsePanel("Nexus3D User Reports", "${deviceEvents.size} report(s) from this device", reportsExpanded, { reportsExpanded = !reportsExpanded }) {
                            val reportGroups = listOf(
                                "Full Reports" to deviceEvents,
                                "Error Reports" to deviceEvents.filter { it.severity.equals("ERROR", true) || it.severity.equals("FATAL", true) },
                                "Warning Reports" to deviceEvents.filter { it.severity.equals("WARN", true) || it.severity.equals("WARNING", true) },
                                "Performance Reports" to deviceEvents.filter { it.source.contains("PERFORMANCE", true) || it.source.contains("PERF", true) },
                                "RDS LogCat Reports" to deviceEvents.filter { it.source == "RDS_LOGCAT" },
                                "RIT Trace Reports" to deviceEvents.filter { it.source == "RIT_TRACE" },
                                "Session Reports" to deviceEvents.filter { it.sessionId != null }
                            )
                            reportGroups.forEach { (label, rows) ->
                                var groupExpanded by remember(deviceExpandedKey, label) { mutableStateOf(false) }
                                InventoryCollapsePanel(label, "${rows.size} record(s)", groupExpanded, { groupExpanded = !groupExpanded }) {
                                    if (rows.isEmpty()) {
                                        Text("No ${label.lowercase()} received for this device.", style = MaterialTheme.typography.bodySmall)
                                    } else {
                                        rows.sortedByDescending { it.createdAtEpochMs }.forEach { event ->
                                            Card(Modifier.fillMaxWidth().clickable { onEventSelected(event) }) {
                                                Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                                    Text(event.title, style = MaterialTheme.typography.titleSmall)
                                                    Text("${event.source} • ${event.severity}", style = MaterialTheme.typography.labelSmall)
                                                    Text("Device ID: ${event.deviceId}", style = MaterialTheme.typography.labelSmall)
                                                    Text("Unique Code: Protected (not included in reports)", style = MaterialTheme.typography.labelSmall)
                                                    Text(formatDeviceEventTimestamp(event.createdAtEpochMs), style = MaterialTheme.typography.labelSmall)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        val archivedDevices = devices.filter { it.status.equals("archived", ignoreCase = true) }
        if (archivedDevices.isNotEmpty()) {
            InventoryCollapsePanel(
                title = "Archived Devices",
                subtitle = "${archivedDevices.size} archived device(s) • reports and identity history retained",
                expanded = archivedExpanded,
                onToggle = { archivedExpanded = !archivedExpanded }
            ) {
                archivedDevices.forEach { device ->
                    Card(Modifier.fillMaxWidth()) {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text(device.name.ifBlank { "Unnamed Device" }, style = MaterialTheme.typography.titleSmall)
                                Text("Device ID: ${device.id}", style = MaterialTheme.typography.bodySmall)
                                Text("Last seen: ${formatLastActive(device.lastSeenAt)}", style = MaterialTheme.typography.bodySmall)
                                Text("Archived • incoming cloud reports paused", style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            IconButton(
                                onClick = { deviceActionMessage = null; pendingDeviceAction = device to "restore" },
                                enabled = !deviceActionBusy
                            ) {
                                Text("↩", color = MaterialTheme.colorScheme.primary)
                            }
                        }
                    }
                }
            }
        }

        val revokedDevices = devices.filter { it.status.equals("revoked", ignoreCase = true) }
        if (revokedDevices.isNotEmpty()) {
            InventoryCollapsePanel(
                title = "Revoked Devices",
                subtitle = "${revokedDevices.size} revoked device(s) • retained for audit and history",
                expanded = revokedExpanded,
                onToggle = { revokedExpanded = !revokedExpanded }
            ) {
                revokedDevices.forEach { device ->
                    Card(Modifier.fillMaxWidth()) {
                        Column(
                            modifier = Modifier.fillMaxWidth().padding(10.dp),
                            verticalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Text(device.name.ifBlank { "Unnamed Device" }, style = MaterialTheme.typography.titleSmall)
                            Text("Device ID: ${device.id}", style = MaterialTheme.typography.bodySmall)
                            Text("Last seen: ${formatLastActive(device.lastSeenAt)}", style = MaterialTheme.typography.bodySmall)
                            Text(
                                "REVOKED • restoration is disabled",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.error
                            )
                        }
                    }
                }
            }
        }

        pendingDeviceAction?.let { (device, action) ->
            val archiving = action == "archive"
            AlertDialog(
                onDismissRequest = { if (!deviceActionBusy) pendingDeviceAction = null },
                title = { Text(if (archiving) "Archive this device?" else "Restore this device?") },
                text = {
                    Text(
                        if (archiving) {
                            "Remove ${device.name.ifBlank { device.id }} from the Active Device List? Device ID, Unique Code, RDS reports and audit history will be retained. New cloud reports will be rejected until an Owner Admin restores it."
                        } else {
                            "Restore ${device.name.ifBlank { device.id }} to the Active Device List? Its existing Device ID, credentials and report history will be retained."
                        }
                    )
                },
                confirmButton = {
                    TextButton(
                        enabled = !deviceActionBusy,
                        onClick = {
                            scope.launch {
                                deviceActionBusy = true
                                deviceActionMessage = null
                                try {
                                    repository.setDeviceArchived(device.id, archiving)
                                    deviceActionMessage = if (archiving) {
                                        "Device archived. Its reports and identity history were retained."
                                    } else {
                                        "Device restored to the Active Device List."
                                    }
                                    pendingDeviceAction = null
                                    refresh()
                                } catch (exception: Exception) {
                                    deviceActionMessage = exception.message ?: "Unable to update device status."
                                    pendingDeviceAction = null
                                } finally {
                                    deviceActionBusy = false
                                }
                            }
                        }
                    ) {
                        Text(if (deviceActionBusy) "Please wait…" else if (archiving) "Archive" else "Restore")
                    }
                },
                dismissButton = {
                    TextButton(
                        enabled = !deviceActionBusy,
                        onClick = { pendingDeviceAction = null }
                    ) { Text("Cancel") }
                }
            )
        }
        deviceActionMessage?.let {
            Text(it, style = MaterialTheme.typography.bodySmall,
                color = if (it.startsWith("Device archived") || it.startsWith("Device restored"))
                    MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error)
        }

        val cloudDeviceIds = devices.map { it.id.lowercase(Locale.ROOT) }.toSet()
        val localOnlyRegistrations = localRegistrations.filter { it.deviceId.lowercase(Locale.ROOT) !in cloudDeviceIds }
        if (localOnlyRegistrations.isNotEmpty()) {
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Local IPC Registrations", style = MaterialTheme.typography.titleMedium)
                    Text("Offline-first registrations received directly from the Editor APK. These do not depend on cloud inventory.", style = MaterialTheme.typography.bodySmall)
                    localOnlyRegistrations.forEach { registration ->
                        val heartbeatAge = System.currentTimeMillis() - registration.lastSeenAtEpochMs
                        val active = heartbeatAge in -60_000L..75_000L
                        Card(Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text("Nexus3D Unique ID No.: ${registration.deviceId}")
                                Text("Nexus3D Unique Code: PROTECTED")
                                Text("Nexus3D APK Diagnostics Record ID: ${registration.id}")
                                Text("Receiver Status: ${if (active) "ACTIVE • READY TO RECEIVE REALTIME REPORTS" else "WAITING FOR EDITOR HEARTBEAT"}")
                                Text("Last Local Contact: ${formatDeviceEventTimestamp(registration.lastSeenAtEpochMs)}", style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun InventoryCollapsePanel(
    title: String,
    subtitle: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    content: @Composable () -> Unit
) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                Modifier.fillMaxWidth().clickable(onClick = onToggle),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(title, style = MaterialTheme.typography.titleSmall)
                    Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary)
                }
                Text(if (expanded) "−" else "+", style = MaterialTheme.typography.titleLarge, color = MaterialTheme.colorScheme.primary)
            }
            if (expanded) content()
        }
    }
}

private fun formatDeviceEventTimestamp(epochMs: Long): String =
    SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.getDefault()).format(Date(epochMs))
