package dev.leash.personal.desktop.chat

import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectNote
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.draw
import dev.leash.personal.desktop.projects.DesktopProjectThreads
import dev.leash.personal.desktop.projects.LocalProjectThreads
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.LocalReduceMotion
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalComposeUiApi::class)
class DesktopTranscriptScrollTest {

    private fun makeMessages(count: Int, prefix: String = "msg", linesPerMessage: Int = 2): List<DisplayItem> =
        List(count) { i ->
            val role = if (i % 2 == 0) MessageItem.Role.User else MessageItem.Role.Agent
            val body = (1..linesPerMessage).joinToString("\n") { line -> "$prefix #$i line $line" }
            val item = MessageItem(role, body, "m-$prefix-$i")
            if (role == MessageItem.Role.User) DisplayItem.User(item) else DisplayItem.Answer(item)
        }

    private fun populateStore(store: ChatStore, list: List<DisplayItem>) {
        store.entries.clear()
        list.forEach { d ->
            when (d) {
                is DisplayItem.User -> store.entries.add(ChatEntry.Message(d.item))
                is DisplayItem.Answer -> store.entries.add(ChatEntry.Message(d.item))
                else -> {}
            }
        }
        // invalidate displayItems() memoization after direct entries mutation in test
        val wasRunning = store.running
        store.running = !wasRunning
        store.displayItems()
        store.running = wasRunning
        store.displayItems()
    }

    private suspend fun pump(scene: ImageComposeScene, frames: Int = 8, startNanos: Long = 0L): Long {
        var t = startNanos
        repeat(frames) {
            scene.draw(t)
            t += 16_000_000L
            yield()
        }
        return t
    }

    @Test
    fun openingWithLateHistoryInMultiplePartsEndsAtNewestWithoutLoadingOlder() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val store = ChatStore("s-late").apply {
            loading = true
            attached = false
        }
        val listState = LazyListState()
        var pinned by mutableStateOf(true)
        var items by mutableStateOf<List<DisplayItem>>(emptyList())
        var version by mutableStateOf(0L)

