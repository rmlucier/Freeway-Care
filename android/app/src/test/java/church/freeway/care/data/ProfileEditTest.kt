package church.freeway.care.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ProfileEditTest {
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
