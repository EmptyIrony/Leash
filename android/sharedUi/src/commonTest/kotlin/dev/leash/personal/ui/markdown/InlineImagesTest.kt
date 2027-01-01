package dev.leash.personal.ui.markdown

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

class InlineImagesTest {
    @Test fun onlyTheLatestEntriesStay() {
        val map = RecentMap<Int>(3)
        listOf("a", "b", "c").forEachIndexed { i, k -> map[k] = i }
        map["a"] = 9   // put again: the latest now
        map["d"] = 3
        assertEquals(listOf(9, null, 2, 3), listOf("a", "b", "c", "d").map { map[it] })
        assertEquals(3, map.size)
    }

    @Test fun theKeyOfAnImageInTheTextDoesNotHoldItsData() {
        val data = "data:image/png;base64," + "iVBORw0KGgo".repeat(10_000)
        val key = InlineImages.key("claude", "a", data)
        assertTrue(key.length < 200)
        assertEquals(key, InlineImages.key("claude", "a", data))
        assertNotEquals(key, InlineImages.key("claude", "a", data.dropLast(1) + "h"))
        assertEquals("claude||/tmp/a.png", InlineImages.key("claude", null, "/tmp/a.png"))
    }
}