package church.freeway.care.notify

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import church.freeway.care.MainActivity
import church.freeway.care.app
import church.freeway.care.capture.Capture
import church.freeway.care.data.SyncStateEntity
import church.freeway.care.data.s
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.time.LocalDateTime
import java.util.concurrent.TimeUnit

/** Every 30 min: decide whether one of the few allowed notifications is due. Nothing on rest days. */
class NudgeWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val app = applicationContext.app
        val sb = app.supabase
        val me = sb.auth.currentUserOrNull()?.id ?: return Result.success()
        if (!Capture.granted(applicationContext, Manifest.permission.POST_NOTIFICATIONS) &&
            android.os.Build.VERSION.SDK_INT >= 33) return Result.success()
        return try {
            val role = sb.from("pastors").select { filter { eq("id", me) } }.decodeList<JsonObject>().firstOrNull()?.s("role")
            val resting = role != "staff" && (sb.postgrest.rpc("pastor_resting").decodeAs<JsonPrimitive>()).content == "true"
            if (resting) return Result.success()
            val state = app.db.syncState()
            val now = LocalDateTime.now()
            val today = now.toLocalDate().toString()
            if (role == "children_pastor" || role == "youth_pastor") {
                // Kids/youth pastors: one 7am line with today's families. No vibe check, no person nudges.
                if (NudgeLogic.todayDue(now, state.get("n_today"))) {
                    val n = sb.postgrest.rpc("today_families").decodeList<JsonObject>().size
                    if (n > 0) notify(1, "Today: $n ${if (n == 1) "family" else "families"} to connect with", "ftoday")
                    state.put(SyncStateEntity("n_today", today))
                }
                return Result.success()
            }
            // Monthly vibe check: pastors and staff alike.
            if (NudgeLogic.vibeDue(now, state.get("n_vibe"), state.get("vibe_day")?.toIntOrNull() ?: 1)) {
                val n = sb.postgrest.rpc("vibe_queue").decodeList<JsonObject>().size
                if (n > 0) notify(3, "Vibe check: $n people, about 2 minutes", "vibe")
                state.put(SyncStateEntity("n_vibe", today.take(7)))
            }
            if (role == "staff") return Result.success()

            if (NudgeLogic.todayDue(now, state.get("n_today"))) {
                val rows = sb.postgrest.rpc("get_today").decodeList<JsonObject>()
                NudgeLogic.todayText(rows.mapNotNull { it.s("name")?.substringBefore(' ') })?.let {
                    notify(1, it, "today")
                }
                state.put(SyncStateEntity("n_today", today))
            }
            if (NudgeLogic.checkinDue(now, state.get("n_checkin"))) {
                notify(2, "Who did you talk with today?", "checkin")
                state.put(SyncStateEntity("n_checkin", today))
            }
            if (NudgeLogic.daytime(now)) {
                for (n in sb.postgrest.rpc("my_nudges").decodeList<JsonObject>()) {
                    val pid = n.s("person_id") ?: continue
                    val key = if (n.s("kind") == "promise") NudgeLogic.promiseKey(n.s("ref_id") ?: continue)
                              else NudgeLogic.waitingKey(pid, n.s("since"))
                    if (state.get(key) != null) continue
                    val text = if (n.s("kind") == "promise") "Promise due today: ${n.s("name")}" else "${n.s("name")} replied and is waiting on you"
                    notify(key.hashCode(), text, "person:$pid")
                    state.put(SyncStateEntity(key, today))
                }
            }
            Result.success()
        } catch (e: Exception) {
            Result.retry()
        }
    }

    private fun notify(id: Int, text: String, open: String) {
        val ctx = applicationContext
        val nm = ctx.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Care reminders", NotificationManager.IMPORTANCE_DEFAULT).apply {
                setShowBadge(false)   // no badges with numbers
            })
        }
        val tap = PendingIntent.getActivity(ctx, id, Intent(ctx, MainActivity::class.java)
            .putExtra(MainActivity.EXTRA_OPEN, open).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle("Freeway Care").setContentText(text)
            .setContentIntent(tap).setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)   // names hidden on the lock screen
            .build()
        @Suppress("MissingPermission")
        runCatching { NotificationManagerCompat.from(ctx).notify(id, n) }
    }

    companion object {
        private const val CHANNEL = "care"
        fun schedule(context: Context) {
            val req = PeriodicWorkRequestBuilder<NudgeWorker>(30, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork("nudges", ExistingPeriodicWorkPolicy.KEEP, req)
        }
    }
}
