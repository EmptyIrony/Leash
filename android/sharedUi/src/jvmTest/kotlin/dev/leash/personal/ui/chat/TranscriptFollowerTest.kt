package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The phone's transcript list, with rows of a given height in place of messages. */
@OptIn(ExperimentalComposeUiApi::class)
class TranscriptFollowerTest {
    private class Row(val id: Int, height: Int = 60) { var height by mutableIntStateOf(height) }

    /**
     * [late]: the list is composed while it is laid out, so that effects run after its first layout, as on Android. That is
     * how the list used to take itself for scrolled away from the end before it had got there.
     */
    private class Phone(
        context: CoroutineContext, first: List<Row> = emptyList(), place: TranscriptPlace? = null, loader: Boolean = false, late: Boolean = true, dock: Int = 0,
    ) {
        var rows by mutableStateOf(first)
        var loading by mutableStateOf(first.isEmpty())
        var loader by mutableStateOf(loader)
        var version by mutableIntStateOf(0)
        var dock by mutableIntStateOf(dock)
        val follower = TranscriptFollower.open(place, first.map { it.id }, if (loader) 1 else 0)
        val list get() = follower.list
        private var t = 0L
        lateinit var ui: CoroutineScope

        private val content: @Composable () -> Unit = {
            ui = rememberCoroutineScope()
            val before = if (this.loader) 1 else 0
            FollowTranscriptEnd(follower, if (rows.isEmpty()) -1 else before + rows.lastIndex, version, this.dock)
            LazyColumn(Modifier.fillMaxSize().nestedScroll(follower.userScroll), state = list, contentPadding = PaddingValues(top = 40.dp, bottom = this.dock.dp)) {
                if (this@Phone.loader) item("loader") { Box(Modifier.fillMaxWidth().height(40.dp)) }
                if (loading) item("loading") { Box(Modifier.fillMaxWidth().height(100.dp)) }
                items(rows, key = { it.id }) { Box(Modifier.fillMaxWidth().height(it.height.dp)) }
            }
        }
        val scene = ImageComposeScene(400, 600, Density(1f), coroutineContext = context) { if (late) BoxWithConstraints { content() } else content() }

        /** Every frame drawn is looked at: [atEnd] in all of them means that nothing was seen to jump. */
        suspend fun frames(n: Int = 8, atEnd: Boolean = false) = repeat(n) {
            scene.render(t)
            if (atEnd) assertFalse("frame $it is not at the end (first row ${list.firstVisibleItemIndex})", list.canScrollForward)
            t += 16_000_000
            yield()
        }

        /** A finger drags by [dy] (down is towards older messages), and rests before it lifts: no fling. */
        suspend fun drag(dy: Int) {
            fun touch(type: PointerEventType, y: Float) = scene.sendPointerEvent(type, Offset(200f, y), timeMillis = t / 1_000_000, type = PointerType.Touch)
            var y = if (dy > 0) 80f else 520f
            touch(PointerEventType.Press, y)
            repeat(10) { y += dy / 10f; frames(1); touch(PointerEventType.Move, y) }
            repeat(10) { frames(1); touch(PointerEventType.Move, y) }
            touch(PointerEventType.Release, y)
            frames()
        }

        val topRow get() = list.layoutInfo.visibleItemsInfo.first { it.key is Int }.let { it.key to it.offset }
        fun leave() = follower.place { it is Int }
    }

    private fun phone(make: (CoroutineContext) -> Phone, run: suspend (Phone) -> Unit) = runBlocking {
        val p = make(coroutineContext)
        try { run(p) } finally { p.scene.close() }
    }

    private fun rows(n: Int, from: Int = 0) = List(n) { Row(from + it) }

    @Test fun aKeptTranscriptOpensAtItsEndInTheFirstFrame() {
        for (late in listOf(true, false)) phone({ Phone(it, rows(200), loader = true, late = late) }) { p ->
            p.frames(3, atEnd = true)
            p.dock = 120   // the composer is measured
            p.frames(3, atEnd = true)
            // what the bridge sends once the conversation is attached again
            p.rows += rows(20, from = 200)
            p.version++
            p.frames(atEnd = true)
            assertTrue(p.follower.pinned)
        }
    }

    @Test fun aTranscriptThatIsLoadedOpensAtItsEnd() {
        for (late in listOf(true, false)) phone({ Phone(it, late = late, dock = 120) }) { p ->
            p.frames(4)
            p.loading = false
            p.loader = true
            p.rows = rows(50)
            p.version++
            p.frames(4, atEnd = true)
            p.rows += rows(150, from = 50)
            p.version++
            p.frames(4, atEnd = true)
            assertTrue(p.follower.pinned)
        }
    }

