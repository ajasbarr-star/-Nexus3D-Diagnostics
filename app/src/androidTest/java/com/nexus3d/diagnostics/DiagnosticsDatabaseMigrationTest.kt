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
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Models the schema shipped by Diagnostics Build #345 (Room version 4).
 * It intentionally has no uniqueCode column.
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

@RunWith(AndroidJUnit4::class)
class DiagnosticsDatabaseMigrationTest {
    @Test
    fun build345DatabaseUpgradesToVersion5AndPreservesExistingEvents() {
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
            assertEquals("Room database must be upgraded to schema version 5", 5, migratedSqlite.version)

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
        } finally {
            upgradedDatabase.close()
            context.deleteDatabase(databaseName)
        }
    }
}
