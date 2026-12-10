package church.freeway.care.data

import android.content.Context
import church.freeway.care.app
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

data class FamParent(val id: String, val name: String, val phone: String?, val doNotText: Boolean, val band: String?, val bandLabel: String?)
data class FamKid(val id: String, val name: String, val age: Int?, val grade: Int?,
                  val milestones: List<Pair<String, String>> = emptyList(), val notes: List<Triple<String, String, String>> = emptyList())
data class Family(val id: String, val name: String, val parents: List<FamParent>, val kids: List<FamKid>,
                  val band: String?, val awarePastor: String?, val reason: String? = null, val opener: String? = null,
                  val gentle: Boolean = false, val due: Boolean = false, val daysSince: Int? = null, val banner: String? = null)
data class FamSettings(val rhythmDays: Int, val chosen: Boolean, val role: String)
data class MovingUp(val id: String, val name: String, val family: String, val birthday: String, val handedOff: Boolean)

/** Family ministry mode (§10d.6). Kids/youth pastors reach families only through these scoped functions. */
class FamilyRepo(context: Context) {
    private val sb = context.app.supabase

    private fun JsonElement?.arr() = (this as? JsonArray)?.mapNotNull { it as? JsonObject } ?: emptyList()
    private fun parents(e: JsonElement?) = e.arr().map {
        FamParent(it.s("id") ?: "", it.s("name") ?: "", it.s("phone"), it.s("do_not_text") == "true", it.s("band"), it.s("band_label"))
    }
    private fun kids(e: JsonElement?) = e.arr().map { k ->
        FamKid(k.s("id") ?: "", k.s("name") ?: "", k.s("age")?.toIntOrNull(), k.s("grade")?.toIntOrNull(),
            k["milestones"].arr().map { (it.s("kind") ?: "") to (it.s("on") ?: "") },
            k["notes"].arr().map { Triple(it.s("kind") ?: "note", it.s("body") ?: "", it.s("at") ?: "") })
    }

    suspend fun settings(): FamSettings? = sb.postgrest.rpc("fam_settings").decodeList<JsonObject>().firstOrNull()?.let {
        FamSettings(it.s("rhythm_days")?.toIntOrNull() ?: 14, it.s("chosen") == "true", "")
    }
    suspend fun setRhythm(days: Int) { sb.postgrest.rpc("set_family_settings", buildJsonObject { put("p_rhythm_days", days) }) }

    suspend fun today(): List<Family> = sb.postgrest.rpc("today_families").decodeList<JsonObject>().map {
        Family(it.s("household_id") ?: "", it.s("family") ?: "", parents(it["parents"]), kids(it["kids"]), it.s("band"),
            it.s("aware_pastor"), it.s("reason"), it.s("opener"), it.s("gentle") == "true")
    }

    suspend fun all(): List<Family> = sb.postgrest.rpc("my_families").decodeList<JsonObject>().map {
        Family(it.s("household_id") ?: "", it.s("family") ?: "", parents(it["parents"]), kids(it["kids"]), it.s("band"),
            it.s("aware_pastor"), due = it.s("due") == "true", daysSince = it.s("days_since")?.toIntOrNull())
    }.sortedWith(compareByDescending<Family> { it.due }.thenBy { it.name })

    suspend fun get(id: String): Family? {
        val o = sb.postgrest.rpc("get_family", buildJsonObject { put("p_household", id) }).decodeAs<JsonElement>() as? JsonObject ?: return null
        return Family(o.s("household_id") ?: id, o.s("family") ?: "", parents(o["parents"]), kids(o["kids"]), null, null, banner = o.s("banner"))
    }

    suspend fun logContact(parentId: String, channel: String, source: String) {
        sb.postgrest.rpc("log_family_contact", buildJsonObject {
            put("p_person", parentId); put("p_channel", channel); put("p_direction", "out"); put("p_source", source)
        })
    }

    suspend fun addNote(childId: String, body: String, kind: String, sharePastors: List<String>) {
        sb.from("child_notes").insert(buildJsonObject {
            put("person_id", childId); put("body", body); put("kind", kind)
            put("shared_with", buildJsonArray { sharePastors.forEach { add(kotlinx.serialization.json.JsonPrimitive(it)) } })
        })
    }

    /** Roy/Elissa ids, to share a child note with them. */
    suspend fun pastorIds(): List<String> = sb.from("pastors").select().decodeList<JsonObject>()
        .filter { it.s("role") in listOf("admin", "pastor") && it.s("active") != "false" }.mapNotNull { it.s("id") }

    suspend fun addMilestone(childId: String, kind: String) {
        sb.postgrest.rpc("add_child_milestone", buildJsonObject { put("p_child", childId); put("p_kind", kind) })
    }
    suspend fun setFamilyRhythm(householdId: String, days: Int?) {
        sb.postgrest.rpc("set_family_rhythm", buildJsonObject {
            put("p_household", householdId); if (days == null) put("p_days", JsonNull) else put("p_days", days)
        })
    }
    suspend fun handoffToYouth(childId: String, note: String) {
        sb.postgrest.rpc("handoff_to_youth", buildJsonObject { put("p_child", childId); put("p_note", note) })
    }
    suspend fun flagForPastor(householdId: String, reason: String) {
        sb.postgrest.rpc("flag_for_pastor", buildJsonObject { put("p_household", householdId); put("p_reason", reason) })
    }
    suspend fun movingUp(): List<MovingUp> = sb.postgrest.rpc("moving_to_youth", buildJsonObject { put("p_days", 60) })
        .decodeList<JsonObject>().map { MovingUp(it.s("person_id") ?: "", it.s("name") ?: "", it.s("family") ?: "", it.s("birthday") ?: "", it.s("handed_off") == "true") }

    suspend fun saveCue(story: String, bigIdea: String, question: String) {
        sb.postgrest.rpc("create_parent_cue", buildJsonObject {
            put("p_week", JsonNull); put("p_story", story); put("p_big_idea", bigIdea); put("p_question", question)
        })
    }
}
