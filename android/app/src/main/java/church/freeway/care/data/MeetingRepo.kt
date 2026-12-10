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

data class LastMet(val at: String?, val kind: String?, val place: String?, val upcoming: String?)
data class Milestone(val personId: String, val name: String, val milestone: String, val onDate: String, val years: Int)
data class PrayerShare(val text: String, val phones: List<String>)

/** Meetings (logged, never booked), milestones, prayer team sharing (§10d.3–5). */
class MeetingRepo(context: Context) {
    private val sb = context.app.supabase

    suspend fun lastMet(personId: String): LastMet? =
        sb.postgrest.rpc("last_meeting", buildJsonObject { put("p_person", personId) }).decodeList<JsonObject>().firstOrNull()?.let {
            LastMet(it.s("met_at"), it.s("kind"), it.s("place"), it.s("upcoming"))
        }

    suspend fun logMeeting(personId: String, kind: String, place: String?) {
        sb.from("meetings").insert(buildJsonObject { put("person_id", personId); put("kind", kind); if (!place.isNullOrBlank()) put("place", place) })
    }

    suspend fun milestones(): List<Milestone> = sb.postgrest.rpc("milestones_upcoming", buildJsonObject { put("p_days", 7) })
        .decodeList<JsonObject>().map { Milestone(it.s("person_id") ?: "", it.s("name") ?: "", it.s("milestone") ?: "", it.s("on_date") ?: "", it.s("years")?.toIntOrNull() ?: 1) }

    /** Permission is asked each time; the server refuses without it. Returns the exact text and the team's phones. */
    suspend fun sharePrayer(prayerId: String, privacy: String, kind: String = "request"): PrayerShare? =
        sb.postgrest.rpc("share_prayer", buildJsonObject {
            put("p_prayer", prayerId); put("p_privacy", privacy); put("p_permission", true); put("p_kind", kind)
        }).decodeList<JsonObject>().firstOrNull()?.let { r ->
            PrayerShare(r.s("text_shared") ?: "", (r["phones"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList())
        }
}