    @Test fun picturesAndTablesThatGrowKeepItAtTheEnd() = phone({ Phone(it, rows(200), dock = 120) }) { p ->
        p.frames(2)
        // they say so (LocalContentGrew): not one frame off the end
        for (i in 199 downTo 190) {
            p.rows[i].height = 300
            p.follower.contentGrew()
            p.frames(1, atEnd = true)
        }
        // or only are taller
        for (i in 199 downTo 190) {
            p.rows[i].height = 700
            p.frames(1)
        }
        p.frames(2)
        p.frames(4, atEnd = true)
        assertTrue(p.follower.pinned)
    }

    @Test fun onlyAPersonLeavesTheEnd() = phone({ Phone(it, rows(200), dock = 120) }) { p ->
        p.frames(2)
        p.drag(400)
        assertFalse(p.follower.pinned)
        val seen = p.topRow
        p.rows += rows(5, from = 200)
        p.rows[199].height = 500
        p.version++
        p.follower.contentGrew()
        p.dock = 200
        p.frames()
        assertEquals("nothing moves under the reader", seen, p.topRow)
        // and comes back to it
        repeat(6) { p.drag(-400) }
        assertTrue(p.follower.pinned)
        p.rows += rows(5, from = 300)
        p.version++
        p.frames(atEnd = true)
    }

    @Test fun sendingAndTheButtonGoToTheEnd() = phone({ Phone(it, rows(200), dock = 120) }) { p ->
        p.frames(2)
        p.drag(400)
        p.follower.pinToEnd()
        p.rows += rows(1, from = 200)
        p.version++
        p.frames(4, atEnd = true)
        p.drag(400)
        assertFalse(p.follower.pinned)
        p.ui.launch { p.follower.glideToEnd() }
        p.frames(120)
        assertFalse(p.list.canScrollForward)
        assertTrue(p.follower.pinned)
    }

    @Test fun anOpenedRowStaysWhereItIs() = phone({ Phone(it, rows(200), dock = 120) }) { p ->
        p.frames(2)
        val seen = p.topRow
        p.follower.unpin()
        p.rows[196].height = 900
        p.version++
        p.frames()
        assertEquals(seen, p.topRow)
    }

    @Test fun olderRowsComeInAboveTheOneThatIsRead() = phone({ Phone(it, rows(50), TranscriptPlace(listOf(0 to 0)), loader = true) }) { p ->
        p.frames(2)
        repeat(2) { p.drag(200) }
        assertEquals("the loader is on screen", "loader", p.list.layoutInfo.visibleItemsInfo.first().key)
        val (row, top) = p.topRow
        p.rows = rows(30, from = 1000) + p.rows
        p.version++
        p.ui.launch { p.follower.holdRow(1 + 30, top) }
        p.frames()
        assertEquals(top, p.list.layoutInfo.visibleItemsInfo.first { it.key == row }.offset)
        assertFalse(p.follower.pinned)
    }

    @Test fun aConversationLeftFurtherUpOpensThere() {
        var left: TranscriptPlace? = null
        var seen: Pair<Any, Int>? = null
        phone({ Phone(it, rows(200), loader = true, dock = 120) }) { p ->
            p.frames(2)
            p.drag(330)
            seen = p.topRow
            left = p.leave()
        }
        // rows came at the end, older ones at the top, and the history is complete now
        phone({ Phone(it, rows(40, from = 1000) + rows(230), left, dock = 120) }) { p ->
            p.frames(1)
            assertEquals("in the first frame", seen, p.topRow)
            p.frames()
            assertEquals(seen, p.topRow)
            assertFalse(p.follower.pinned)
        }
        // its transcript was let go and loaded anew: its rows are others
        phone({ Phone(it, rows(100, from = 5000), left, dock = 120) }) { p -> p.frames(atEnd = true) }
    }

    @Test fun aConversationLeftAtTheEndOpensAtTheNewEnd() {
        var left: TranscriptPlace? = null
        phone({ Phone(it, rows(200), dock = 120) }) { p -> p.frames(2); left = p.leave() }
        assertTrue(left!!.rows.isEmpty())
        phone({ Phone(it, rows(260), left, dock = 120) }) { p -> p.frames(atEnd = true) }
    }

    @Test fun placesAreKeptForTheConversationsLeftLast() {
        val places = TranscriptPlaces()
        repeat(64) { places["s$it"] = TranscriptPlace(emptyList()) }
        places["s0"] = TranscriptPlace(listOf(1 to 0))
        places["new"] = TranscriptPlace(emptyList())
        assertEquals(1, places["s0"]?.rows?.size)
        assertEquals(null, places["s1"])
    }
}
