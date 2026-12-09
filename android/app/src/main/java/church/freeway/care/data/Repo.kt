package church.freeway.care.data

import android.content.Context
import church.freeway.care.app
import church.freeway.care.sync.SyncScheduler
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.time.LocalDate
import java.time.OffsetDateTime
import java.util.UUID

/** Text value of a JSON field, or null. */
fun JsonObject.s(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.content
fun JsonObject.b(key: String): Boolean = s(key) == "true"

data class TimelineItem(val at: String, val kind: String, val text: String)

/** Online reads/writes. Everything runs as the signed-in pastor, so RLS decides what comes back. */
class Repo(private val context: Context) {
    private val app = context.app
    private val sb get() = app.supabase
    val myId: String? get() = sb.auth.currentUserOrNull()?.id

    suspend fun myRole(): String? = myId?.let { id ->
        sb.from("pastors").select { filter { eq("id", id) } }.decodeList<JsonObject>().firstOrNull()?.s("role")
    }

    suspend fun today(): List<JsonObject> = sb.postgrest.rpc("get_today").decodeList()

    suspend fun person(id: String): JsonObject? =
        sb.from("people").select { filter { eq("id", id) } }.decodeList<JsonObject>().firstOrNull()

    suspend fun about(id: String): Map<String, List<JsonObject>> = buildMap {
        for (t in listOf("work", "relationships", "life_goals", "dreams", "bible_reading", "gifts_skills", "interests")) {
            put(t, runCatching { sb.from(t).select { filter { eq("person_id", id) } }.decodeList<JsonObject>() }.getOrDefault(emptyList()))
        }
        put("groups", runCatching {
            sb.from("group_members").select(io.github.jan.supabase.postgrest.query.Columns.raw("role, groups(name, kind, archived)")) {
                filter { eq("person_id", id) }
            }.decodeList<JsonObject>()
        }.getOrDefault(emptyList()))
    }

    suspend fun promises(id: String): List<JsonObject> =
        sb.from("promises").select { filter { eq("person_id", id) }; order("due_on", Order.ASCENDING) }.decodeList()

    /** Timeline: contacts, life events, promises, own quick notes (audited read). Metadata only for contacts. */
    suspend fun timeline(id: String): List<TimelineItem> {
        val items = mutableListOf<TimelineItem>()
        runCatching {
            sb.from("contact_events").select { filter { eq("person_id", id) }; order("occurred_at", Order.DESCENDING); limit(100) }
                .decodeList<JsonObject>().forEach {
                    val dir = if (it.s("direction") == "in") "from them" else "you"
                    items += TimelineItem(it.s("occurred_at") ?: "", "contact", "${it.s("channel")} · $dir")
                }
        }
        runCatching {
            sb.from("life_events").select { filter { eq("person_id", id) } }.decodeList<JsonObject>().forEach {
                items += TimelineItem(it.s("event_date") ?: it.s("created_at") ?: "", "life event",
                    listOfNotNull(it.s("event_type")?.replace('_', ' '), it.s("note")).joinToString(": "))
            }
        }
        runCatching {
            promises(id).forEach { items += TimelineItem(it.s("created_at") ?: "", "promise", "${it.s("promise")} (${it.s("status")})") }
        }
        runCatching {
            sb.postgrest.rpc("read_quick_notes", buildJsonObject { put("p_person", id) }).decodeList<JsonObject>().forEach {
                items += TimelineItem(it.s("created_at") ?: "", "note", it.s("body") ?: "")
            }
        }
        return items.sortedByDescending { it.at }
    }

    /** Care tab (prayer, pressure points, private notes). Each read is audited server-side. */
    suspend fun care(id: String): Map<String, List<JsonObject>> = buildMap {
        val args = buildJsonObject { put("p_person", id) }
        for (fn in listOf("read_prayer_requests", "read_pressure_points", "read_private_notes")) {
            put(fn, runCatching { sb.postgrest.rpc(fn, args).decodeList<JsonObject>() }.getOrDefault(emptyList()))
        }
    }

    suspend fun setPick(personId: String, status: String) {
        val me = myId ?: return
        sb.from("daily_picks").update(buildJsonObject { put("status", status) }) {
            filter { eq("pastor_id", me); eq("person_id", personId); eq("pick_date", LocalDate.now().toString()) }
        }
    }

    suspend fun snooze(personId: String, days: Long, reason: String?) {
        val me = myId ?: return
        sb.from("snoozes").upsert(buildJsonObject {
            put("person_id", personId); put("pastor_id", me)
            put("until", LocalDate.now().plusDays(days).toString()); put("reason", reason)
        })
    }

    suspend fun markDone(promiseId: String) {
        sb.from("promises").update(buildJsonObject { put("status", "done"); put("done_on", LocalDate.now().toString()) }) {
            filter { eq("id", promiseId) }
        }
    }

    /** Sunday: who was here (adults). Staff and pastors. */
    suspend fun markAttended(personIds: List<String>, day: LocalDate, asStaff: Boolean) {
        val me = myId ?: return
        sb.from("attendance").upsert(personIds.map {
            buildJsonObject {
                put("person_id", it); put("service_date", day.toString())
                put("source", if (asStaff) "staff" else "pastor"); put("marked_by", me)
            }
        }) { ignoreDuplicates = true }
    }

    suspend fun attendedOn(day: LocalDate): Set<String> =
        sb.from("attendance").select { filter { eq("service_date", day.toString()) } }
            .decodeList<JsonObject>().mapNotNull { it.s("person_id") }.toSet()

    // ── offline-first writes: queue locally, push on next sync ──
    /** Try to log right away (so Today updates); if offline, queue it for the next sync. */
    suspend fun logContact(personId: String, channel: String, direction: String, source: String) {
        val e = PendingContactEntity(UUID.randomUUID().toString(), personId, channel, direction, OffsetDateTime.now().toString(), source)
        val sent = runCatching {
            sb.from("contact_events").upsert(listOf(church.freeway.care.sync.ContactEventRow.from(e))) { ignoreDuplicates = true }
        }.isSuccess
        if (!sent) { app.db.pendingContacts().add(e); SyncScheduler.syncNow(context) }
    }

    suspend fun addNote(personId: String, body: String, source: String) {
        app.db.pendingNotes().add(PendingNoteEntity(UUID.randomUUID().toString(), personId, body.trim(), source,
            OffsetDateTime.now().toString()))
        SyncScheduler.syncNow(context)
    }
}

