package church.freeway.care.data

import android.content.Context
import church.freeway.care.app
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Care Level (§8b): pastors and staff only. Never shown to the person, never put in a text. */
data class CareLevel(
    val personId: String, val name: String, val level: Int?, val band: String, val reasons: List<String>,
    val overridden: Boolean, val overrideReason: String?, val assignedPastor: String?,
)

data class Mentorship(val id: String, val kind: String, val status: String, val paulId: String, val timothyId: String,
                      val focus: String?, val lastMetOn: String?, val stalled: Boolean)

/** Same cut-offs as the database's care_band(level). */
fun careBand(level: Int?): String = when {
    level == null -> "new"; level <= 2 -> "care_now"; level <= 4 -> "outreach"
    level <= 6 -> "connection"; level <= 8 -> "next_step"; else -> "thriving"
}

object Bands {
    val order = listOf("care_now", "outreach", "connection", "next_step", "thriving", "new")
    fun label(band: String) = when (band) {
        "care_now" -> "Needs care now"; "outreach" -> "Needs outreach"; "connection" -> "Needs connection"
        "next_step" -> "Needs a next step"; "thriving" -> "Thriving"; else -> "New, first 6 weeks"
    }
    fun short(band: String) = when (band) {
        "care_now" -> "Care now"; "outreach" -> "Outreach"; "connection" -> "Connection"
        "next_step" -> "Next step"; "thriving" -> "Thriving"; else -> "New"
    }
    /** ARGB: red, orange, yellow, light green, green, blue. */
    fun color(band: String): Long = when (band) {
        "care_now" -> 0xFFD32F2F; "outreach" -> 0xFFF57C00; "connection" -> 0xFFFBC02D
        "next_step" -> 0xFF8BC34A; "thriving" -> 0xFF2E7D32; else -> 0xFF1976D2
    }
    fun why(c: CareLevel) = "Why ${c.level ?: "new"}: " + c.reasons.joinToString(" · ")
}

class CareLevelRepo(context: Context) {
    private val sb = context.app.supabase

    suspend fun list(band: String? = null): List<CareLevel> =
        sb.postgrest.rpc("care_level_list", buildJsonObject { if (band != null) put("p_band", band) })
            .decodeList<JsonObject>().map { r ->
                CareLevel(
                    personId = r.s("person_id") ?: "", name = r.s("name") ?: "",
                    level = r.s("level")?.toIntOrNull(), band = r.s("band") ?: "new",
                    reasons = (r["reasons"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList(),
                    overridden = r.b("overridden"), overrideReason = r.s("override_reason"), assignedPastor = r.s("assigned_pastor"),
                )
            }

    /** Pastors only (the database refuses staff). level null clears the pin. */
    suspend fun override(personId: String, level: Int?, reason: String) {
        sb.postgrest.rpc("override_care_level", buildJsonObject {
            put("p_person", personId); put("p_level", level); put("p_reason", reason)
        })
    }

    suspend fun mentorships(personId: String): List<Mentorship> =
        sb.from("mentorships").select {
            filter { or { eq("mentor_id", personId); eq("mentee_id", personId) } }
        }.decodeList<JsonObject>().filter { it.s("status") != "completed" }.map { m ->
            val rhythm = m.s("rhythm_days")?.toLongOrNull() ?: 14
            val last = (m.s("last_met_on") ?: m.s("started_on"))?.let { runCatching { java.time.LocalDate.parse(it) }.getOrNull() }
            Mentorship(m.s("id") ?: "", m.s("kind") ?: "paul_timothy", m.s("status") ?: "active",
                m.s("mentor_id") ?: "", m.s("mentee_id") ?: "", m.s("focus"), m.s("last_met_on"),
                m.s("status") == "active" && last != null && last.isBefore(java.time.LocalDate.now().minusDays(2 * rhythm)))
        }
}
