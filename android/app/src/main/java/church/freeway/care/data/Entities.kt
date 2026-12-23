package church.freeway.care.data

import androidx.room.Entity
import androidx.room.PrimaryKey

/** Shared-tier person basics, mirrored from Supabase for offline use. No care notes here. */
@Entity(tableName = "people")
data class PersonEntity(
    @PrimaryKey val id: String,
    val firstName: String,
    val lastName: String?,
    val nickname: String?,
    val phoneE164: String?,
    val status: String,
    val assignedPastor: String?,
    val doNotText: Boolean,
    val updatedAt: String,
    val photoUrl: String? = null,                                  // PCO profile photo
    @androidx.room.ColumnInfo(defaultValue = "0") val archived: Boolean = false,   // cleaned up: hidden from lists
) {
    val displayName: String get() = listOfNotNull(nickname ?: firstName, lastName).joinToString(" ")
}

/** Contact events made on the phone, queued until they reach the server. Metadata only. */
@Entity(tableName = "pending_contacts")
data class PendingContactEntity(
    @PrimaryKey val localId: String,      // UUID; also sent as the server id so retries can't duplicate
    val personId: String,
    val channel: String,
    val direction: String,
    val occurredAt: String,
    val source: String,
)

/** An incoming text sounded like someone needs extra care. The topic only ("hospital"), never the words. */
@Entity(tableName = "pending_care_flags")
data class PendingCareFlagEntity(
    @PrimaryKey val localId: String,      // UUID; also the server id so a retry can't duplicate
    val personId: String,
    val topic: String,
    val occurredAt: String,
)

@Entity(tableName = "sync_state")
data class SyncStateEntity(
    @PrimaryKey val key: String,
    val value: String,
)

/** Quick notes written on the phone, queued until they reach the server (works offline). */
@Entity(tableName = "pending_notes")
data class PendingNoteEntity(
    @PrimaryKey val localId: String,      // UUID; also the server id so a retry can't duplicate
    val personId: String,
    val body: String,
    val source: String,                   // 'app' | 'widget'
    val createdAt: String,
)
