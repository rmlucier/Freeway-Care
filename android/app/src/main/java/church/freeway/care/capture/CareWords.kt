package church.freeway.care.capture

/**
 * Words in an incoming text that mean someone may need extra care. Runs on the phone with plain word lists, no AI.
 * Takes the text, returns only topics. The caller keeps the topic and lets the text go: never store, send or log it.
 */
object CareWords {
    private const val FAMILY = "(?:mom|mum|mother|mama|dad|father|papa|brother|sister|son|daughter|wife|husband|" +
        "grand(?:ma|pa|mother|father|son|daughter)|gram|granny|nana|papaw|mamaw|aunt|uncle|cousin|nephew|niece|friend|baby|dog|buddy)"
    private const val BODY = "(?:back|neck|arm|leg|foot|ankle|wrist|hand|finger|hip|knee|rib|ribs|nose|collarbone|shoulder|toe|elbow|jaw)"

    private fun rx(vararg p: String) = Regex("\\b(?:${p.joinToString("|")})\\b", RegexOption.IGNORE_CASE)

    private val topics = linkedMapOf(
        "danger" to rx("suicid(?:e|al)", "kill(?:ing)? myself", "end(?:ing)? my life", "end it all", "take my own life",
            "(?:want|wanna|wanted|ready) (?:to )?die", "self[- ]?harm(?:ing|ed)?", "cut(?:ting)? myself", "hurting myself",
            "(?:want|wanna|going|gonna) (?:to )?hurt myself", "better off (?:dead|without me)", "no reason to live",
            "do(?:n't| not) want to (?:be here|live|wake up)(?: anymore)?", "overdosed?", "abus(?:e|ed|ing|ive)", "molest(?:ed|ing)?",
            "raped?", "(?:he|she) (?:hit|hits|choked|beats?) (?:me|the kids)(?! (?:up|with|at|in)\\b)", "afraid (?:of him|of her|to go home)"),
        "death" to rx("died", "dying", "passed away", "death", "funeral", "hospice", "grief", "griev(?:e|ing)", "mourning", "miscarr(?:iage|ied)",
            "stillborn", "lost the baby", "$FAMILY (?:just |has |is |had )?(?:passed|dead)", "lost (?:my|our|his|her) $FAMILY", "obituary", "visitation"),
        "hospital" to rx("hospital(?:ized)?", "emergency room", "urgent care", "ambulance", "icu", "surger(?:y|ies)", "surgeon", "cancer", "chemo(?:therapy)?",
            "tumou?r", "biopsy", "diagnos(?:ed|is)", "heart attack", "stroke", "seizures?", "life support", "ventilator", "blood clot", "pneumonia"),
        "hurt" to rx("hurt", "hurts", "hurting", "pain", "painful", "injur(?:y|ies|ed)", "accident", "car wreck", "wrecked (?:my|the|his|her) \\w+", "concussion", "stitches",
            "(?:broke|broken|fractured|sprained|tore) (?:my |his |her |a |an )?$BODY",
            "(?:threw|thrown) (?:my |his |her )?back out", "(?:i'm|im|i am|been|got|getting|really|very|so|pretty|kids are|all) sick(?! of)", "the flu", "covid"),
        "hard_time" to rx("depress(?:ed|ion)", "anxiety", "panic attacks?", "overwhelmed", "hopeless", "falling apart", "breaking down",
            "(?:can't|cant|cannot) (?:do|take) (?:this|it) (?:anymore|any more)", "rough (?:time|day|week|month|year)", "hard (?:time|day|week|month|year)",
            "struggling", "relapsed?", "rehab", "divorc(?:e|ed|ing)", "separated", "left me", "cheat(?:ed|ing) on", "laid off",
            "(?:got|getting|was|been|were) fired(?! up)", "lost (?:my|his|her) (?:job|house|home)", "evict(?:ed|ion)", "homeless", "arrested", "in jail", "scared", "lonely"),
        "prayer" to rx("pray for", "prayers? (?:please|for|needed|request|requests)", "please pray", "need(?:s|ing)? prayers?", "could use (?:some |your )?prayers?", "keep (?:me|us|him|her|them) in (?:your|ur) prayers"),
    )
    // The ER, written in capitals only ("er" is also a filler word).
    private val er = Regex("\\bER\\b")

    /** Everyday phrases that use these words and mean nothing. Cut out before matching. */
    private val harmless = listOf(
        rx("(?:phone|battery|car|truck|van|engine|laptop|computer|tablet|mower|internet|wifi|it|tv) (?:just |has |is |had )?(?:died|dying|dead)"),
        rx("(?:died|dying|dead) (?:laughing|of laughter)", "dying to", "sick of", "death and taxes", "to death", "sick and tired"),
        rx("(?:won't|wont|doesn't|doesnt|can't|cant|wouldn't|wouldnt|didn't|didnt|never) hurt(?:s)?", "no pain", "pain in the (?:butt|neck|ass|rear)", "hurt(?:s)? to ask",
            "(?:jesus|christ|he)(?:'s)? (?:death|died) for", "(?:jesus|christ)(?:'s)? (?:death|died)", "died for (?:us|me|our|my|your)", "pray(?:ing)? for (?:you|u|ya)",
            "by accident", "no accident", "(?:not|don't be|dont be) scared", "separated (?:the|them|it|into)", "stroke of"),
    )

    /** "Loved “…”", "👍 to “…”": a reaction quotes the pastor's own words back. */
    private val reaction = Regex("^\\s*(?:(?:Liked|Loved|Disliked|Laughed at|Emphasi[sz]ed|Questioned)\\s+[\"“]|(?:Reacted\\s+)?\\S+\\s+to\\s+[\"“])", RegexOption.IGNORE_CASE)

    fun topics(text: CharSequence?): Set<String> {
        if (text.isNullOrBlank() || reaction.containsMatchIn(text)) return emptySet()
        val clean = harmless.fold(text.toString().replace('’', '\'')) { t, r -> r.replace(t, " . ") }
        return topics.filterValues { it.containsMatchIn(clean) }.keys + if (er.containsMatchIn(clean)) setOf("hospital") else emptySet()
    }
}
