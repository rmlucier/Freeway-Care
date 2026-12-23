package church.freeway.care.data

import android.content.Context
import church.freeway.care.app
import church.freeway.care.capture.PhoneMatch
import church.freeway.care.sync.SyncScheduler
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.time.LocalDate
import java.time.format.DateTimeFormatter

/**
 * Inline edits on the profile card. Basics go straight to `people` (RLS: pastors; audited by trigger). A value the
 * pastor sets survives PCO sync: PCO only overwrites a field it changed itself, and then files a conflict (§pco).
 */
class ProfileEdit(private val ctx: Context) {
    private val sb get() = ctx.app.supabase

    /** Set one basic field. Returns the error to show, or null. Phone and birthday are checked first. */
    suspend fun setBasic(id: String, field: String, raw: String): String? {
        val v = raw.trim().ifEmpty { null }
        val value: String? = when (field) {
            "phone_e164" -> v?.let { PhoneMatch.normalize(it) ?: return "That doesn't look like a phone number." }
            "birthdate" -> v?.let { parseDate(it) ?: return "Use a date like 3/14/1980." }
            "email" -> v?.let { if ('@' in it) it.lowercase() else return "That doesn't look like an email." }
            "nickname", "first_name", "last_name" -> v
            else -> return "Can't edit $field here."
        }
        if ((field == "first_name") && value == null) return "First name can't be empty."
        sb.from("people").update(buildJsonObject { put(field, value) }) { filter { eq("id", id) } }
        SyncScheduler.syncNow(ctx)   // a new phone starts matching texts and calls once the phone copy updates
        return null
    }

    /** "He's like 4": a guess for a child with no birthday on file (0–17). Null clears it. The database refuses to replace a real one. */
    suspend fun setRoughAge(id: String, age: Int?) {
        sb.postgrest.rpc("set_rough_age", buildJsonObject { put("p_person", id); put("p_age", age) })
        SyncScheduler.syncNow(ctx)
    }

    /** A kid, age unknown: off the pastor's list and never texted. No birthday or age needed. */
    suspend fun setUnder16(id: String) {
        sb.postgrest.rpc("set_under_16", buildJsonObject { put("p_person", id) })
        SyncScheduler.syncNow(ctx)
    }

    suspend fun household(householdId: String, except: String): List<JsonObject> =
        sb.from("people").select(io.github.jan.supabase.postgrest.query.Columns.list("id", "first_name", "nickname", "last_name", "birthdate")) {
            filter { eq("household_id", householdId); neq("id", except) }
        }.decodeList()

    suspend fun recordConsent(id: String) {
        sb.from("people").update(buildJsonObject {
            put("notes_consent", true); put("notes_consent_at", java.time.Instant.now().toString())
            put("notes_consent_by", sb.auth.currentUserOrNull()?.id)
        }) { filter { eq("id", id) } }
    }

    /** Add or change one row of a profile table (Family, Work, …). Blank values are stored as null. */
    suspend fun saveRow(table: String, personId: String, rowId: String?, values: Map<String, String>) {
        val body = buildJsonObject {
            for ((k, raw) in values) {
                val v = raw.trim().ifEmpty { null }
                if (k.endsWith("date") || k == "anniversary") put(k, v?.let { parseDate(it) }) else put(k, v)
            }
            if (rowId == null) put("person_id", personId)
        }
        if (rowId == null) sb.from(table).insert(body) else sb.from(table).update(body) { filter { eq("id", rowId) } }
    }

    suspend fun deleteRow(table: String, rowId: String) { sb.from(table).delete { filter { eq("id", rowId) } } }

    companion object {
        private val US = DateTimeFormatter.ofPattern("M/d/yyyy")

        /** "3/14/1980", "1980-03-14" → "1980-03-14". Null if it isn't a date. */
        fun parseDate(s: String): String? {
            val t = s.trim()
            return runCatching { LocalDate.parse(t).toString() }.getOrNull()
                ?: runCatching { LocalDate.parse(t.replace('-', '/'), US).toString() }.getOrNull()
        }

        /** The guessed age, or null when the birthday is real or missing. A guess is stored in both columns. */
        fun roughAge(birthdate: String?, estimate: String?, today: LocalDate = LocalDate.now()): Int? {
            if (birthdate == null || birthdate.take(10) != estimate?.take(10)) return null
            return runCatching { java.time.Period.between(LocalDate.parse(birthdate.take(10)), today).years }.getOrNull()
        }

        /** "1980-03-14" → "3/14/1980" for display. */
        fun showDate(iso: String?): String? = iso?.take(10)?.let { runCatching { LocalDate.parse(it).format(US) }.getOrNull() ?: it }
    }
}

