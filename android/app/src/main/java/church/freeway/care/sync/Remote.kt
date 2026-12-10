package church.freeway.care.sync

import church.freeway.care.data.PendingContactEntity
import church.freeway.care.data.PersonEntity
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Columns pulled from `people`. Shared tier only: no care notes, no ratings. */
@Serializable
data class PersonRow(
    val id: String,
    @SerialName("first_name") val firstName: String,
    @SerialName("last_name") val lastName: String? = null,
    val nickname: String? = null,
    @SerialName("phone_e164") val phoneE164: String? = null,
    val status: String,
    @SerialName("assigned_pastor") val assignedPastor: String? = null,
    @SerialName("do_not_text") val doNotText: Boolean = false,
    @SerialName("updated_at") val updatedAt: String,
    @SerialName("photo_url") val photoUrl: String? = null,
    @SerialName("archived_at") val archivedAt: String? = null,
) {
    fun toEntity() = PersonEntity(id, firstName, lastName, nickname, phoneE164, status, assignedPastor, doNotText, updatedAt,
        photoUrl, archivedAt != null)

    companion object {
        const val COLUMNS = "id,first_name,last_name,nickname,phone_e164,status,assigned_pastor,do_not_text,updated_at,photo_url,archived_at"
    }
}

/** What goes up to `contact_events`. church_id and pastor_id are stamped server-side. */
@Serializable
data class ContactEventRow(
    val id: String,
    @SerialName("person_id") val personId: String,
    val channel: String,
    val direction: String,
    @SerialName("occurred_at") val occurredAt: String,
    val source: String,
) {
    companion object {
        fun from(e: PendingContactEntity) = ContactEventRow(e.localId, e.personId, e.channel, e.direction, e.occurredAt, e.source)
    }
}

@Serializable
data class NoteRow(
    val id: String,
    @SerialName("person_id") val personId: String,
    val body: String,
    val source: String,
    @SerialName("created_at") val createdAt: String,
) {
    companion object {
        fun from(e: church.freeway.care.data.PendingNoteEntity) = NoteRow(e.localId, e.personId, e.body, e.source, e.createdAt)
    }
}
