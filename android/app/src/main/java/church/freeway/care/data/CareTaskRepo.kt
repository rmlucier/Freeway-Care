package church.freeway.care.data

import android.content.Context
import church.freeway.care.app
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

data class CareSlot(val id: String, val date: String, val status: String, val volunteerId: String?, val volunteer: String?)
data class CareTask(val id: String, val title: String, val kind: String, val details: String?, val status: String, val slots: List<CareSlot>)
data class Volunteer(val id: String, val name: String, val phone: String?, val reasons: List<String>)
data class Reminder(val slotId: String, val task: String, val volunteer: String, val phone: String?, val date: String, val details: String?)
data class CircleCard(val kind: String, val refId: String?, val label: String, val detail: String)

/** Care tasks, meal trains, volunteers (§10d.2) and the pastor's own circle (§10d.1). The pastor sends every text. */
class CareTaskRepo(context: Context) {
    private val sb = context.app.supabase

    suspend fun openTasks(): List<CareTask> =
        sb.from("care_tasks").select(Columns.raw("id,title,kind,details,status,care_task_slots(id,slot_date,status,volunteer_id,people(first_name,nickname,last_name))")) {
            filter { isIn("status", listOf("open", "filled")) }; order("created_at", Order.DESCENDING)
        }.decodeList<JsonObject>().map { t ->
            CareTask(t.s("id") ?: "", t.s("title") ?: "", t.s("kind") ?: "", t.s("details"), t.s("status") ?: "",
                ((t["care_task_slots"] as? JsonArray) ?: JsonArray(emptyList())).mapNotNull { it as? JsonObject }.map { sl ->
                    val v = sl["people"] as? JsonObject
                    CareSlot(sl.s("id") ?: "", sl.s("slot_date") ?: "", sl.s("status") ?: "open", sl.s("volunteer_id"),
                        v?.let { listOfNotNull(it.s("nickname") ?: it.s("first_name"), it.s("last_name")).joinToString(" ") })
                }.sortedBy { it.date })
        }

    suspend fun volunteers(taskId: String): List<Volunteer> =
        sb.postgrest.rpc("suggest_volunteers", buildJsonObject { put("p_task", taskId) }).decodeList<JsonObject>().map { r ->
            Volunteer(r.s("person_id") ?: "", r.s("name") ?: "", r.s("phone_e164"),
                (r["reasons"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList())
        }

    suspend fun setSlot(slotId: String, status: String, volunteerId: String? = null) {
        sb.from("care_task_slots").update(buildJsonObject {
            put("status", status); if (volunteerId != null) put("volunteer_id", volunteerId)
        }) { filter { eq("id", slotId) } }
    }

    suspend fun reminders(): List<Reminder> = sb.postgrest.rpc("care_task_reminders").decodeList<JsonObject>().map { r ->
        Reminder(r.s("slot_id") ?: "", r.s("task_title") ?: "", r.s("volunteer") ?: "", r.s("phone_e164"), r.s("slot_date") ?: "", r.s("details"))
    }

    suspend fun markReminded(slotId: String) {
        sb.from("care_task_slots").update(buildJsonObject { put("reminded_on", java.time.LocalDate.now().toString()) }) { filter { eq("id", slotId) } }
    }

    suspend fun circleToday(): List<CircleCard> = sb.postgrest.rpc("my_circle_today").decodeList<JsonObject>().map { r ->
        CircleCard(r.s("kind") ?: "", r.s("ref_id"), r.s("label") ?: "", r.s("detail") ?: "")
    }

    suspend fun circleDone(card: CircleCard) {
        when (card.kind) {
            "circle" -> sb.from("my_circle").update(buildJsonObject { put("last_contact_at", java.time.OffsetDateTime.now().toString()) }) { filter { eq("id", card.refId ?: "") } }
            "rhythm" -> sb.from("my_rhythms").update(buildJsonObject { put("last_done_on", java.time.LocalDate.now().toString()) }) { filter { eq("id", card.refId ?: "") } }
            else -> sb.from("asked_about_me").insert(buildJsonObject { })
        }
    }
}
