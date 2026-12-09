package church.freeway.care.notify

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime

class NudgeLogicTest {
    private val sun1pm = LocalDateTime.of(2026, 12, 13, 13, 5)   // a Sunday
    private val mon7am = LocalDateTime.of(2026, 12, 14, 7, 10)

    @Test fun todayOncePerDayInTheMorning() {
        assertTrue(NudgeLogic.todayDue(mon7am, "2026-12-13"))
        assertFalse(NudgeLogic.todayDue(mon7am, "2026-12-14"))
        assertFalse(NudgeLogic.todayDue(mon7am.withHour(6), null))
        assertFalse(NudgeLogic.todayDue(mon7am.withHour(12), null))
    }

    @Test fun checkinSundayAfternoonOnly() {
        assertTrue(NudgeLogic.checkinDue(sun1pm, null))
        assertFalse(NudgeLogic.checkinDue(sun1pm, "2026-12-13"))
        assertFalse(NudgeLogic.checkinDue(sun1pm.withHour(11), null))
        assertFalse(NudgeLogic.checkinDue(mon7am.withHour(13), null))
    }

    @Test fun nudgesDaytimeOnly() {
        assertFalse(NudgeLogic.daytime(mon7am))
        assertTrue(NudgeLogic.daytime(mon7am.withHour(8)))
        assertFalse(NudgeLogic.daytime(mon7am.withHour(21)))
    }

    @Test fun keysAndText() {
        assertEquals("n_waiting:p1:2026-12-13T10:00:00", NudgeLogic.waitingKey("p1", "2026-12-13T10:00:00.123+00:00"))
        assertNull(NudgeLogic.todayText(emptyList()))
        assertEquals("Today: Mark, Dave, Jim", NudgeLogic.todayText(listOf("Mark", "Dave", "Jim")))
        assertEquals("Today: A, B, C and 2 more", NudgeLogic.todayText(listOf("A", "B", "C", "D", "E")))
    }

    @Test fun vibeMonthly() {
        val tue = LocalDateTime.of(2027, 2, 2, 11, 0)   // Tuesday the 2nd
        assertTrue(NudgeLogic.vibeDue(tue, "2027-01"))
        assertFalse(NudgeLogic.vibeDue(tue, "2027-02"))
        assertFalse(NudgeLogic.vibeDue(tue.withHour(8), null))
        assertFalse(NudgeLogic.vibeDue(tue, null, day = 15))
        assertFalse(NudgeLogic.vibeDue(LocalDateTime.of(2027, 2, 7, 11, 0), null))   // Sunday
    }
}
