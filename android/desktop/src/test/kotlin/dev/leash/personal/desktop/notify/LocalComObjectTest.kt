package dev.leash.personal.desktop.notify

import com.sun.jna.Platform
import com.sun.jna.Pointer
import com.sun.jna.win32.StdCallLibrary
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

/** The object Windows calls about a click, called here the way COM does: through its table. */
class LocalComObjectTest {
    internal interface Add : StdCallLibrary.StdCallCallback {
        fun invoke(self: Pointer, n: Int): Int
    }

    @Test
    fun answersForItsInterfaceOnlyAndRunsItsMethods() {
        if (!Platform.isWindows()) return
        val iid = guid("{53E31837-6600-4A81-9395-75CFFE746F94}")
        val got = mutableListOf<Int>()
        val made = LocalComObject(iid, listOf(object : Add {
            override fun invoke(self: Pointer, n: Int): Int {
                got += n
                return if (n < 0) n else 0
            }
        }))
        val ref = ComRef(made.pointer)
        ref.query(iid).use { it.call("Add", 3, 7) }
        ref.query(guid("{00000000-0000-0000-C000-000000000046}")).close()
        assertEquals(listOf(7), got)
        val refused = assertFailsWith<HResultException> { ref.query(guid("{00000003-0000-0000-C000-000000000046}")) }
        assertEquals(0x80004002.toInt(), refused.code)
        assertEquals(-5, assertFailsWith<HResultException> { ref.call("Add", 3, -5) }.code)
    }
}
