package com.nexus3d.diagnostics

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.weight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Read-only, offline local monitor. It deliberately has no cloud/admin actions
 * and never decrypts or displays the installation authentication code.
 */
@Composable
fun LocalDeviceMonitorScreen(
    database: DiagnosticsDatabase,
    onBack: () -> Unit
) {
    val registrations by database.deviceRegistrationDao()
        .observeAll()
        .collectAsState(initial = emptyList())

    BackHandler(onBack = onBack)

    Column(
        modifier = Modifier.fillMaxSize().padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text("LOCAL DEVICE MONITOR", style = MaterialTheme.typography.titleLarge)
            OutlinedButton(onClick = onBack) { Text("Back") }
        }
        Text("Offline-first • Local IPC registrations only", style = MaterialTheme.typography.labelMedium)
        Text(
            "Registered locally: ${registrations.size}",
            style = MaterialTheme.typography.titleMedium
        )
        Text(
            "This read-only view does not require Owner Admin login, internet access, or cloud consent. It cannot manage accounts or delete registrations.",
            style = MaterialTheme.typography.bodySmall
        )
        if (registrations.isEmpty()) {
            Card(Modifier.fillMaxWidth()) {
                Text(
                    "No Nexus3D Editor installation has connected to this Diagnostics APK yet.",
                    Modifier.padding(14.dp)
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(registrations, key = { it.id }) { registration ->
                    val age = System.currentTimeMillis() - registration.lastSeenAtEpochMs
                    val online = age in -60_000L..75_000L
                    Card(Modifier.fillMaxWidth()) {
                        Column(
                            Modifier.padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(5.dp)
                        ) {
                            Text(
                                if (online) "CONNECTED • LOCAL IPC" else "OFFLINE • LAST SEEN",
                                color = if (online) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.labelLarge
                            )
                            Text("Device ID: ${registration.deviceId}", style = MaterialTheme.typography.titleSmall)
                            Text("Diagnostics Record ID: ${registration.id}")
                            Text("Unique Code: Protected")
                            Text("First Seen: ${formatLocalMonitorTime(registration.firstSeenAtEpochMs)}")
                            Text("Last Seen: ${formatLocalMonitorTime(registration.lastSeenAtEpochMs)}")
                        }
                    }
                }
            }
        }
    }
}

private fun formatLocalMonitorTime(epochMs: Long): String =
    SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.getDefault()).format(Date(epochMs))
