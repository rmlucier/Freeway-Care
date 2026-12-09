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
    @Query("select * from people where status not in ('moved','left','deceased') order by firstName, lastName")
    fun observeAll(): Flow<List<PersonEntity>>

    @Upsert
    suspend fun upsertAll(people: List<PersonEntity>)

    @Query("delete from people")
    suspend fun clear()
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

@Database(entities = [PersonEntity::class, PendingContactEntity::class, SyncStateEntity::class], version = 1, exportSchema = true)
abstract class AppDatabase : RoomDatabase() {
    abstract fun people(): PeopleDao
    abstract fun pendingContacts(): PendingContactDao
    abstract fun syncState(): SyncStateDao

    companion object {
        @Volatile private var instance: AppDatabase? = null
        fun get(context: Context): AppDatabase = instance ?: synchronized(this) {
            instance ?: Room.databaseBuilder(context, AppDatabase::class.java, "freeway-care.db").build().also { instance = it }
        }
    }
}
