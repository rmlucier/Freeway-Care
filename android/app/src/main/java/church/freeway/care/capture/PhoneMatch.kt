package church.freeway.care.capture

import church.freeway.care.data.PersonEntity

/** Pure matching rules for background capture (unit-tested). Never sees message text. */
object PhoneMatch {
    /** US-centric E.164: "(517) 555-0101" → "+15175550101". Null if it isn't a phone number. */
    fun normalize(raw: String?): String? {
        if (raw == null) return null
        val s = raw.removePrefix("tel:").trim()
        if (s.any { it.isLetter() }) return null
        val digits = s.filter { it.isDigit() }
        return when {
            s.startsWith("+") && digits.length in 8..15 -> "+$digits"
            digits.length == 10 -> "+1$digits"
            digits.length == 11 && digits.startsWith("1") -> "+$digits"
            else -> null
        }
    }

    /**
     * Families share phones. One match → that person. Several → the one the sender's name points to
     * (so a wife texting from the family phone is logged to her, not her husband); no name → the one
     * assigned to me; still several (or none) → nobody, rather than guess.
     */
    fun pick(matches: List<PersonEntity>, me: String?, name: String? = null): PersonEntity? {
        val live = matches.filter { it.status !in setOf("moved", "left", "deceased") }
        if (live.size == 1) return live[0]
        named(name, live)?.let { return it }
        val mine = live.filter { it.assignedPastor != null && it.assignedPastor == me }
        return mine.singleOrNull()
    }

    private fun named(name: String?, people: List<PersonEntity>): PersonEntity? {
        val n = name?.trim()?.lowercase()?.takeIf { it.isNotEmpty() && normalize(it) == null } ?: return null
        val full = people.filter { p ->
            n == listOfNotNull(p.firstName, p.lastName).joinToString(" ").lowercase() ||
                (p.nickname != null && n == listOfNotNull(p.nickname, p.lastName).joinToString(" ").lowercase())
        }
        if (full.size == 1) return full[0]
        val first = n.substringBefore(' ')
        return people.filter { it.firstName.lowercase() == first || it.nickname?.lowercase() == first }.singleOrNull()
    }

    /** Name from a notification ("Dave Demo", "Dave") against the people list; exact, case-insensitive. */
    fun byName(name: String?, people: List<PersonEntity>, me: String?): PersonEntity? {
        val n = name?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        val full = people.filter { p ->
            n == listOfNotNull(p.firstName, p.lastName).joinToString(" ").lowercase() ||
                (p.nickname != null && n == listOfNotNull(p.nickname, p.lastName).joinToString(" ").lowercase())
        }
        if (full.isNotEmpty()) return pick(full, me)
        return pick(people.filter { it.firstName.lowercase() == n || it.nickname?.lowercase() == n }, me)
    }

    /** A person who is also a pastor/staff member (same phone, or same full name). */
    fun isStaff(p: PersonEntity, staff: List<Pair<String?, String?>>): Boolean {
        val full = listOfNotNull(p.firstName, p.lastName).joinToString(" ").lowercase()
        val nick = p.nickname?.let { listOfNotNull(it, p.lastName).joinToString(" ").lowercase() }
        return staff.any { (phone, name) ->
            (phone != null && phone == p.phoneE164) ||
                (name != null && name.trim().lowercase().let { it == full || it == nick })
        }
    }

    /** One inbound per sender per 10 minutes: a conversation updates its notification many times. */
    fun shouldLog(lastLoggedAt: Long?, now: Long): Boolean = lastLoggedAt == null || now - lastLoggedAt >= 10 * 60_000L

    /** Call log row → contact events. Answered calls count both ways so they clear "waiting". */
    fun callEvents(type: Int, durationSec: Long): List<String> = when (type) {
        android.provider.CallLog.Calls.OUTGOING_TYPE -> listOf("out")
        android.provider.CallLog.Calls.INCOMING_TYPE -> if (durationSec > 0) listOf("in", "out") else listOf("in")
        android.provider.CallLog.Calls.MISSED_TYPE -> listOf("in")
        else -> emptyList()   // rejected, blocked, voicemail
    }
}
