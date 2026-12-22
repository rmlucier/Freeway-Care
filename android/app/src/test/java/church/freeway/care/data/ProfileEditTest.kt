package church.freeway.care.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ProfileEditTest {
    @Test fun roughAge() {
        val today = java.time.LocalDate.of(2026, 12, 22)
        assertEquals(4, ProfileEdit.roughAge("2022-06-22", "2022-06-22", today))
        assertNull("a real birthday isn't a guess", ProfileEdit.roughAge("2022-03-05", "2022-06-22", today))
        assertNull(ProfileEdit.roughAge("2022-03-05", null, today))
        assertNull(ProfileEdit.roughAge(null, null, today))
    }

    @Test fun dates() {
        assertEquals("1980-03-14", ProfileEdit.parseDate("3/14/1980"))
        assertEquals("1980-03-14", ProfileEdit.parseDate("1980-03-14"))
        assertEquals("1980-03-14", ProfileEdit.parseDate(" 03/14/1980 "))
        assertNull(ProfileEdit.parseDate("March"))
        assertNull(ProfileEdit.parseDate("13/40/1980"))
        assertEquals("3/14/1980", ProfileEdit.showDate("1980-03-14T00:00:00.000Z"))
        assertNull(ProfileEdit.showDate(null))
    }
}
