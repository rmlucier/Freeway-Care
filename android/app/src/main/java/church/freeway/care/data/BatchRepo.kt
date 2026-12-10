package church.freeway.care.data

import android.content.Context
import church.freeway.care.app
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Batches (admin). Claude drafts; the pastor approves, edits, skips, and sends here. */
class BatchRepo(context: Context) {
    private val sb = context.app.supabase
    private val ctx = context.applicationContext

    data class Claim(val state: String, val draftId: String?, val body: String?, val phones: List<String>,
                     val names: List<String>, val waitSeconds: Int)

    suspend fun batches(): List<JsonObject> =
        sb.from("batches").select { order("created_at", Order.DESCENDING); limit(30) }.decodeList()

    suspend fun batch(id: String): JsonObject? =
        sb.from("batches").select { filter { eq("id", id) } }.decodeList<JsonObject>().firstOrNull()

    /** Drafts with the recipient's name (person or thread label). */
    suspend fun drafts(batchId: String): List<JsonObject> =
        sb.from("drafts").select(Columns.raw("id, body, status, sort_order, error, person_id, thread_id, people(first_name, nickname, last_name, phone_e164), threads(label, thread_members(people(phone_e164)))")) {
            filter { eq("batch_id", batchId) }; order("sort_order", Order.ASCENDING)
        }.decodeList<JsonObject>().let { rows -> withFamilyNames(rows) }

    /** Kids/youth pastors can't read people rows; fill parent names for their parent-cue drafts. */
    private suspend fun withFamilyNames(rows: List<JsonObject>): List<JsonObject> {
        if (rows.none { it["people"] !is JsonObject && it.s("person_id") != null }) return rows
        val parents = runCatching { FamilyRepo(ctx).all().flatMap { it.parents } }.getOrDefault(emptyList()).associateBy { it.id }
        return rows.map { r ->
            val p = parents[r.s("person_id")] ?: return@map r
            if (r["people"] is JsonObject) r else JsonObject(r + ("people" to buildJsonObject {
                put("first_name", p.name.substringBefore(' ')); put("last_name", p.name.substringAfter(' ', "")); put("phone_e164", p.phone)
            }))
        }
    }

    suspend fun setStatus(draftId: String, status: String) {
        sb.from("drafts").update(buildJsonObject { put("status", status) }) { filter { eq("id", draftId) } }
    }

    /** The pastor's own edit; also teaches the voice profile (draft_edits). */
    suspend fun edit(draftId: String, original: String, edited: String) {
        sb.from("drafts").update(buildJsonObject { put("body", edited); put("status", "approved") }) { filter { eq("id", draftId) } }
        val me = sb.auth.currentUserOrNull()?.id ?: return
        runCatching {
            sb.from("draft_edits").insert(buildJsonObject {
                put("pastor_id", me); put("original", original); put("edited", edited); put("context", "batch")
            })
        }
    }

    suspend fun setBatchStatus(batchId: String, status: String) {
        sb.from("batches").update(buildJsonObject { put("status", status) }) { filter { eq("id", batchId) } }
    }

    suspend fun claim(batchId: String): Claim {
        val r = sb.postgrest.rpc("claim_next_draft", buildJsonObject { put("p_batch", batchId) }).decodeList<JsonObject>().first()
        fun arr(k: String) = (r[k] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()
        return Claim(r.s("state") ?: "stopped", r.s("draft_id"), r.s("body"), arr("phones"), arr("names"),
            r.s("wait_seconds")?.toIntOrNull() ?: 30)
    }

    suspend fun finish(draftId: String, outcome: String, error: String?) {
        sb.postgrest.rpc("finish_draft", buildJsonObject { put("p_draft", draftId); put("p_outcome", outcome); put("p_error", error) })
    }

    suspend fun markManualSent(draftId: String) {
        sb.postgrest.rpc("mark_manual_sent", buildJsonObject { put("p_draft", draftId) })
    }
}
