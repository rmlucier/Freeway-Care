package church.freeway.care.send

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.telephony.SmsManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import church.freeway.care.MainActivity
import church.freeway.care.data.BatchRepo
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.random.Random

/**
 * Sends one approved batch, one text at a time, after the pastor pressed Send and confirmed.
 * The server decides what goes next (claim_next_draft): quiet hours, throttle, household spacing,
 * and once-only. This loop only adds the randomized 30–60s gap and does the actual SMS send.
 */
class BatchSendService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val batchId = intent?.getStringExtra(EXTRA_BATCH) ?: return START_NOT_STICKY.also { stopSelf() }
        ServiceCompat.startForeground(this, NOTIF_ID, notification("Starting…"),
            if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0)
        if (job?.isActive != true) job = scope.launch { run(batchId) }
        return START_NOT_STICKY   // never auto-restart a send loop; the pastor resumes from the app
    }

    private suspend fun run(batchId: String) {
        val repo = BatchRepo(this)
        var failures = 0
        progress.value = Progress(batchId, running = true)
        try {
            while (true) {
                val step = runCatching { repo.claim(batchId) }.getOrNull()
                if (step == null) {
                    if (++failures >= 5) { update("Stopped: no connection. Resume from the app."); return }
                    delay(15_000L * failures); continue
                }
                failures = 0
                when (step.state) {
                    "send" -> {
                        val id = step.draftId!!
                        val outcome = when {
                            step.phones.size == 1 -> if (sendSms(step.phones[0], step.body ?: "")) "sent" else "failed"
                            else -> "manual"     // group thread: Android can't send a group text for us
                        }
                        runCatching { repo.finish(id, outcome, if (outcome == "failed") "SMS not sent" else null) }
                        progress.value = progress.value.copy(sent = progress.value.sent + if (outcome == "sent") 1 else 0)
                        update("Sent to ${step.names.joinToString(" & ")}")
                        delay(Random.nextLong(30_000, 60_001))
                    }
                    "wait" -> { update("Waiting…"); delay(step.waitSeconds.coerceAtLeast(5) * 1000L) }
                    "quiet" -> { update("Paused for quiet hours (8am–9pm). Resume tomorrow."); return }
                    "done" -> { update("Batch sent."); return }
                    else -> { update("Stopped."); return }
                }
            }
        } finally {
            progress.value = progress.value.copy(running = false)
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_DETACH)
            stopSelf()
        }
    }

    /** Send one SMS and wait for the radio's result for every part (60s max). */
    private suspend fun sendSms(phone: String, body: String): Boolean {
        if (church.freeway.care.data.PracticeMode.on.value) return false   // practice mode never sends a real text
        val sms = if (Build.VERSION.SDK_INT >= 31) getSystemService(SmsManager::class.java) else @Suppress("DEPRECATION") SmsManager.getDefault()
        val parts = sms.divideMessage(body)
        val action = "church.freeway.care.SMS_SENT.${System.nanoTime()}"
        val results = CompletableDeferred<Boolean>()
        var remaining = parts.size
        var ok = true
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                if (resultCode != android.app.Activity.RESULT_OK) ok = false
                if (--remaining <= 0) results.complete(ok)
            }
        }
        ContextCompat.registerReceiver(this, receiver, IntentFilter(action), ContextCompat.RECEIVER_NOT_EXPORTED)
        return try {
            val sent = ArrayList((0 until parts.size).map { n ->
                PendingIntent.getBroadcast(this, n, Intent(action).setPackage(packageName), PendingIntent.FLAG_IMMUTABLE)
            })
            sms.sendMultipartTextMessage(phone, null, parts, sent, null)
            withTimeoutOrNull(60_000) { results.await() } ?: false
        } catch (e: Exception) {
            false
        } finally {
            runCatching { unregisterReceiver(receiver) }
        }
    }

    private fun update(text: String) {
        progress.value = progress.value.copy(message = text)
        getSystemService(NotificationManager::class.java).notify(NOTIF_ID, notification(text))
    }

    private fun notification(text: String): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Batch sending", NotificationManager.IMPORTANCE_LOW))
        }
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle("Sending batch")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    override fun onDestroy() { scope.cancel(); super.onDestroy() }

    data class Progress(val batchId: String? = null, val running: Boolean = false, val sent: Int = 0, val message: String = "")

    companion object {
        const val EXTRA_BATCH = "batch"
        private const val CHANNEL = "batch_send"
        private const val NOTIF_ID = 4101
        val progress = MutableStateFlow(Progress())

        fun start(context: Context, batchId: String) {
            ContextCompat.startForegroundService(context, Intent(context, BatchSendService::class.java).putExtra(EXTRA_BATCH, batchId))
        }
    }
}
