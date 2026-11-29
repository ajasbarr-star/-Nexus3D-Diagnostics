package com.nexus3d.diagnostics

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey

/**
 * One canonical local registration for each Nexus3D Editor installation.
 * Unique Code is encrypted with Android Keystore; only its SHA-256 digest is indexed.
 */
@Entity(
    tableName = "device_registrations",
    indices = [
        Index(value = ["deviceId"], unique = true),
        Index(value = ["uniqueCodeHash"], unique = true)
    ]
)
data class DeviceRegistration(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val deviceId: String,
    val uniqueCodeHash: String,
    val firstSeenAtEpochMs: Long,
    val lastSeenAtEpochMs: Long,
    @ColumnInfo(defaultValue = "''") val uniqueCodeIv: String = "",
    @ColumnInfo(defaultValue = "''") val uniqueCodeCiphertext: String = ""
)
