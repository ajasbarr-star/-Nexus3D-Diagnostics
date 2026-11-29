package com.nexus3d.diagnostics

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

@Database(entities = [DiagnosticEvent::class, DeviceRegistration::class], version = 8, exportSchema = true)
abstract class DiagnosticsDatabase : RoomDatabase() {
    abstract fun eventDao(): DiagnosticEventDao
    abstract fun deviceRegistrationDao(): DeviceRegistrationDao

    companion object {
        const val DATABASE_NAME = "nexus3d-diagnostics.db"

        /**
         * The single database factory used by both the UI and the IPC receiver.
         * Keeping the complete migration chain here prevents schema drift between
         * the two entry points and preserves existing diagnostic records.
         */
        fun open(context: Context, databaseName: String = DATABASE_NAME): DiagnosticsDatabase =
            Room.databaseBuilder(
                context.applicationContext,
                DiagnosticsDatabase::class.java,
                databaseName
            ).addMigrations(
                MIGRATION_1_2,
                MIGRATION_2_3,
                MIGRATION_3_4,
                MIGRATION_4_5,
                MIGRATION_5_6,
                MIGRATION_6_7,
                MIGRATION_7_8
            ).build()

        val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE diagnostic_events ADD COLUMN eventId TEXT NOT NULL DEFAULT ''")
                db.execSQL("ALTER TABLE diagnostic_events ADD COLUMN deviceId TEXT NOT NULL DEFAULT 'legacy-local'")
                db.execSQL("ALTER TABLE diagnostic_events ADD COLUMN sequence INTEGER NOT NULL DEFAULT 0")
                db.execSQL("ALTER TABLE diagnostic_events ADD COLUMN schemaVersion INTEGER NOT NULL DEFAULT 1")
                db.execSQL("UPDATE diagnostic_events SET eventId = 'legacy-' || id, sequence = id")
            }
        }

        val MIGRATION_2_3 = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                // Preserve all existing rows while repairing any duplicates created by
                // the former check-then-insert implementation before enforcing uniqueness.
                db.execSQL(
                    "UPDATE diagnostic_events " +
                        "SET details = '[MIGRATION: duplicate event ID repaired; original=' || eventId || ']\\n' || details, " +
                        "eventId = 'legacy-duplicate-' || id || '-' || substr(eventId, 1, 36) " +
                        "WHERE id NOT IN (" +
                        "  SELECT MIN(id) FROM diagnostic_events GROUP BY deviceId, eventId" +
                        ") AND (deviceId, eventId) IN (" +
                        "  SELECT deviceId, eventId FROM diagnostic_events GROUP BY deviceId, eventId HAVING COUNT(*) > 1" +
                        ")"
                )
                db.execSQL(
                    "CREATE UNIQUE INDEX IF NOT EXISTS index_diagnostic_events_deviceId_eventId " +
                        "ON diagnostic_events(deviceId, eventId)"
                )
            }
        }

        val MIGRATION_3_4 = object : Migration(3, 4) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("DROP INDEX IF EXISTS index_diagnostic_events_eventId")
                db.execSQL(
                    "CREATE UNIQUE INDEX IF NOT EXISTS index_diagnostic_events_deviceId_eventId " +
                        "ON diagnostic_events(deviceId, eventId)"
                )
            }
        }

        val MIGRATION_4_5 = object : Migration(4, 5) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE diagnostic_events ADD COLUMN uniqueCode TEXT NOT NULL DEFAULT ''")
            }
        }

        /** Add a durable one-to-one identity registry without touching legacy event rows. */
        val MIGRATION_5_6 = object : Migration(5, 6) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS device_registrations (" +
                        "id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, " +
                        "deviceId TEXT NOT NULL, " +
                        "uniqueCodeHash TEXT NOT NULL, " +
                        "firstSeenAtEpochMs INTEGER NOT NULL, " +
                        "lastSeenAtEpochMs INTEGER NOT NULL)"
                )
                db.execSQL(
                    "CREATE UNIQUE INDEX IF NOT EXISTS index_device_registrations_deviceId " +
                        "ON device_registrations(deviceId)"
                )
                db.execSQL(
                    "CREATE UNIQUE INDEX IF NOT EXISTS index_device_registrations_uniqueCodeHash " +
                        "ON device_registrations(uniqueCodeHash)"
                )
            }
        }

        val MIGRATION_6_7 = object : Migration(6, 7) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE device_registrations ADD COLUMN uniqueCodeIv TEXT NOT NULL DEFAULT ''")
                db.execSQL("ALTER TABLE device_registrations ADD COLUMN uniqueCodeCiphertext TEXT NOT NULL DEFAULT ''")
            }
        }

        /**
         * Remove historical plaintext authentication codes from event rows.
         * Event IDs, report content, timestamps, and indexes remain untouched.
         * The canonical encrypted identity remains in device_registrations.
         */
        val MIGRATION_7_8 = object : Migration(7, 8) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("UPDATE diagnostic_events SET uniqueCode = '' WHERE uniqueCode <> ''")
            }
        }
    }
}
