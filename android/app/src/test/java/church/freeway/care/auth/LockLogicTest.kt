package church.freeway.care.auth

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LockLogicTest {
    private val min = 60_000L
    @Test fun staysOpenInsideTheWindow() = assertFalse(LockLogic.shouldLock(1_000L, 7, 1_000L + 14 * min, 7, 15))
    @Test fun locksAtTheTimeout() = assertTrue(LockLogic.shouldLock(1_000L, 7, 1_000L + 15 * min, 7, 15))
    @Test fun immediatelyAlwaysLocks() = assertTrue(LockLogic.shouldLock(1_000L, 7, 1_001L, 7, 0))
    @Test fun lockedWhenItLeftStaysLocked() = assertTrue(LockLogic.shouldLock(LockLogic.NONE, 7, 5_000L, 7, 60))
    @Test fun rebootLocks() = assertTrue(LockLogic.shouldLock(1_000L, 7, 2_000L, 8, 60))
    @Test fun clockGoingBackwardsLocks() = assertTrue(LockLogic.shouldLock(9_000L, 7, 2_000L, 7, 60))
}
