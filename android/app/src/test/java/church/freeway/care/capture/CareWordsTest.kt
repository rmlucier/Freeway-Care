package church.freeway.care.capture

import org.junit.Assert.assertEquals
import org.junit.Test

class CareWordsTest {
    private fun check(topic: String?, vararg texts: String) = texts.forEach {
        assertEquals(it, listOfNotNull(topic).toSet(), CareWords.topics(it))
    }

    @Test fun hurtOrSick() = check("hurt", "I hurt my back at work", "Been in a lot of pain", "I'm sick, won't make it", "He broke his arm",
        "threw my back out again", "We had a car accident", "My knee hurts", "I’m sick today")

    @Test fun hospital() = check("hospital", "Dad is in the hospital", "At the ER with Sam", "surgery is Tuesday", "They found cancer", "HOSPITAL")

    @Test fun death() = check("death", "My grandma passed last night", "My uncle died", "she passed away", "funeral is Friday", "We lost our baby", "I lost my dad")

    @Test fun hardTime() = check("hard_time", "I've been really depressed", "I can't do this anymore", "Got laid off today", "She wants a divorce",
        "Rough week honestly")

    @Test fun prayer() = check("prayer", "Can you pray for my sister", "Prayers please", "please pray")

    @Test fun danger() = check("danger", "I want to die", "thinking about suicide", "I don't want to be here anymore", "I don’t want to live", "he hit me")

    @Test fun severalTopics() =
        assertEquals(setOf("hospital", "prayer"), CareWords.topics("Mom is in the hospital, please pray"))

    @Test fun everydayTextsStayQuiet() = check(null, "Sounds good, see you Sunday", "My phone died", "car battery is dead", "that's a sick truck",
        "I'm so sick of snow", "dying laughing", "It wouldn't hurt to ask", "He's a pain in the neck", "er I mean Tuesday", "painting the lobby",
        "Fired up for Sunday!", "She passed her test", "lost my keys", "", "👍", "I got fired up",
        "He hit me up about Sunday", "Jesus died for us", "I pray for you every day", "I'm on the hospitality team")

    @Test fun reactionsQuoteThePastorNotThem() = check(null, "Loved “Sorry to hear about the hospital”", "Liked \"praying for your pain\"",
        "👍 to “How is the pain today?”", "Reacted ❤️ to “sorry he died”")
}
