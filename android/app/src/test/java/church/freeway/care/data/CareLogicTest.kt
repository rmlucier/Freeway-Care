package church.freeway.care.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

class CareLogicTest {
    private val d = LocalDate.of(2026, 12, 9)

    @Test fun cadence() {
        assertEquals(LocalDate.of(2026, 12, 16), CareLogic.nextCheckBack("weekly", d))
        assertEquals(LocalDate.of(2027, 1, 9), CareLogic.nextCheckBack("monthly", d))
        assertEquals(LocalDate.of(2026, 12, 16), CareLogic.nextCheckBack("once", d))
        assertEquals(LocalDate.of(2026, 12, 16), CareLogic.nextCheckBack(null, d))
    }

    @Test fun sortPutsUndatedLast() {
        val s = CareLogic.sortOpen(listOf(null to "c", "2026-12-20" to "b", "2026-12-01" to "a"))
        assertEquals(listOf("a", "b", "c"), s.map { it.second })
    }

    @Test fun due() {
        assertEquals("overdue", CareLogic.dueLabel("2026-12-08", d))
        assertEquals("today", CareLogic.dueLabel("2026-12-09", d))
        assertEquals("", CareLogic.dueLabel("2026-12-10", d))
        assertEquals("", CareLogic.dueLabel(null, d))
    }

    @Test fun openStatuses() {
        assertTrue(CareLogic.isOpenPrayer("open")); assertTrue(CareLogic.isOpenPrayer("ongoing"))
        assertFalse(CareLogic.isOpenPrayer("answered")); assertFalse(CareLogic.isOpenPrayer("closed"))
    }
}
