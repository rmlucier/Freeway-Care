package church.freeway.care.data

import java.time.LocalDate

/** Pure rules for the Prayer and Promises screens (unit-tested). */
object CareLogic {
    /** After "Checked in": next check-back by cadence. A one-time request gets one more week. */
    fun nextCheckBack(cadence: String?, today: LocalDate): LocalDate = when (cadence) {
        "monthly" -> today.plusMonths(1)
        else -> today.plusWeeks(1)
    }

    /** Open prayer, soonest check-back first; no date last. Answered: most recent first. */
    fun sortOpen(rows: List<Pair<String?, String>>): List<Pair<String?, String>> =
        rows.sortedWith(compareBy<Pair<String?, String>> { it.first == null }.thenBy { it.first ?: "" })

    fun isOpenPrayer(status: String?) = status == "open" || status == "ongoing"

    /** "overdue" / "today" / "" for a due or check-back date. */
    fun dueLabel(date: String?, today: LocalDate): String {
        val d = date?.let { runCatching { LocalDate.parse(it.take(10)) }.getOrNull() } ?: return ""
        return when {
            d.isBefore(today) -> "overdue"
            d == today -> "today"
            else -> ""
        }
    }
}
