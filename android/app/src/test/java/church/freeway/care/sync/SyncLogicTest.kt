package church.freeway.care.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncLogicTest {
    private fun row(id: String, at: String) = PersonRow(id = id, firstName = "Pete", status = "regular", updatedAt = at)

    @Test fun emptyPageKeepsCursor() =
        assertEquals("2026-12-01T00:00:00+00:00", SyncLogic.nextCursor("2026-12-01T00:00:00+00:00", emptyList()))

    @Test fun cursorMovesToNewestRow() {
        val page = listOf(row("a", "2026-12-02T10:00:00.123456+00:00"), row("b", "2026-12-03T09:00:00+00:00"))
        assertEquals("2026-12-03T09:00:00+00:00", SyncLogic.nextCursor(SyncLogic.EPOCH, page))
    }

    @Test fun cursorComparesInstantsNotStrings() {
        // 05:00-05:00 is 10:00 UTC, later than 09:00Z even though it sorts first as text.
        val page = listOf(row("a", "2026-12-03T09:00:00+00:00"), row("b", "2026-12-03T05:00:00-05:00"))
        assertEquals("2026-12-03T05:00:00-05:00", SyncLogic.nextCursor(SyncLogic.EPOCH, page))
    }

    @Test fun cursorNeverMovesBackward() =
        assertEquals("2026-12-05T00:00:00+00:00",
            SyncLogic.nextCursor("2026-12-05T00:00:00+00:00", listOf(row("a", "2026-12-04T00:00:00+00:00"))))

    @Test fun fullPageMeansMore() {
        assertTrue(SyncLogic.hasMore(List(SyncLogic.PAGE) { row("$it", SyncLogic.EPOCH) }))
        assertFalse(SyncLogic.hasMore(listOf(row("a", SyncLogic.EPOCH))))
    }

    @Test fun batchesSplitQueue() = assertEquals(listOf(50, 50, 20), SyncLogic.batches(List(120) { it }).map { it.size })

    @Test fun entityShowsNicknameFirst() =
        assertEquals("Petey Practice", row("a", SyncLogic.EPOCH).copy(nickname = "Petey", lastName = "Practice").toEntity().displayName)
}
