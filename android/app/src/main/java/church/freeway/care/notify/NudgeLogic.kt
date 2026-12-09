package church.freeway.care.notify

import java.time.DayOfWeek
import java.time.LocalDateTime

/** When the few notifications fire (§9 "few, on purpose"). Pure, unit-tested. */
object NudgeLogic {
    /** 7:00 "Today: …" once a day (caught up to 10:59 if the phone was asleep). */
    fun todayDue(now: LocalDateTime, lastSentDate: String?): Boolean =
        now.hour in 7..10 && lastSentDate != now.toLocalDate().toString()

    /** Sunday 1:00 pm check-in, once (caught up until 5:59 pm). */
    fun checkinDue(now: LocalDateTime, lastSentDate: String?): Boolean =
        now.dayOfWeek == DayOfWeek.SUNDAY && now.hour in 13..17 && lastSentDate != now.toLocalDate().toString()

    /** Waiting/promise nudges: daytime only, once per key. */
    fun daytime(now: LocalDateTime) = now.hour in 8..20

    fun waitingKey(personId: String, since: String?) = "n_waiting:$personId:${since?.take(19)}"
    fun promiseKey(promiseId: String) = "n_promise:$promiseId"

    /** Monthly vibe check (§8c): from the chosen day of the month (default 1st), 10:00–16:59, once a month. */
    fun vibeDue(now: LocalDateTime, lastSentMonth: String?, day: Int = 1): Boolean =
        now.dayOfMonth >= day.coerceIn(1, 28) && now.hour in 10..16 && now.dayOfWeek != DayOfWeek.SUNDAY &&
            lastSentMonth != now.toLocalDate().toString().take(7)

    fun todayText(names: List<String>): String? = when {
        names.isEmpty() -> null
        names.size <= 4 -> "Today: ${names.joinToString(", ")}"
        else -> "Today: ${names.take(3).joinToString(", ")} and ${names.size - 3} more"
    }
}
