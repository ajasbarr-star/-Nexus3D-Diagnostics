package com.nexus3d.diagnostics

import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.Query
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Models the schema shipped by Diagnostics Build #345 (Room version 4).
 * It intentionally has no uniqueCode column and no device registration table.
 */
@Entity(
    tableName = "diagnostic_events",
    indices = [Index(value = ["deviceId", "eventId"], unique = true)]
)
data class LegacyDiagnosticEventV4(
    @PrimaryKey(autoGenerate = true) val id: Long = 0,
    val source: String,
    val severity: String,
    val title: String,
    val details: String,
    val sessionId: String? = null,
    val createdAtEpochMs: Long,
    @ColumnInfo(defaultValue = "''") val eventId: String = "",
    @ColumnInfo(defaultValue = "'legacy-local'") val deviceId: String = "legacy-local",
    @ColumnInfo(defaultValue = "0") val sequence: Long = 0,
    @ColumnInfo(defaultValue = "1") val schemaVersion: Int = 1
)

@Dao
interface LegacyDiagnosticsEventDao {
    @Query("SELECT COUNT(*) FROM diagnostic_events")
    fun count(): Int
}

@Database(entities = [LegacyDiagnosticEventV4::class], version = 4, exportSchema = false)
abstract class LegacyDiagnosticsDatabaseV4 : RoomDatabase() {
    abstract fun eventDao(): LegacyDiagnosticsEventDao
}

@Database(entities = [DiagnosticEvent::class, DeviceRegistration::class], version = 7, exportSchema = false)
abstract class LegacyDiagnosticsDatabaseV7 : RoomDatabase()

@RunWith(AndroidJUnit4::class)
class DiagnosticsDatabaseMigrationTest {
    @Test
    fun build345DatabaseUpgradesToVersion7AndPreservesExistingEvents() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val databaseName = "diagnostics-migration-regression-${System.nanoTime()}.db"

        val legacyDatabase = Room.databaseBuilder(
            context,
            LegacyDiagnosticsDatabaseV4::class.java,
            databaseName
        ).build()

        try {
            legacyDatabase.openHelper.writableDatabase.execSQL(
                """
                INSERT INTO diagnostic_events (
                    source, severity, title, details, sessionId, createdAtEpochMs,
                    eventId, deviceId, sequence, schemaVersion
                ) VALUES (
                    'RDS_LOGCAT', 'INFO', 'Preserved Build 345 event', 'migration regression record',
                    NULL, 1730000000000, 'legacy-event-345',
                    'legacy-device-345', 42, 1
                )
                """.trimIndent()
            )
        } finally {
            legacyDatabase.close()
        }