        val scene = ImageComposeScene(
            width = 800,
            height = 600,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalAppModel provides model,
                        LocalChatVersion provides version,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides true,
                    ) {
                        DesktopTranscript(
                            model = model, state = AppState(), store = store, items = items, listState = listState,
                            pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = 12.dp,
                            blocked = false, agentReady = true, composerEnabled = true,
                            canUndoBase = false, canForkBase = false, onUndoTarget = {},
                            onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        )
                    }
                }
            },
        )
        try {
            var t = pump(scene, frames = 4)

            // Part 1: loading row replaced by 40 rows with hasMoreHistory = true
            val part1 = makeMessages(40, prefix = "p1")
            populateStore(store, part1)
            store.loading = false
            store.attached = true
            store.hasMoreHistory = true
            items = part1
            version++

            // Even on the very first frame after history arrives, SideEffect placed it near the end (no top flash)
            scene.draw(t)
            t += 16_000_000L
            yield()
            assertTrue("expected no top flash on first loaded frame, firstVisible=${listState.firstVisibleItemIndex}", listState.firstVisibleItemIndex > 20)

            t = pump(scene, frames = 8, startNanos = t)
            assertTrue("part 1 must stay pinned", pinned)
            assertFalse("part 1 must reach bottom", listState.canScrollForward)
            assertFalse("opening must never trigger older history load", store.loadingMoreHistory)

            // Part 2: 160 more rows arrive (total 200)
            val all200 = part1 + makeMessages(160, prefix = "p2")
            populateStore(store, all200)
            items = all200
            version++
            t = pump(scene, frames = 10, startNanos = t)

            val lastVisible = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: -1
            val total = listState.layoutInfo.totalItemsCount
            assertTrue("part 2 must stay pinned", pinned)
            assertFalse("part 2 must reach bottom", listState.canScrollForward)
            assertEquals("newest item must be visible", total - 1, lastVisible)
            assertFalse("must still not trigger older history load", store.loadingMoreHistory)
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    @Test
    fun cachedConversationStartsAtBottomOnFirstFrame() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val loaded = makeMessages(200)
        val store = ChatStore("s-cached").apply {
            loading = false
            attached = true
            hasMoreHistory = true
            populateStore(this, loaded)
        }
        // Same initialization DesktopChatView uses for cached pinned conversations
        val listState = LazyListState(1 + loaded.lastIndex, Int.MAX_VALUE / 4)
        var pinned by mutableStateOf(true)

        val scene = ImageComposeScene(
            width = 800,
            height = 600,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalAppModel provides model,
                        LocalChatVersion provides 1L,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides true,
                    ) {
                        DesktopTranscript(
                            model = model, state = AppState(), store = store, items = loaded, listState = listState,
                            pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = 12.dp,
                            blocked = false, agentReady = true, composerEnabled = true,
                            canUndoBase = false, canForkBase = false, onUndoTarget = {},
                            onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        )
                    }
                }
            },
        )
        try {
            scene.draw(0L)
            yield()
            assertTrue("first frame must already be near bottom, firstVisible=${listState.firstVisibleItemIndex}", listState.firstVisibleItemIndex > 180)
            pump(scene, frames = 8, startNanos = 16_000_000L)
            assertTrue("cached conversation must stay pinned", pinned)
            assertFalse("cached conversation must be at bottom", listState.canScrollForward)
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    @Test
    fun growingRowsTallLastRowResizeAndLoaderToggleNeverUnpin() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val loaded = makeMessages(40).toMutableList()
        val lastAnswer = MessageItem(MessageItem.Role.Agent, "initial short answer", "m-tall")
        loaded.add(DisplayItem.Answer(lastAnswer))
        val store = ChatStore("s-grow").apply {
            loading = false
            attached = true
            running = true
            populateStore(this, loaded)
        }
        val listState = LazyListState()
        var pinned by mutableStateOf(true)
        var items by mutableStateOf<List<DisplayItem>>(loaded.toList())
        var version by mutableStateOf(1L)
        var bottomInset by mutableStateOf<Dp>(12.dp)
        var boxHeight by mutableStateOf<Dp>(600.dp)

        val scene = ImageComposeScene(
            width = 800,
            height = 600,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalAppModel provides model,
                        LocalChatVersion provides version,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides true,
                    ) {
                        Box(Modifier.width(800.dp).height(boxHeight)) {
                            DesktopTranscript(
                                model = model, state = AppState(), store = store, items = items, listState = listState,
                                pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = bottomInset,
                                blocked = false, agentReady = true, composerEnabled = true,
                                canUndoBase = false, canForkBase = false, onUndoTarget = {},
                                onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            },
        )
        try {
            var t = pump(scene, frames = 10)
            assertTrue("should start pinned", pinned)
            assertFalse("should start at bottom", listState.canScrollForward)

            // 1. Last row grows taller than the entire 600px window (e.g. code block / table / streaming text)
            lastAnswer.text = (1..80).joinToString("\n") { "streamed line $it with some content to grow tall" }
            store.touch()
            version++
            t = pump(scene, frames = 12, startNanos = t)
            val lastInfo = listState.layoutInfo.visibleItemsInfo.lastOrNull()
            assertNotNull(lastInfo)
            assertTrue("last row should be taller than viewport (size=${lastInfo!!.size})", lastInfo.size > 600)
            assertTrue("growing tall last row must stay pinned", pinned)
            assertFalse("must stay at bottom of tall last row", listState.canScrollForward)

            // 2. Composer / bottomInset grows by 140dp (> REPIN_DISTANCE)
            bottomInset = 152.dp
            t = pump(scene, frames = 10, startNanos = t)
            assertTrue("composer growth must never unpin", pinned)
            assertFalse("must stay at bottom after composer growth", listState.canScrollForward)

            // 3. Window shrinks by 200dp
            boxHeight = 400.dp
            t = pump(scene, frames = 10, startNanos = t)
            assertTrue("window shrink must never unpin", pinned)
            assertFalse("must stay at bottom after window shrink", listState.canScrollForward)

            // 4. Loader row appears and disappears at top
            store.hasMoreHistory = true
            version++
            t = pump(scene, frames = 8, startNanos = t)
            assertTrue("loader appearing must never unpin", pinned)
            assertFalse("must stay at bottom after loader appears", listState.canScrollForward)

            store.hasMoreHistory = false
            version++
            t = pump(scene, frames = 8, startNanos = t)
            assertTrue("loader disappearing must never unpin", pinned)
            assertFalse("must stay at bottom after loader disappears", listState.canScrollForward)
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    @Test
    fun wheelScrollUpUnpinsRepinNearEndAndJumpToLatestWorks() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val loaded = makeMessages(200)
        val store = ChatStore("s-wheel").apply {
            loading = false
            attached = true
            running = true
            populateStore(this, loaded)
        }
        val listState = LazyListState(loaded.lastIndex, Int.MAX_VALUE / 4)
        var pinned by mutableStateOf(true)
        var items by mutableStateOf(loaded)
        var version by mutableStateOf(1L)
        var scrollToEndTick by mutableIntStateOf(0)

        val scene = ImageComposeScene(
            width = 800,
            height = 600,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalAppModel provides model,
                        LocalChatVersion provides version,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides true,
                    ) {
                        DesktopTranscript(
                            model = model, state = AppState(), store = store, items = items, listState = listState,
                            pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = scrollToEndTick, bottomInset = 12.dp,
                            blocked = false, agentReady = true, composerEnabled = true,
                            canUndoBase = false, canForkBase = false, onUndoTarget = {},
                            onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        )
                    }
                }
            },
        )
        try {
            var t = pump(scene, frames = 8)
            assertTrue(pinned)
            assertFalse(listState.canScrollForward)

            // Small incremental wheel/touchpad ticks upward must accumulate and eventually unpin (never snapped back)
            repeat(6) {
                scene.sendPointerEvent(
                    eventType = PointerEventType.Scroll,
                    position = Offset(400f, 300f),
                    scrollDelta = Offset(0f, -0.5f),
                    timeMillis = t / 1_000_000L,
                )
                t = pump(scene, frames = 4, startNanos = t)
            }
            assertFalse("incremental upward wheel scroll must unpin", pinned)
            assertTrue("must be away from bottom", listState.canScrollForward)
            val scrolledFirst = listState.firstVisibleItemIndex

            // Streaming text & new rows arrive: must NOT pull user down
            val lastItem = (items.last() as DisplayItem.Answer).item
            lastItem.text += "\nmore streamed text\nand another line\nand another"
            items = items + makeMessages(4, prefix = "stream")
            version++
            t = pump(scene, frames = 10, startNanos = t)
            assertFalse("streaming must not re-pin while scrolled up", pinned)
            assertTrue("must stay near user's scroll position ($scrolledFirst vs ${listState.firstVisibleItemIndex})", kotlin.math.abs(listState.firstVisibleItemIndex - scrolledFirst) <= 2)

            // Scroll back down with wheel to the bottom -> stops within REPIN_DISTANCE -> re-pins
            repeat(12) {
                scene.sendPointerEvent(
                    eventType = PointerEventType.Scroll,
                    position = Offset(400f, 300f),
                    scrollDelta = Offset(0f, 3f),
                    timeMillis = t / 1_000_000L,
                )
                t = pump(scene, frames = 3, startNanos = t)
            }
            t = pump(scene, frames = 10, startNanos = t)
            assertTrue("scrolling back to end must re-pin", pinned)
            assertFalse("should be at bottom", listState.canScrollForward)

            // Wheel up again, then trigger jump-to-latest / send tick -> pins and reaches bottom
            scene.sendPointerEvent(
                eventType = PointerEventType.Scroll,
                position = Offset(400f, 300f),
                scrollDelta = Offset(0f, -8f),
                timeMillis = t / 1_000_000L,
            )
            t = pump(scene, frames = 12, startNanos = t)
            assertFalse("second wheel up must unpin", pinned)

            scrollToEndTick++
            t = pump(scene, frames = 25, startNanos = t)
            assertTrue("scrollToEndTick must re-pin", pinned)
            assertFalse("scrollToEndTick must reach bottom", listState.canScrollForward)
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    @Test
    fun scrollbarClickAwayFromBottomUnpins() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val loaded = makeMessages(200)
        val store = ChatStore("s-bar").apply {
            loading = false
            attached = true
            populateStore(this, loaded)
        }
        val listState = LazyListState(loaded.lastIndex, Int.MAX_VALUE / 4)
        var pinned by mutableStateOf(true)

        val scene = ImageComposeScene(
            width = 800,
            height = 600,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalAppModel provides model,
                        LocalChatVersion provides 1L,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides true,
                    ) {
                        DesktopTranscript(
                            model = model, state = AppState(), store = store, items = loaded, listState = listState,
                            pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = 12.dp,
                            blocked = false, agentReady = true, composerEnabled = true,
                            canUndoBase = false, canForkBase = false, onUndoTarget = {},
                            onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        )
                    }
                }
            },
        )
        try {
            var t = pump(scene, frames = 8)
            assertTrue(pinned)
            val beforeIndex = listState.firstVisibleItemIndex

            // Drag the VerticalScrollbar thumb (at right edge x=794, near bottom y=570) upward to y=120
            scene.sendPointerEvent(PointerEventType.Press, Offset(794f, 570f), timeMillis = t / 1_000_000L)
            t = pump(scene, frames = 2, startNanos = t)
            scene.sendPointerEvent(PointerEventType.Move, Offset(794f, 350f), timeMillis = t / 1_000_000L)
            t = pump(scene, frames = 2, startNanos = t)
            scene.sendPointerEvent(PointerEventType.Move, Offset(794f, 120f), timeMillis = t / 1_000_000L)
            t = pump(scene, frames = 2, startNanos = t)
            scene.sendPointerEvent(PointerEventType.Release, Offset(794f, 120f), timeMillis = t / 1_000_000L)
            t = pump(scene, frames = 10, startNanos = t)

            assertTrue("scrollbar drag must move list upward ($beforeIndex -> ${listState.firstVisibleItemIndex})", listState.firstVisibleItemIndex < beforeIndex - 20)
            assertFalse("scrollbar drag away from end must unpin", pinned)
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    @Test
    fun switchingConversationsRestoresPinnedAtEndAndUnpinnedAtSavedPlace() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val shell = DesktopShell(model, scope, coldIgnition = false)

        val msgsA = makeMessages(150, prefix = "A")
        val msgsB = makeMessages(150, prefix = "B")
        val storeA = model.store("sess-A").apply {
            loading = false
            attached = true
            populateStore(this, msgsA)
        }
        val storeB = model.store("sess-B").apply {
            loading = false
            attached = true
            populateStore(this, msgsB)
        }

        var activeSession by mutableStateOf("sess-A")

        val scene = ImageComposeScene(
            width = 900,
            height = 650,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalDesktopShell provides shell,
                        LocalAppModel provides model,
                        LocalReduceMotion provides true,
                    ) {
                        DesktopChatView(
                            sessionId = activeSession,
                            primary = true,
                            openSession = { activeSession = it },
                        )
                    }
                }
            },
        )
        try {
            // Open A -> pinned at end
            var t = pump(scene, frames = 10)
            // Scroll A up with mouse wheel so it becomes unpinned
            repeat(8) {
                scene.sendPointerEvent(
                    eventType = PointerEventType.Scroll,
                    position = Offset(450f, 250f),
                    scrollDelta = Offset(0f, -5f),
                    timeMillis = t / 1_000_000L,
                )
                t = pump(scene, frames = 3, startNanos = t)
            }
            t = pump(scene, frames = 8, startNanos = t)

            // Switch A -> B: A's unpinned TranscriptPlace is saved
            activeSession = "sess-B"
            t = pump(scene, frames = 10, startNanos = t)
            val savedA = shell.transcriptPlace("sess-A")
            assertNotNull("switching away from A must save TranscriptPlace", savedA)
            assertFalse("saved A must be unpinned", savedA!!.pinned)
            assertTrue("saved A index must be away from bottom (index=${savedA.index})", savedA.index < msgsA.lastIndex - 5)

            // While on B, keep B pinned; switch B -> A -> B
            // Add new messages to B while away
            activeSession = "sess-A"
            t = pump(scene, frames = 10, startNanos = t)
            val savedB = shell.transcriptPlace("sess-B")
            assertNotNull("switching away from B must save TranscriptPlace", savedB)
            assertTrue("saved B must be pinned", savedB!!.pinned)

            // Switch A -> B again: A's restored place should still match savedA (was not snapped to bottom!)
            val extraB = makeMessages(25, prefix = "B-extra")
            populateStore(storeB, msgsB + extraB)
            activeSession = "sess-B"
            t = pump(scene, frames = 10, startNanos = t)
            val savedAAgain = shell.transcriptPlace("sess-A")
            assertNotNull(savedAAgain)
            assertFalse("returning to unpinned A must keep it unpinned", savedAAgain!!.pinned)
            assertEquals("returning to unpinned A must restore its row index", savedA.index, savedAAgain.index)
            assertEquals("returning to unpinned A must restore its offset", savedA.offset, savedAAgain.offset)

            // Switch B -> A to check B was saved at the new end (including extraB)
            activeSession = "sess-A"
            t = pump(scene, frames = 8, startNanos = t)
            val savedBAgain = shell.transcriptPlace("sess-B")
            assertNotNull(savedBAgain)
            assertTrue("returning to pinned B must keep it pinned", savedBAgain!!.pinned)
            assertTrue("returning to pinned B must reach the newly arrived end (index=${savedBAgain.index})", savedBAgain.index > msgsB.size)
            // Keep storeA reference used cleanly
            assertTrue(storeA.entries.isNotEmpty())
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    /** The coordinator's chat in a project: it often ends with a card about its tasks, and the thread flights ask whether it is pinned. */
    @Test
    fun aProjectsChatEndsAtItsNoteCardAndTellsTheThreadsWhetherItIsPinned() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val shell = DesktopShell(model, scope, coldIgnition = false)
        val threads = DesktopProjectThreads(scope)
        fun card(id: String) = DisplayItem.User(
            MessageItem(MessageItem.Role.User, "Tasks changed", id).apply {
                synthetic = true
                project = ProjectNote(ProjectNoteKind.Events, List(6) { ProjectEvent("t$it", "Task number $it", ProjectTaskStatus.ReadyForReview) })
            },
        )
        val messages = makeMessages(80) + card("card-1")
        val coordinator = model.store("coordinator").apply {
            loading = false
            attached = true
            populateStore(this, messages)
        }
        assertTrue("the last row must be the card", (coordinator.displayItems().last() as DisplayItem.User).item.fromProject)
        model.store("other").apply {
            loading = false
            attached = true
            populateStore(this, makeMessages(5, prefix = "other"))
        }
        var session by mutableStateOf("coordinator")
        val scene = ImageComposeScene(
            width = 900,
            height = 650,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalDesktopShell provides shell,
                        LocalAppModel provides model,
                        LocalReduceMotion provides true,
                        LocalProjectThreads provides threads,
                    ) {
                        DesktopChatView(sessionId = session, primary = false, openSession = { session = it })
                    }
                }
            },
        )
        var t = 0L
        suspend fun wheel(times: Int, by: Float) = repeat(times) {
            scene.sendPointerEvent(PointerEventType.Scroll, Offset(450f, 250f), scrollDelta = Offset(0f, by), timeMillis = t / 1_000_000L)
            t = pump(scene, frames = 3, startNanos = t)
        }
        suspend fun leaveAndReturn(): TranscriptPlace {
            session = "other"
            t = pump(scene, frames = 10, startNanos = t)
            val place = shell.transcriptPlace("coordinator")!!
            session = "coordinator"
            t = pump(scene, frames = 10, startNanos = t)
            return place
        }
        try {
            t = pump(scene, frames = 10)
            assertTrue("opened at the end", threads.machine.context.transcriptPinned)
            val opened = leaveAndReturn()
            assertTrue(opened.pinned)
            assertTrue("the end is on screen (first row ${opened.index})", opened.index > messages.size - 12)

            // another card arrives while it is pinned: the end is followed
            populateStore(coordinator, messages + makeMessages(12, prefix = "more") + card("card-2"))
            coordinator.touch()
            t = pump(scene, frames = 10, startNanos = t)
            assertTrue("rows that arrive do not unpin", threads.machine.context.transcriptPinned)
            val followed = leaveAndReturn()
            assertTrue(followed.pinned)
            assertTrue("followed to the new card (first row ${followed.index})", followed.index > messages.size)

            wheel(8, -5f)
            assertFalse("scrolled up: no flight may start", threads.machine.context.transcriptPinned)
            assertFalse(leaveAndReturn().pinned)
            assertFalse("back at the saved place, not at the end", threads.machine.context.transcriptPinned)
            wheel(20, 5f)
            t = pump(scene, frames = 10, startNanos = t)
            assertTrue("back at the end", threads.machine.context.transcriptPinned)
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    @Test
    fun keyboardStyleUserScrollViaScrollByUnpins() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val loaded = makeMessages(120)
        val store = ChatStore("s-kb").apply {
            loading = false
            attached = true
            populateStore(this, loaded)
        }
        val listState = LazyListState(loaded.lastIndex, Int.MAX_VALUE / 4)
        var pinned by mutableStateOf(true)

        val scene = ImageComposeScene(
            width = 800,
            height = 600,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalAppModel provides model,
                        LocalChatVersion provides 1L,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides true,
                    ) {
                        DesktopTranscript(
                            model = model, state = AppState(), store = store, items = loaded, listState = listState,
                            pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = 12.dp,
                            blocked = false, agentReady = true, composerEnabled = true,
                            canUndoBase = false, canForkBase = false, onUndoTarget = {},
                            onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        )
                    }
                }
            },
        )
        try {
            var t = pump(scene, frames = 8)
            assertTrue(pinned)

            // Simulate a keyboard/BringIntoView scroll (non-self scroll on listState)
            listState.scroll(androidx.compose.foundation.MutatePriority.UserInput) {
                scrollBy(-300f)
                yield()
            }
            t = pump(scene, frames = 8, startNanos = t)
            assertFalse("user scroll on listState must unpin", pinned)
            assertTrue("must be away from bottom", listState.canScrollForward)
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    @Test
    fun prependingOlderHistoryKeepsAnchorRowInPlaceWithoutPositiveOffsetCrash() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val releaseHistory = CompletableDeferred<JsonElement>()
        val fakeLink = object : BridgeLink {
            override val state: LinkState = LinkState.Connected
            override var onMessage: ((JsonElement) -> Unit)? = null
            override var onState: ((LinkState) -> Unit)? = null
            override var visible: Boolean = true
            override fun configure(host: String, port: Int, token: String) {}
            override fun connect() {}
            override fun ensureConnected() {}
            override fun disconnect() {}
            override fun check() {}
            override fun networkChanged() {}
            override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement =
                if (method == "bridge/history") releaseHistory.await() else JsonObject(emptyMap())
            override suspend fun replyConfirmed(key: String, result: JsonElement, timeoutMs: Long): JsonElement = JsonObject(emptyMap())
            override fun reply(key: String, result: JsonElement) {}
        }
        val model = AppModel(scope, InMemorySettingsStore(Settings()), fakeLink)
        val initial = makeMessages(50, prefix = "curr")
        val store = ChatStore("s-older").apply {
            loading = false
            attached = true
            epoch = "e-older"
            hasMoreHistory = true
            oldestHistoryCursor = 100L
            populateStore(this, initial)
        }
        // Start unpinned at the very top so the loader row is at index 0 and the first real message has positive offset > 0
        val listState = LazyListState(0, 0)
        var pinned by mutableStateOf(false)

        val scene = ImageComposeScene(
            width = 800,
            height = 600,
            density = Density(1f),
            coroutineContext = Dispatchers.Swing,
            content = {
                val version by store.version.collectAsState()
                val items = remember(store, version) { store.displayItems() }
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalAppModel provides model,
                        LocalChatVersion provides version,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides true,
                    ) {
                        DesktopTranscript(
                            model = model, state = AppState(), store = store, items = items, listState = listState,
                            pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = 12.dp,
                            blocked = false, agentReady = true, composerEnabled = true,
                            canUndoBase = false, canForkBase = false, onUndoTarget = {},
                            onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        )
                    }
                }
            },
        )
        try {
            // Frame 0 measures the loader button + initial[0] before LaunchedEffect starts loadOlder()
            scene.draw(0L)
            val anchorBeforeLoad = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == initial[0].id }
            assertNotNull("first real row should be visible below the loader row", anchorBeforeLoad)
            val offsetBefore = anchorBeforeLoad!!.offset
            assertTrue("first real row should have positive offset below loader row (offset=$offsetBefore)", offsetBefore > 0)

            var t = pump(scene, frames = 8, startNanos = 16_000_000L)
            assertTrue("scrolling to top while unpinned should start loading older history", store.loadingMoreHistory)

            // Deliver 30 older history events from bridge/history
            releaseHistory.complete(
                buildJsonObject {
                    put("sessionId", store.sessionId)
                    put("epoch", store.epoch)
                    put("hasMore", false)
                    put("events", buildJsonArray {
                        repeat(30) { i ->
                            add(buildJsonObject {
                                put("seq", i + 1)
                                putJsonObject("update") {
                                    put("sessionUpdate", if (i % 2 == 0) "user_message_chunk" else "agent_message_chunk")
                                    put("messageId", "old-$i")
                                    putJsonObject("content") {
                                        put("type", "text")
                                        put("text", "older #$i line 1\nline 2")
                                    }
                                }
                            })
                        }
                    })
                },
            )
            t = pump(scene, frames = 12, startNanos = t)

            assertFalse("must stay unpinned after older history prepends", pinned)
            assertEquals("expected 80 total items", 80, store.displayItems().size)
            val anchorAfter = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == initial[0].id }
            assertNotNull("anchor row must remain visible after prepending older history", anchorAfter)
            assertTrue(
                "anchor row offset should stay near $offsetBefore (was ${anchorAfter!!.offset})",
                kotlin.math.abs(anchorAfter.offset - offsetBefore) <= 2,
            )
        } finally {
            scene.close()
            scope.cancel()
        }
    }
}
