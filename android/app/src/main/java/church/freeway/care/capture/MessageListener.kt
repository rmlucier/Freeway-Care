package church.freeway.care.capture

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap

/**
 * Inbound texts (SMS and RCS) from the messaging app's notifications: who, when, and whether the text has a word that
 * means someone needs extra care (CareWords). The check runs in memory here; only its topic goes further. Message text
 * is never stored, sent, or logged (non-negotiable #3). In a group chat the person who sent the newest message gets the
 * log; pastors and staff in the chat (Elissa) are skipped.
 */
class MessageListener : NotificationListenerService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lastLogged = ConcurrentHashMap<String, Long>()
    private val lastChecked = ConcurrentHashMap<String, Long>()   // per chat: newest message already checked

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        if (sbn.packageName !in MESSAGING_APPS) return
        val n = sbn.notification ?: return
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        checkForCare(sbn.key, n)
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

    /**
     * Every message, not one per 10 minutes: the hard news is often the third text. A notification repeats the chat's
     * unread messages, so each is checked once by its time.
     */
    private fun checkForCare(chat: String, n: Notification) {
        val style = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        val seen = lastChecked[chat] ?: 0L
        // (sender, when, topics): the text stops here.
        val found = if (style != null) style.messages.filter { it.timestamp > seen }.mapNotNull { m ->
            senderOf(m.person)?.let { Triple(it, m.timestamp, CareWords.topics(m.text)) }
        } else listOfNotNull(n.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.let {
            Triple(it, n.`when`.takeIf { t -> t > 0 } ?: System.currentTimeMillis(), CareWords.topics(n.extras?.getCharSequence(Notification.EXTRA_TEXT)))
        })
        style?.messages?.maxOfOrNull { it.timestamp }?.let { lastChecked[chat] = maxOf(seen, it) }
        val hits = found.filter { it.third.isNotEmpty() }.ifEmpty { return }
        scope.launch {
            for ((sender, at, topics) in hits) {
                val p = runCatching { Capture.personForSender(this@MessageListener, sender) }.getOrNull() ?: continue
                if (Capture.isStaff(this@MessageListener, p)) continue
                topics.forEach { Capture.flagCare(this@MessageListener, p.id, it, Instant.ofEpochMilli(at)) }
            }
            Capture.syncSoon(this@MessageListener)
        }
    }

    /** Sender of the newest message (one-to-one or group): their tel: uri, else their name, else the title. */
    private fun senderOf(n: Notification): String? {
        val style = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        if (style != null) {
            return senderOf(style.messages.lastOrNull()?.person)
        }
        return n.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()
    }

    private fun senderOf(person: Person?): String? =   // null person = the pastor
        person?.let { p -> p.uri?.takeIf { it.startsWith("tel:") } ?: p.name?.toString() }

    override fun onDestroy() { scope.cancel(); super.onDestroy() }

    companion object {
        val MESSAGING_APPS = setOf("com.google.android.apps.messaging", "com.samsung.android.messaging")
    }
}
