package com.nexus3d.diagnostics

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query

@Dao
interface DeviceRegistrationDao {
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insert(registration: DeviceRegistration): Long

    @Query("SELECT * FROM device_registrations WHERE deviceId = :deviceId LIMIT 1")
    suspend fun findByDeviceId(deviceId: String): DeviceRegistration?

    @Query("SELECT * FROM device_registrations WHERE uniqueCodeHash = :uniqueCodeHash LIMIT 1")
    suspend fun findByUniqueCodeHash(uniqueCodeHash: String): DeviceRegistration?

    @Query("UPDATE device_registrations SET lastSeenAtEpochMs = :timestamp WHERE id = :recordId")
    suspend fun updateLastSeen(recordId: Long, timestamp: Long): Int

    @Query("SELECT COUNT(*) FROM device_registrations")
    suspend fun count(): Int
}
