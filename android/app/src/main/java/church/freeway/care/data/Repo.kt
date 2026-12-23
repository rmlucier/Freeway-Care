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

data class TimelineItem(val at: String, val kind: String, val text: String, val contactId: String? = null, val mine: Boolean = false)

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
                    items += TimelineItem(it.s("occurred_at") ?: "", "contact", "${it.s("channel")?.replace('_', ' ')} · $dir",
                        contactId = it.s("id"), mine = it.s("pastor_id") == myId)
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
        runCatching {
            sb.from("care_tasks").select { filter { eq("person_id", id); eq("status", "done") } }.decodeList<JsonObject>().forEach {
                items += TimelineItem(it.s("done_on") ?: it.s("created_at") ?: "", "care", it.s("title") ?: "care from the church")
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

    // ── Prayer (sensitive: every read is audited server-side; only the author can change a request) ──
    data class Prayer(val row: JsonObject, val personName: String)

    /** All prayer requests I wrote or that were shared with me, with the person's name. */
    suspend fun prayers(): List<Prayer> {
        val rows = sb.postgrest.rpc("read_prayer_requests").decodeList<JsonObject>()
        val names = names(rows.mapNotNull { it.s("person_id") }.toSet())
        return rows.map { Prayer(it, names[it.s("person_id")] ?: "") }
    }

    suspend fun prayerCheckedIn(id: String, cadence: String?) {
        val next = CareLogic.nextCheckBack(cadence, LocalDate.now())
        sb.from("prayer_requests").update(buildJsonObject { put("check_back_on", next.toString()) }) {
            filter { eq("id", id); eq("author_pastor", myId ?: "") }
        }
    }

    suspend fun prayerAnswered(id: String, howGodProvided: String, testimonyOk: Boolean) {
        sb.from("prayer_requests").update(buildJsonObject {
            put("status", "answered"); put("answered_on", LocalDate.now().toString())
            put("how_god_provided", howGodProvided.trim().ifBlank { null }); put("testimony_ok", testimonyOk)
        }) { filter { eq("id", id); eq("author_pastor", myId ?: "") } }
    }

    // ── Promises (shared tier) ──
    data class Promise(val row: JsonObject, val personName: String)

    /** My open promises, soonest due first (undated last). */
    suspend fun myOpenPromises(): List<Promise> {
        val me = myId ?: return emptyList()
        val rows = sb.from("promises").select {
            filter { eq("author_pastor", me); eq("status", "open") }
            order("due_on", Order.ASCENDING, nullsFirst = false)
        }.decodeList<JsonObject>()
        val names = names(rows.mapNotNull { it.s("person_id") }.toSet())
        return rows.map { Promise(it, names[it.s("person_id")] ?: "") }
    }

    suspend fun dropPromise(promiseId: String) {
        sb.from("promises").update(buildJsonObject { put("status", "dropped") }) { filter { eq("id", promiseId) } }
    }

    private suspend fun names(ids: Set<String>): Map<String, String> {
        if (ids.isEmpty()) return emptyMap()
        return sb.from("people").select(io.github.jan.supabase.postgrest.query.Columns.list("id", "first_name", "nickname", "last_name")) {
            filter { isIn("id", ids.toList()) }
        }.decodeList<JsonObject>().associate { p ->
            (p.s("id") ?: "") to listOfNotNull(p.s("nickname") ?: p.s("first_name"), p.s("last_name")).joinToString(" ")
        }
    }

    // ── offline-first writes: queue locally, push on next sync ──
    /** Try to log right away (so Today updates); if offline, queue it for the next sync. */
    /** Returns the log's id so a mistaken tap can be undone. */
    suspend fun logContact(personId: String, channel: String, direction: String, source: String): String {
        val e = PendingContactEntity(UUID.randomUUID().toString(), personId, channel, direction, OffsetDateTime.now().toString(), source)
        val sent = runCatching {
            sb.from("contact_events").upsert(listOf(church.freeway.care.sync.ContactEventRow.from(e))) { ignoreDuplicates = true }
        }.isSuccess
        if (!sent) { app.db.pendingContacts().add(e); SyncScheduler.syncNow(context) }
        return e.localId
    }

    /** I've taken care of what the text was about: off the top of Today. */
    suspend fun clearCareFlags(personId: String) {
        sb.postgrest.rpc("clear_care_flags", buildJsonObject { put("p_person", personId) })
    }

    /** Remove one of my contact logs (audited on the server). Also drops it if it hasn't synced yet. */
    suspend fun removeContact(id: String) {
        app.db.pendingContacts().remove(listOf(id))
        sb.postgrest.rpc("remove_contact", buildJsonObject { put("p_id", id) })
    }

    suspend fun editContactChannel(id: String, channel: String) {
        sb.postgrest.rpc("edit_contact", buildJsonObject { put("p_id", id); put("p_channel", channel) })
    }

    /** Path stage is a plain fact on people (RLS: pastoral only); the people audit trigger and path_stage_changes log it. */
    suspend fun setPathStage(personId: String, stage: String?) {
        sb.from("people").update(buildJsonObject { put("path_stage", stage) }) { filter { eq("id", personId) } }
    }

    /** Admin: not a Freeway person (gave once, another church…). Hidden for good; undo with triage_person 'undo'. */
    suspend fun markNotOurs(personId: String, reason: String, note: String?) {
        sb.postgrest.rpc("mark_not_ours", buildJsonObject { put("p_person", personId); put("p_reason", reason); put("p_note", note) })
    }

    /** The swipe deck: everyone who could be on my list and isn't decided yet. Each row carries the counts. */
    suspend fun myListDeck(limit: Int): List<JsonObject> =
        sb.postgrest.rpc("my_list_deck", buildJsonObject { put("p_limit", limit) }).decodeList()

    /** on, off, archive, kid, woman, or undo (puts back exactly what the last choice changed). */
    suspend fun sortMyList(personId: String, choice: String) {
        sb.postgrest.rpc("sort_my_list", buildJsonObject { put("p_person", personId); put("p_choice", choice) })
        SyncScheduler.syncNow(context)
    }

    suspend fun setAttendPattern(personId: String, pattern: String?) {
        sb.postgrest.rpc("set_attend_pattern", buildJsonObject { put("p_person", personId); put("p_pattern", pattern) })
    }

    suspend fun addNote(personId: String, body: String, source: String) {
        app.db.pendingNotes().add(PendingNoteEntity(UUID.randomUUID().toString(), personId, body.trim(), source,
            OffsetDateTime.now().toString()))
        SyncScheduler.syncNow(context)
    }
}

