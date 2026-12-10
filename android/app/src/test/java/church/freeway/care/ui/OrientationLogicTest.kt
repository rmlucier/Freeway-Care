package church.freeway.care.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrientationLogicTest {
    @Test fun pastedTextsSplitOnBlankLines() {
        val s = splitSamples("Hey Dave, praying for you today!\n\nHi Sue, how did the appointment go?\n \nok\n\nMorning Tom, coffee Thursday?")
        assertEquals(3, s.size)   // "ok" is too short to be a sample
    }
    @Test fun previewUsesTheirGreeting() {
        assertTrue(sampleDraft(listOf("Hi Dave, how are you?", "Hi Sue!", "Hey Tom")).startsWith("Hi Pete"))
        assertTrue(sampleDraft(emptyList()).startsWith("Hey Pete"))
    }
    @Test fun usMobileNumbers() {
        assertEquals("+15175551234", e164("(517) 555-1234"))
        assertEquals("+15175551234", e164("1 517 555 1234"))
        assertNull(e164("555-1234"))
    }
}
