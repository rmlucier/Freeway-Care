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

/** Connectedness ring (§8c): the second and last rating. Pastors/staff only, never shown to the person. */
data class Ring(
    val personId: String, val name: String, val ring: String, val reasons: List<String>,
    val disagree: Boolean, val overridden: Boolean, val overrideReason: String?, val careBand: String?,
    val assignedPastor: String?,
)
data class RingMove(val personId: String, val name: String, val from: String, val to: String, val out: Boolean, val reasons: List<String>)

object Rings {
    val order = listOf("core", "connected", "fringe", "new")
    fun label(r: String) = when (r) { "core" -> "Core"; "connected" -> "Connected"; "fringe" -> "Fringe"; else -> "New" }
    /** ARGB: deep purple, teal, grey, blue. */
    fun color(r: String): Long = when (r) { "core" -> 0xFF4527A0; "connected" -> 0xFF00897B; "fringe" -> 0xFF9E9E9E; else -> 0xFF1976D2 }
    fun why(r: Ring) = "${label(r.ring)}: " + r.reasons.joinToString(" · ")
}

private fun JsonObject.strings(k: String) = (this[k] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()

class RingRepo(context: Context) {
    private val sb = context.app.supabase

    suspend fun list(): List<Ring> = sb.postgrest.rpc("connectedness_list").decodeList<JsonObject>().map { r ->
        Ring(r.s("person_id") ?: "", r.s("name") ?: "", r.s("ring") ?: "new", r.strings("reasons"), r.b("disagree"),
            r.b("overridden"), r.s("override_reason"), r.s("care_band"), r.s("assigned_pastor"))
    }

    suspend fun movement(days: Int = 30): List<RingMove> =
        sb.postgrest.rpc("ring_movement", buildJsonObject { put("p_days", days) }).decodeList<JsonObject>().map { m ->
            RingMove(m.s("person_id") ?: "", m.s("name") ?: "", m.s("from_ring") ?: "", m.s("to_ring") ?: "",
                m.s("direction") == "out", m.strings("reasons"))
        }

    /** Pastors only (the database refuses staff). ring null clears the pin. */
    suspend fun override(personId: String, ring: String?, reason: String) {
        sb.postgrest.rpc("override_ring", buildJsonObject { put("p_person", personId); put("p_ring", ring); put("p_reason", reason) })
    }

    /** 1–9 inside the rings (1–3 Fringe, 4–6 Connected, 7–9 Core); null while New. */
    suspend fun position(personId: String): Int? =
        sb.postgrest.rpc("ring_position", buildJsonObject { put("p_person", personId) }).data.trim().toIntOrNull()

    /** Pins the ring by position (sets the ring from its zone). Pastors only; reason required; audited. */
    suspend fun setPosition(personId: String, position: Int, reason: String) {
        sb.postgrest.rpc("set_ring_position", buildJsonObject { put("p_person", personId); put("p_position", position); put("p_reason", reason) })
    }

    suspend fun vibeQueue(): List<Pair<String, String>> =
        sb.postgrest.rpc("vibe_queue").decodeList<JsonObject>().map { (it.s("person_id") ?: "") to (it.s("name") ?: "") }

    /** A vibe is a tap: core / connected / fringe / unknown. No free text. */
    suspend fun recordVibe(personId: String, ring: String) {
        sb.from("vibe_checks").insert(buildJsonObject { put("person_id", personId); put("ring", ring) })
    }
}
