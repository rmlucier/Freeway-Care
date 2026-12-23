package church.freeway.care.sync

import android.content.Context
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import church.freeway.care.app
import church.freeway.care.data.SyncStateEntity
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Push queued contact events, then pull people changed since the last cursor. Runs as the signed-in pastor, so RLS applies. */
class SyncWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val app = applicationContext.app
        val supabase = app.supabase
        if (supabase.auth.currentSessionOrNull() == null) return Result.success()
        val db = app.db
        return try {
            runCatching { church.freeway.care.capture.Capture.readCallLog(applicationContext) }
            for (batch in SyncLogic.batches(db.pendingContacts().all())) {
                supabase.from("contact_events").upsert(batch.map(ContactEventRow::from)) { ignoreDuplicates = true }
                db.pendingContacts().remove(batch.map { it.localId })
            }
            for (batch in SyncLogic.batches(db.pendingNotes().all())) {
                supabase.from("quick_notes").upsert(batch.map(NoteRow::from)) { ignoreDuplicates = true }
                db.pendingNotes().remove(batch.map { it.localId })
            }
            for (f in db.pendingCareFlags().all()) {
                supabase.postgrest.rpc("add_care_flag", buildJsonObject {
                    put("p_id", f.localId); put("p_person", f.personId); put("p_topic", f.topic); put("p_at", f.occurredAt)
                })
                db.pendingCareFlags().remove(f.localId)
            }
            var cursor = db.syncState().get(CURSOR) ?: SyncLogic.EPOCH
            do {
                val page = supabase.from("people").select(Columns.raw(PersonRow.COLUMNS)) {
                    filter { gt("updated_at", cursor) }
                    order("updated_at", Order.ASCENDING)
                    limit(SyncLogic.PAGE.toLong())
                }.decodeList<PersonRow>()
                db.people().upsertAll(page.map { it.toEntity() })
                cursor = SyncLogic.nextCursor(cursor, page)
                db.syncState().put(SyncStateEntity(CURSOR, cursor))
            } while (SyncLogic.hasMore(page))
            Result.success()
        } catch (e: Exception) {
            Log.w("SyncWorker", "sync failed: ${e.javaClass.simpleName}")   // never log row contents
            if (runAttemptCount < 5) Result.retry() else Result.failure()
        }
    }

    companion object { const val CURSOR = "people_cursor" }
}
