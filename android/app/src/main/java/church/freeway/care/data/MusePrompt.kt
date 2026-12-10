package church.freeway.care.data

/**
 * Text the admin pastes into Muse (Meta) so it watches only church people among the pastor's Facebook/Instagram
 * friends. Names only (§7): no phones, emails, ages, ratings or notes. Pure, unit-tested.
 */
object MusePrompt {
    const val TYPES = "baby, engagement, wedding, hospital, surgery, death_in_family, move, new_job, job_loss, " +
        "graduation, retirement, baptism, salvation, other"

    private const val RULES = """For each person on this list who is also my friend or someone I follow on Facebook or Instagram, watch their posts for life events.
When you see one, send it to my Freeway Care connector with add_signal:
- name: their name exactly as on this list
- event_type: one of $TYPES
- event_date: when it happened, if the post says
- source_url: the link to the post
- photo_url: optional, one photo from that post
Only people on this list. Never send post text, comments or messages. Skip anyone you aren't sure is the same person."""

    fun full(names: List<String>): String =
        "These are the people in my church, Freeway Church (${names.size}).\n\n$RULES\n\nPeople:\n" + names.joinToString("\n")

    fun add(names: List<String>): String =
        "Add these people to the Freeway Church list I gave you before. Same rules as before.\n\nNew people:\n" +
            names.joinToString("\n")

    /** Check-in cadence in days, from the Setup choice ("off", "weekly", "monthly"). */
    fun cadenceDays(choice: String?): Int? = when (choice) { "weekly" -> 7; "monthly" -> 30; else -> null }

    /** Due when a cadence is set, someone new is waiting, and the last copy (or snooze) is older than the cadence. */
    fun due(choice: String?, newCount: Int, lastMillis: Long?, nowMillis: Long): Boolean {
        val days = cadenceDays(choice) ?: return false
        if (newCount == 0) return false
        return lastMillis == null || nowMillis - lastMillis >= days * 86_400_000L
    }
}
