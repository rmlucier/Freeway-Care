package church.freeway.care.capture

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.provider.CallLog
import android.provider.ContactsContract
import androidx.core.content.ContextCompat
import church.freeway.care.app
import church.freeway.care.data.PendingCareFlagEntity
import church.freeway.care.data.PendingContactEntity
import church.freeway.care.data.PersonEntity
import church.freeway.care.data.SyncStateEntity
import church.freeway.care.sync.SyncScheduler
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import kotlinx.serialization.json.contentOrNull
import java.time.Instant
import java.util.UUID

/** Shared helpers: resolve who a sender is, and queue a metadata-only contact event. */
object Capture {
    fun granted(ctx: Context, perm: String) = ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED

    suspend fun personForPhone(ctx: Context, phone: String, name: String? = null): PersonEntity? {
        val app = ctx.app
        return PhoneMatch.pick(app.db.people().byPhone(phone), app.supabase.auth.currentUserOrNull()?.id, name)
    }

    /** Sender label from a notification: a number, a contact name (→ its numbers), or a name in the people list. */
    suspend fun personForSender(ctx: Context, label: String): PersonEntity? {
        PhoneMatch.normalize(label)?.let { return personForPhone(ctx, it) }
        if (granted(ctx, Manifest.permission.READ_CONTACTS)) {
            val phones = contactPhones(ctx, label)
            val hits = phones.mapNotNull { personForPhone(ctx, it, label) }.distinctBy { it.id }
            if (hits.size == 1) return hits[0]
        }
        val app = ctx.app
        return PhoneMatch.byName(label, app.db.people().allActive(), app.supabase.auth.currentUserOrNull()?.id)
    }

    private fun contactPhones(ctx: Context, displayName: String): List<String> {
        val out = mutableListOf<String>()
        ctx.contentResolver.query(ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone.NUMBER),
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} = ?", arrayOf(displayName), null)?.use { c ->
            while (c.moveToNext()) PhoneMatch.normalize(c.getString(0))?.let(out::add)
        }
        return out.distinct()
    }

    suspend fun log(ctx: Context, personId: String, channel: String, direction: String, source: String, at: Instant = Instant.now()) {
        ctx.app.db.pendingContacts().add(PendingContactEntity(UUID.randomUUID().toString(), personId, channel, direction, at.toString(), source))
    }

    /** A text sounded like this person needs extra care. Topic only, never the words. */
    suspend fun flagCare(ctx: Context, personId: String, topic: String, at: Instant) {
        ctx.app.db.pendingCareFlags().add(PendingCareFlagEntity(UUID.randomUUID().toString(), personId, topic, at.toString()))
    }

    /** Calls since the last read (first run: last 14 days). Called from the sync worker. */
    suspend fun readCallLog(ctx: Context) {
        if (!granted(ctx, Manifest.permission.READ_CALL_LOG)) return
        val db = ctx.app.db
        val since = db.syncState().get(CALL_CURSOR)?.toLongOrNull() ?: (System.currentTimeMillis() - 14 * 86_400_000L)
        var newest = since
        val rows = mutableListOf<Triple<String, Int, Pair<Long, Long>>>()
        ctx.contentResolver.query(CallLog.Calls.CONTENT_URI,
            arrayOf(CallLog.Calls.NUMBER, CallLog.Calls.TYPE, CallLog.Calls.DATE, CallLog.Calls.DURATION),
            "${CallLog.Calls.DATE} > ?", arrayOf(since.toString()), "${CallLog.Calls.DATE} asc")?.use { c ->
            while (c.moveToNext()) rows += Triple(c.getString(0) ?: "", c.getInt(1), c.getLong(2) to c.getLong(3))
        }
        for ((number, type, dd) in rows) {
            val (date, duration) = dd
            newest = maxOf(newest, date)
            val phone = PhoneMatch.normalize(number) ?: continue
            val p = personForPhone(ctx, phone) ?: continue
            PhoneMatch.callEvents(type, duration).forEachIndexed { i, dir ->
                val at = Instant.ofEpochMilli(date + if (i == 1) duration * 1000 else 0)
                log(ctx, p.id, "call", dir, "call_log", at)
            }
        }
        db.syncState().put(SyncStateEntity(CALL_CURSOR, newest.toString()))
    }

    /** Pastors and staff (by phone or name) aren't logged as contacts, e.g. Elissa in a group chat. Cached 1 hour. */
    suspend fun isStaff(ctx: Context, p: PersonEntity): Boolean {
        val now = System.currentTimeMillis()
        if (staffAt == 0L || now - staffAt > 3_600_000L) {
            staff = runCatching {
                ctx.app.supabase.from("pastors").select().decodeList<kotlinx.serialization.json.JsonObject>().map {
                    (it["phone_e164"] as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull to
                        (it["name"] as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull
                }
            }.getOrElse { return false }
            staffAt = now
        }
        return PhoneMatch.isStaff(p, staff)
    }
    @Volatile private var staff: List<Pair<String?, String?>> = emptyList()
    @Volatile private var staffAt = 0L

    const val CALL_CURSOR = "call_log_cursor"
    fun syncSoon(ctx: Context) = SyncScheduler.syncNow(ctx)
}
