package church.freeway.care.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MusePromptTest {
    @Test fun fullListHasNamesAndRulesOnly() {
        val t = MusePrompt.full(listOf("Dave Demo", "Tina Testcase"))
        assertTrue(t.contains("(2)"))
        assertTrue(t.endsWith("Dave Demo\nTina Testcase"))
        assertTrue(t.contains("add_signal"))
        assertTrue(t.contains("Never send post text"))
        assertFalse(t.contains("+1"))
    }

    @Test fun addListIsShort() {
        assertEquals("Add these people to the Freeway Church list I gave you before. Same rules as before.\n\nNew people:\nDana Demo",
            MusePrompt.add(listOf("Dana Demo")))
    }

    @Test fun checkinDue() {
        val day = 86_400_000L
        assertFalse(MusePrompt.due("off", 3, null, 100 * day))
        assertFalse(MusePrompt.due("weekly", 0, null, 100 * day))
        assertTrue(MusePrompt.due("weekly", 2, null, 100 * day))
        assertFalse(MusePrompt.due("weekly", 2, 95 * day, 100 * day))
        assertTrue(MusePrompt.due("weekly", 2, 93 * day, 100 * day))
        assertFalse(MusePrompt.due("monthly", 2, 80 * day, 100 * day))
    }
}
