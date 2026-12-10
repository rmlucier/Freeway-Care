package church.freeway.care.capture

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap

/**
 * Inbound texts (SMS and RCS) from the messaging app's notifications: WHO and WHEN only.
 * Message text is never read, stored, or logged (non-negotiable #2). In a group chat the person
 * who sent the newest message gets the log; pastors and staff in the chat (Elissa) are skipped.
 */
class MessageListener : NotificationListenerService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lastLogged = ConcurrentHashMap<String, Long>()

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        if (sbn.packageName !in MESSAGING_APPS) return
        val n = sbn.notification ?: return
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val sender = senderOf(n) ?: return
        val now = System.currentTimeMillis()
        if (!PhoneMatch.shouldLog(lastLogged[sender], now)) return
        lastLogged[sender] = now
        scope.launch {
            val p = runCatching { Capture.personForSender(this@MessageListener, sender) }.getOrNull() ?: return@launch
            if (Capture.isStaff(this@MessageListener, p)) return@launch
            Capture.log(this@MessageListener, p.id, "sms", "in", "notification")
            Capture.syncSoon(this@MessageListener)
        }
    }

    /** Sender of the newest message (one-to-one or group): their tel: uri, else their name, else the title. */
    private fun senderOf(n: Notification): String? {
        val style = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        if (style != null) {
            val person = style.messages.lastOrNull()?.person ?: return null   // null person = the pastor
            return person.uri?.takeIf { it.startsWith("tel:") } ?: person.name?.toString()
        }
        return n.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()
    }

    override fun onDestroy() { scope.cancel(); super.onDestroy() }

    companion object {
        val MESSAGING_APPS = setOf("com.google.android.apps.messaging", "com.samsung.android.messaging")
    }
}
