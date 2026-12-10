package church.freeway.care.data

import android.content.Context
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow

@Dao
interface PeopleDao {
    @Query("select * from people where status not in ('moved','left','deceased') and archived = 0 order by firstName, lastName")
    fun observeAll(): Flow<List<PersonEntity>>

    @Upsert
    suspend fun upsertAll(people: List<PersonEntity>)

    @Query("delete from people")
    suspend fun clear()

    @Query("select * from people where id = :id")
    suspend fun get(id: String): PersonEntity?

    @Query("select * from people where phoneE164 = :phone")
    suspend fun byPhone(phone: String): List<PersonEntity>

    @Query("select * from people where status not in ('moved','left','deceased')")
    suspend fun allActive(): List<PersonEntity>

    @Query("""select * from people where status not in ('moved','left','deceased')
              and (firstName like '%' || :q || '%' or lastName like '%' || :q || '%' or nickname like '%' || :q || '%')
              order by firstName, lastName limit 50""")
    suspend fun search(q: String): List<PersonEntity>
}

@Dao
interface PendingContactDao {
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun add(e: PendingContactEntity)

    @Query("select * from pending_contacts order by occurredAt")
    suspend fun all(): List<PendingContactEntity>

    @Query("delete from pending_contacts where localId in (:ids)")
    suspend fun remove(ids: List<String>)
}

@Dao
interface SyncStateDao {
    @Query("select value from sync_state where `key` = :key")
    suspend fun get(key: String): String?

    @Upsert
    suspend fun put(s: SyncStateEntity)

    @Query("delete from sync_state")
    suspend fun clear()
}

@Dao
interface PendingNoteDao {
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun add(e: PendingNoteEntity)

    @Query("select * from pending_notes order by createdAt")
    suspend fun all(): List<PendingNoteEntity>

    @Query("delete from pending_notes where localId in (:ids)")
    suspend fun remove(ids: List<String>)
}

@Database(entities = [PersonEntity::class, PendingContactEntity::class, SyncStateEntity::class, PendingNoteEntity::class], version = 3, exportSchema = true)
abstract class AppDatabase : RoomDatabase() {
    abstract fun people(): PeopleDao
    abstract fun pendingContacts(): PendingContactDao
    abstract fun syncState(): SyncStateDao
    abstract fun pendingNotes(): PendingNoteDao

    companion object {
        /** v3: PCO photo + archived flag. Resets the people cursor so every row re-syncs with the new columns. */
        val MIGRATION_2_3 = object : androidx.room.migration.Migration(2, 3) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE people ADD COLUMN photoUrl TEXT")
                db.execSQL("ALTER TABLE people ADD COLUMN archived INTEGER NOT NULL DEFAULT 0")
                db.execSQL("DELETE FROM sync_state WHERE `key` = 'people_cursor'")
            }
        }
        @Volatile private var instance: AppDatabase? = null
        fun get(context: Context): AppDatabase = instance ?: synchronized(this) {
            instance ?: Room.databaseBuilder(context, AppDatabase::class.java, "freeway-care.db")
                // v1 never shipped to anyone; the people table is a cache that refills on sync.
                .fallbackToDestructiveMigrationFrom(1).addMigrations(MIGRATION_2_3).build().also { instance = it }
        }
    }
}
