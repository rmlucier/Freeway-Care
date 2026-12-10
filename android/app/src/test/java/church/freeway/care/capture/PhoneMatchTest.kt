package church.freeway.care.capture

import church.freeway.care.data.PersonEntity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneMatchTest {
    private fun p(id: String, first: String, last: String?, mine: Boolean, nick: String? = null, status: String = "regular") =
        PersonEntity(id, first, last, nick, "+15550100001", status, if (mine) "me" else "other", false, "2026-01-01T00:00:00Z")

    @Test fun normalize() {
        assertEquals("+15175550101", PhoneMatch.normalize("(517) 555-0101"))
        assertEquals("+15175550101", PhoneMatch.normalize("1-517-555-0101"))
        assertEquals("+15175550101", PhoneMatch.normalize("tel:+15175550101"))
        assertEquals("+447700900123", PhoneMatch.normalize("+44 7700 900123"))
        assertNull(PhoneMatch.normalize("Dave Demo"))
        assertNull(PhoneMatch.normalize("55501"))
    }

    @Test fun sharedPhonePrefersMineElseNobody() {
        val dave = p("d", "Dave", "Demo", mine = true); val dana = p("n", "Dana", "Demo", mine = false)
        assertEquals("d", PhoneMatch.pick(listOf(dave, dana), "me")?.id)
        assertNull(PhoneMatch.pick(listOf(dave.copy(assignedPastor = "other"), dana), "me"))
        assertEquals("n", PhoneMatch.pick(listOf(dana), "me")?.id)
        assertNull(PhoneMatch.pick(listOf(p("x", "Old", "Timer", true, status = "deceased")), "me"))
    }

    @Test fun sharedPhoneUsesSenderName() {
        val charlie = p("c", "Charlie", "Demo", mine = true); val jamie = p("j", "Jamie", "Demo", mine = false)
        assertEquals("j", PhoneMatch.pick(listOf(charlie, jamie), "me", "Jamie Demo")?.id)
        assertEquals("j", PhoneMatch.pick(listOf(charlie, jamie), "me", "Jamie")?.id)
        assertEquals("c", PhoneMatch.pick(listOf(charlie, jamie), "me", "Home")?.id)
        assertEquals("c", PhoneMatch.pick(listOf(charlie, jamie), "me", "+15550100001")?.id)
    }

    @Test fun staffSkipped() {
        val elissa = p("e", "Elissa", "Demo", mine = false); val jamie = p("j", "Jamie", "Demo", mine = false).copy(phoneE164 = "+15550100002")
        val staff = listOf("+15550100009" to "Elissa Demo")
        assertTrue(PhoneMatch.isStaff(elissa, staff))
        assertFalse(PhoneMatch.isStaff(jamie, staff))
        assertTrue(PhoneMatch.isStaff(jamie, listOf("+15550100002" to "Pastor J")))
    }

    @Test fun byName() {
        val people = listOf(p("d", "David", "Demo", true, nick = "Dave"), p("t", "Tina", "Testcase", false))
        assertEquals("d", PhoneMatch.byName("Dave Demo", people, "me")?.id)
        assertEquals("d", PhoneMatch.byName("david demo", people, "me")?.id)
        assertEquals("t", PhoneMatch.byName("Tina", people, "me")?.id)
        assertNull(PhoneMatch.byName("Mom", people, "me"))
    }

    @Test fun debounce() {
        assertTrue(PhoneMatch.shouldLog(null, 0))
        assertFalse(PhoneMatch.shouldLog(0, 5 * 60_000L))
        assertTrue(PhoneMatch.shouldLog(0, 10 * 60_000L))
    }

    @Test fun callEvents() {
        assertEquals(listOf("out"), PhoneMatch.callEvents(android.provider.CallLog.Calls.OUTGOING_TYPE, 0))
        assertEquals(listOf("in", "out"), PhoneMatch.callEvents(android.provider.CallLog.Calls.INCOMING_TYPE, 120))
        assertEquals(listOf("in"), PhoneMatch.callEvents(android.provider.CallLog.Calls.MISSED_TYPE, 0))
        assertEquals(emptyList<String>(), PhoneMatch.callEvents(android.provider.CallLog.Calls.REJECTED_TYPE, 0))
    }
}