        val upgradedDatabase = DiagnosticsDatabase.open(context, databaseName)
        try {
            val migratedSqlite = upgradedDatabase.openHelper.writableDatabase
            assertEquals("Room database must be upgraded to schema version 8", 8, migratedSqlite.version)

            migratedSqlite.query(
                """
                SELECT title, details, eventId, deviceId, sequence, schemaVersion, uniqueCode
                FROM diagnostic_events
                WHERE eventId = 'legacy-event-345'
                """.trimIndent()
            ).use { cursor ->
                assertTrue("The Build 345 event must remain after migration", cursor.moveToFirst())
                assertEquals("Preserved Build 345 event", cursor.getString(0))
                assertEquals("migration regression record", cursor.getString(1))
                assertEquals("legacy-event-345", cursor.getString(2))
                assertEquals("legacy-device-345", cursor.getString(3))
                assertEquals(42L, cursor.getLong(4))
                assertEquals(1, cursor.getInt(5))
                assertEquals("", cursor.getString(6))
                assertTrue("Only the original event should exist", !cursor.moveToNext())
            }

            migratedSqlite.query("SELECT COUNT(*) FROM device_registrations").use { cursor ->
                assertTrue(cursor.moveToFirst())
                assertEquals("Migration must create an empty identity registry without inventing records", 0, cursor.getInt(0))
            }
            migratedSqlite.query("PRAGMA table_info(device_registrations)").use { cursor ->
                val columns = mutableSetOf<String>()
                while (cursor.moveToNext()) columns.add(cursor.getString(1))
                assertTrue("Encrypted Unique Code IV column must exist", "uniqueCodeIv" in columns)
                assertTrue("Encrypted Unique Code ciphertext column must exist", "uniqueCodeCiphertext" in columns)
            }
        } finally {
            upgradedDatabase.close()
            context.deleteDatabase(databaseName)
        }
    }

    @Test
    fun uniqueCodeIsEncryptedAtRestAndCanBeRecoveredForApkInfo() {
        val uniqueCode = "N3D-0123456789ABCDEF0123456789ABCDEF"
        val encrypted = BridgeIdentityCrypto.encrypt(uniqueCode)
        assertNotEquals("Unique Code must not be stored as plaintext", uniqueCode, encrypted.ciphertext)
        assertEquals(uniqueCode, BridgeIdentityCrypto.decrypt(encrypted.iv, encrypted.ciphertext))
    }

    @Test
    fun recoveryGrantIsEncryptedAtRestAndConsumedOnlyOnce() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val deviceId = "270665a3-99d9-4b11-9e89-199472515bca"
        val grant = "a".repeat(64)
        val expiryBase = java.text.SimpleDateFormat(
            "yyyy-MM-dd'T'HH:mm:ss.SSS",
            java.util.Locale.US
        ).apply {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
        }.format(java.util.Date(System.currentTimeMillis() + 240_000L))
        val expiresAt = "${expiryBase}456+00:00"

        assertTrue(DeviceRecoveryGrantStore.save(context, deviceId, grant, expiresAt))
        val storedCiphertext = context.getSharedPreferences(
            "nexus3d_device_recovery_grants",
            android.content.Context.MODE_PRIVATE
        ).getString("${deviceId}_cipher", null)
        assertNotEquals("Recovery grant must be encrypted at rest", grant, storedCiphertext)

        val consumed = DeviceRecoveryGrantStore.consume(context, deviceId)
        assertEquals(deviceId, consumed?.installationId)
        assertEquals(grant, consumed?.value)
        assertNull("Recovery grant must not be reusable", DeviceRecoveryGrantStore.consume(context, deviceId))
    }

    @Test
    fun deviceRegistrationEnforcesOneToOneDeviceAndCodeBinding() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val databaseName = "diagnostics-identity-regression-${System.nanoTime()}.db"
        val database = DiagnosticsDatabase.open(context, databaseName)
        try {
            val dao = database.deviceRegistrationDao()
            val first = DeviceRegistration(
                deviceId = "270665a3-99d9-4b11-9e89-199472515bca",
                uniqueCodeHash = "hash-one",
                firstSeenAtEpochMs = 1L,
                lastSeenAtEpochMs = 1L
            )
            assertTrue("First registration should be inserted", dao.insert(first) > 0L)
            assertEquals(
                "A second Unique Code must not be attached to the same Device ID",
                -1L,
                dao.insert(first.copy(uniqueCodeHash = "hash-two"))
            )
            assertEquals(
                "A Unique Code hash must not be reused by another Device ID",
                -1L,
                dao.insert(first.copy(id = 0, deviceId = "8c21f4b2-0000-4000-8000-000000000001"))
            )
            assertEquals(1, dao.count())
        } finally {
            database.close()
            context.deleteDatabase(databaseName)
        }
    }
    @Test
    fun version7UpgradeRedactsPlaintextUniqueCodeWithoutDeletingReportData() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val databaseName = "diagnostics-v7-redaction-${System.nanoTime()}.db"
        val legacy = Room.databaseBuilder(
            context,
            LegacyDiagnosticsDatabaseV7::class.java,
            databaseName
        ).build()
        val secret = "N3D-0123456789ABCDEF0123456789ABCDEF"
        try {
            legacy.openHelper.writableDatabase.execSQL(
                """
                INSERT INTO diagnostic_events (
                    source, severity, title, details, sessionId, createdAtEpochMs,
                    eventId, deviceId, sequence, schemaVersion, uniqueCode
                ) VALUES (
                    'RDS_LOGCAT', 'ERROR', 'Preserve report', 'Keep all report details',
                    'session-v7', 1730000000000, 'legacy-v7-event',
                    'legacy-v7-device', 91, 1, ?
                )
                """.trimIndent(),
                arrayOf(secret)
            )
        } finally {
            legacy.close()
        }

        val upgraded = DiagnosticsDatabase.open(context, databaseName)
        try {
            val sqlite = upgraded.openHelper.writableDatabase
            assertEquals(8, sqlite.version)
            sqlite.query(
                """
                SELECT title, details, sessionId, createdAtEpochMs, eventId,
                       deviceId, sequence, schemaVersion, uniqueCode
                FROM diagnostic_events WHERE eventId = 'legacy-v7-event'
                """.trimIndent()
            ).use { cursor ->
                assertTrue("Legacy report must remain after migration", cursor.moveToFirst())
                assertEquals("Preserve report", cursor.getString(0))
                assertEquals("Keep all report details", cursor.getString(1))
                assertEquals("session-v7", cursor.getString(2))
                assertEquals(1730000000000L, cursor.getLong(3))
                assertEquals("legacy-v7-event", cursor.getString(4))
                assertEquals("legacy-v7-device", cursor.getString(5))
                assertEquals(91L, cursor.getLong(6))
                assertEquals(1, cursor.getInt(7))
                assertEquals("Plaintext authentication code must be redacted", "", cursor.getString(8))
                assertTrue("No duplicate report should be created", !cursor.moveToNext())
            }
        } finally {
            upgraded.close()
            context.deleteDatabase(databaseName)
        }
    }


}
