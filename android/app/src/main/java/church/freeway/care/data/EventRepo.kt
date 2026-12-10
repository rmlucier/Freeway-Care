package church.freeway.care.data

import android.content.Context
import church.freeway.care.app
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

data class ChurchEvent(val id: String, val title: String, val startsAt: String, val location: String?, val audience: List<String>, val boost: Int)
data class InviteFit(val personId: String, val name: String, val reasons: List<String>, val mine: Boolean)
data class FollowUp(val personId: String, val name: String, val eventTitle: String, val kind: String)

/** Church calendar → personal invitations (§10a). The pastor invites; the app never sends. */
class EventRepo(context: Context) {
    private val sb = context.app.supabase

    suspend fun upcoming(): List<ChurchEvent> =
        sb.from("church_events").select {
            filter { eq("cancelled", false); gte("starts_at", java.time.OffsetDateTime.now().toString()) }
            order("starts_at", Order.ASCENDING); limit(60)
        }.decodeList<JsonObject>().map { e ->
            ChurchEvent(e.s("id") ?: "", e.s("title") ?: "", e.s("starts_at") ?: "", e.s("location"),
                (e["audience"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList(),
                e.s("invite_priority")?.toIntOrNull() ?: 0)
        }

    suspend fun whoToInvite(eventId: String, mineOnly: Boolean): List<InviteFit> =
        sb.postgrest.rpc("who_should_i_invite", buildJsonObject { put("p_event", eventId); put("p_limit", 30); put("p_mine_only", mineOnly) })
            .decodeList<JsonObject>().map { r ->
                InviteFit(r.s("person_id") ?: "", r.s("name") ?: "",
                    (r["reasons"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList(), r.b("assigned_to_me"))
            }

    suspend fun followUps(): List<FollowUp> = sb.postgrest.rpc("event_followups").decodeList<JsonObject>().map { r ->
        FollowUp(r.s("person_id") ?: "", r.s("name") ?: "", r.s("event_title") ?: "", r.s("kind") ?: "")
    }

    suspend fun logInvite(eventId: String, personId: String) {
        sb.from("event_invites").insert(buildJsonObject { put("event_id", eventId); put("person_id", personId); put("via", "manual") })
    }
}
