package dev.leash.personal.desktop.projects

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.Settings
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectSpan
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.desktop.chat.DesktopTranscript
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.draw
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.projects.ProjectThreadStateMachine
import dev.leash.personal.ui.projects.ThreadPoint
import dev.leash.personal.ui.projects.ThreadRect
import dev.leash.personal.ui.projects.ThreadScheduleHandle
import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import org.jetbrains.skia.EncodedImageFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalComposeUiApi::class)
class ProjectThreadReturnTest {
    private class VirtualClock {
        var nowNanos: Long = 0L
        val nowSec: Double get() = nowNanos / 1_000_000_000.0

        private data class Entry(val fireAtSec: Double, var cancelled: Boolean, val action: () -> Unit)
        private val queue = mutableListOf<Entry>()

        fun schedule(delaySec: Double, action: () -> Unit): ThreadScheduleHandle {
            val e = Entry(nowSec + max(0.0, delaySec), false, action)
            queue += e
            return ThreadScheduleHandle { e.cancelled = true }
        }

        fun fireDue() {
            while (true) {
                val next = queue.filter { !it.cancelled && it.fireAtSec <= nowSec + 1e-9 }.minByOrNull { it.fireAtSec } ?: break
                queue.remove(next)
                next.action()
            }
        }
    }

    private fun makeTask(id: String, agent: String = "agy", status: ProjectTaskStatus = ProjectTaskStatus.ReadyForReview): ProjectTask =
        ProjectTask(
            id = id,
            title = "Task $id",
            agent = agent,
            sessionId = "sess-$id",
            earlier = emptyList(),
            status = status,
            statusAt = 1_700_000_000_000L,
            wait = null,
            running = false,
            step = "",
            summary = "Done",
            isolation = ProjectIsolation.Shared,
            worktree = null,
            handoff = null,
            outputs = emptyList(),
            spans = listOf(ProjectSpan(1_700_000_000_000L, 1_700_000_060_000L)),
            stats = ProjectStats(1, 2, 60_000, 1, 10, 2, 0, 0, 0),
            createdAt = 1_700_000_000_000L,
            updatedAt = 1_700_000_060_000L,
        )

    private fun makeProject(tasks: List<ProjectTask>): Project = Project(
        id = "proj-1",
        name = "LeashWindows",
        tint = ProjectTint.Indigo,
        agent = "claude",
        cwd = "C:\\repo",
        workspace = null,
        coordinator = ProjectCoordinator("coord-1", 1_700_000_000_000L, true, 0, "Working", 10_000, 200_000, false, emptyList(), null),
        tasks = tasks,
        counts = ProjectCounts(0, 0, tasks.size.toLong(), 0),
        stats = ProjectStats(1, 2, 60_000, 1, 10, 2, 0, 0, 0),
        context = ProjectContextInfo(1, 10, "", null, null),
        reports = emptyList(),
        wakes = ProjectWakes(true, 0, 12, false),
        createdAt = 1_700_000_000_000L,
        updatedAt = 1_700_000_060_000L,
    )

    private fun makeMessages(count: Int, linesPerMessage: Int = 2): List<DisplayItem> =
        List(count) { i ->
            val role = if (i % 2 == 0) MessageItem.Role.User else MessageItem.Role.Agent
            val body = (1..linesPerMessage).joinToString("\n") { line -> "msg #$i line $line" }
            val item = MessageItem(role, body, "m-$i")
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
        val wasRunning = store.running
        store.running = !wasRunning
        store.displayItems()
        store.running = wasRunning
        store.displayItems()
    }

    private fun returnEventUpdate(mid: String, events: List<Pair<String, String>>) = jsonObj(
        "sessionUpdate" to "user_message_chunk",
        "messageId" to mid,
        "content" to jsonObj("type" to "text", "text" to "Task reported back"),
        "_meta" to jsonObj(
            "leash" to jsonObj(
                "synthetic" to true,
                "project" to jsonObj(
                    "kind" to "events",
                    "events" to events.map { (tid, title) ->
                        jsonObj("taskId" to tid, "title" to title, "status" to "readyForReview")
                    },
                ),
            ),
        ),
    )

    private class ReturnHarness(
        val scope: CoroutineScope,
        val clock: VirtualClock,
        val threads: DesktopProjectThreads,
        val store: ChatStore,
        val listState: LazyListState,
        val scene: ImageComposeScene,
        val pinnedRef: () -> Boolean,
    ) {
        suspend fun stepFrame(deltaMs: Long = 16L): org.jetbrains.skia.Image {
            clock.nowNanos += deltaMs * 1_000_000L
            clock.fireDue()
            scene.draw(clock.nowNanos)
            yield()
            // Run a second pass if coroutine work (e.g. LaunchedEffect) queued state right on this tick
            clock.fireDue()
            val img = scene.render(clock.nowNanos)
            yield()
            return img
        }

        suspend fun pump(frames: Int, deltaMs: Long = 16L): org.jetbrains.skia.Image {
            lateinit var last: org.jetbrains.skia.Image
            repeat(frames) { n ->
                if (n > 0) last.close()
                last = stepFrame(deltaMs)
            }
            return last
        }

        fun dumpFrameIfRequested(prefix: String, label: String, img: org.jetbrains.skia.Image) {
            val dir = System.getenv("LEASH_DUMP_RETURN_FRAMES_DIR")?.takeIf { it.isNotBlank() } ?: return
            val outDir = File(dir).apply { mkdirs() }
            val bytes = img.encodeToData(EncodedImageFormat.PNG)?.bytes ?: return
            File(outDir, "${prefix}_${label}.png").writeBytes(bytes)
        }

        fun close() {
            scene.close()
            scope.cancel()
        }
    }

    private fun buildHarness(
        messageCount: Int,
        tasks: List<ProjectTask>,
        reduceMotion: Boolean = false,
        stageWidth: Int = 1200,
        stageHeight: Int = 650,
    ): ReturnHarness {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val clock = VirtualClock()
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val project = makeProject(tasks)
        val threads = DesktopProjectThreads(scope, clockSec = { clock.nowSec }, scheduleAfter = clock::schedule)
        val initial = makeMessages(messageCount)
        val store = ChatStore("coord-1").apply {
            loading = false
            attached = true
            populateStore(this, initial)
            onLiveProjectEvents = { sid, mid, evs -> threads.onLiveReturn(sid, mid, evs) }
        }
        val listState = LazyListState(if (initial.isNotEmpty()) initial.lastIndex else 0, Int.MAX_VALUE / 4)
        var pinned by mutableStateOf(true)

        threads.updateWorkspaceContext(
            project = project,
            tab = ProjectSideTab.Tasks,
            openTaskId = null,
            reduceMotion = reduceMotion,
            isWindowVisible = true,
            isDraggingDivider = false,
        )
        threads.machine.reportPaneViewport(ThreadRect(840f, 0f, 360f, stageHeight.toFloat()))
        tasks.forEachIndexed { idx, task ->
            threads.machine.reportRowGeometry(
                task.id,
                ProjectThreadStateMachine.RowGeometry(
                    slotFrame = ThreadRect(860f, 180f + idx * 72f, 320f, 64f),
                    naturalHeight = 64f,
                    iconOffset = TaskRowIconCenterOffset,
                ),
            )
        }

        val scene = ImageComposeScene(
            width = stageWidth,
            height = stageHeight,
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
                        LocalReduceMotion provides reduceMotion,
                        LocalProjectThreads provides threads,
                    ) {
                        Box(
                            Modifier
                                .fillMaxSize()
                                .background(Leash.colors.bgRaised)
                                .onGloballyPositioned { coords ->
                                    threads.updateStageMetrics(
                                        originInRootPx = coords.positionInRoot(),
                                        widthPx = coords.size.width.toFloat(),
                                        heightPx = coords.size.height.toFloat(),
                                        density = 1f,
                                    )
                                },
                        ) {
                            Row(Modifier.fillMaxSize()) {
                                Box(Modifier.weight(1f).fillMaxHeight()) {
                                    DesktopTranscript(
                                        model = model,
                                        state = AppState(),
                                        store = store,
                                        items = items,
                                        listState = listState,
                                        pinned = pinned,
                                        onPinnedChange = {
                                            pinned = it
                                            threads.reportTranscriptPinned(it)
                                        },
                                        scrollToEndTick = 0,
                                        bottomInset = 24.dp,
                                        blocked = false,
                                        agentReady = true,
                                        composerEnabled = true,
                                        canUndoBase = false,
                                        canForkBase = false,
                                        onUndoTarget = {},
                                        onForkAnswer = { _, _ -> },
                                        onOpenSubagent = {},
                                        onStarter = {},
                                    )
                                }
                                Box(Modifier.width(360.dp).fillMaxHeight().background(Leash.colors.bgSunken))
                            }
                            DesktopProjectThreadCanvas(threads = threads)
                        }
                    }
                }
            },
        )
        return ReturnHarness(scope, clock, threads, store, listState, scene, pinnedRef = { pinned })
    }

    @Test
    fun returningThreadLandsBeforeTranscriptMakesRoomWhenPinned() = runBlocking(Dispatchers.Swing) {
        val t1 = makeTask("t1", agent = "agy")
        val h = buildHarness(messageCount = 60, tasks = listOf(t1))
        try {
            h.pump(frames = 8)
            assertTrue("must start pinned", h.pinnedRef())
            assertTrue("transcript must fill viewport and scroll", h.listState.canScrollBackward)

            val prevItemBefore = h.listState.layoutInfo.visibleItemsInfo.last()
            val prevKey = prevItemBefore.key
            val prevOffsetBefore = prevItemBefore.offset
            val contentBottomLimit = h.listState.layoutInfo.viewportEndOffset - h.listState.layoutInfo.afterContentPadding
            val prevBottomBefore = prevItemBefore.offset + prevItemBefore.size
            assertTrue(
                "last message should rest at contentBottomLimit before return (bottom=$prevBottomBefore limit=$contentBottomLimit)",
                abs(prevBottomBefore - contentBottomLimit) <= 2,
            )

            // Deliver live return note card
            h.store.ingest(
                100,
                returnEventUpdate("ret-pinned", listOf("t1" to "Fix return thread animation")),
                live = true,
            )
            val cardKey = h.store.displayItems().last().id
            val startImg = h.stepFrame(16L)
            h.dumpFrameIfRequested("pinned", "01_start", startImg)

            val flight = h.threads.activeFlights.firstOrNull()
            assertNotNull("returning flight must launch", flight)
            val landingSec = flight!!.launchedAtSec + flight.delaySec + flight.flight.landingTime
            val p3 = flight.flight.curve.p3

            // Condition 1: Step frame by frame until just before the thread head reaches the card.
            // Slot must be 0 high (including spacing) and NOTHING in the transcript may move.
            var lastPreArrivalImg = startImg
            while (h.clock.nowSec + 0.016 < landingSec - 0.004) {
                val img = h.stepFrame(16L)
                lastPreArrivalImg = img
                val visible = h.listState.layoutInfo.visibleItemsInfo
                val prevNow = visible.firstOrNull { it.key == prevKey }
                assertNotNull("previous message must stay visible before arrival", prevNow)
                assertEquals(
                    "Condition 1: previous item must NOT move before thread lands (t=${h.clock.nowSec}, land=$landingSec)",
                    prevOffsetBefore,
                    prevNow!!.offset,
                )
                val cardNow = visible.firstOrNull { it.key == cardKey }
                if (cardNow != null) {
                    assertEquals(
                        "Condition 1: card slot must be 0 high before thread lands (t=${h.clock.nowSec})",
                        0,
                        cardNow.size,
                    )
                }
                assertTrue("Condition 4: must stay pinned before arrival", h.pinnedRef())
            }
            h.dumpFrameIfRequested("pinned", "02_just_before_arrival", lastPreArrivalImg)

            // Step to arrival frame
            val arrivalImg = h.stepFrame(24L)
            h.dumpFrameIfRequested("pinned", "03_arrival", arrivalImg)

            // Condition 2 & 4: Step through opening (~0.26s) and verify monotonic opening,
            // pinned bottom stays fixed (no flicker / up-and-down), and prevItem moves up monotonically.
            var maxCardSize = 0
            var minPrevOffset = prevOffsetBefore
            var dumpedHalf = false
            val openEndSec = landingSec + 0.45
            while (h.clock.nowSec < openEndSec) {
                val img = h.stepFrame(16L)
                val elapsedAfterLand = h.clock.nowSec - landingSec
                if (!dumpedHalf && elapsedAfterLand >= 0.08) {
                    h.dumpFrameIfRequested("pinned", "04_half_open", img)
                    dumpedHalf = true
                }
                assertTrue("Condition 4: must remain pinned during opening", h.pinnedRef())
                val visible = h.listState.layoutInfo.visibleItemsInfo
                val cardInfo = visible.firstOrNull { it.key == cardKey }
                assertNotNull("card must be visible while opening", cardInfo)
                assertTrue(
                    "card height must grow monotonically without overshoot (cur=${cardInfo!!.size}, prevMax=$maxCardSize)",
                    cardInfo.size >= maxCardSize,
                )
                maxCardSize = cardInfo.size

                val cardBottom = cardInfo.offset + cardInfo.size
                assertTrue(
                    "Condition 4: card bottom must stay pinned at contentBottomLimit without up-and-down (bottom=$cardBottom, limit=$contentBottomLimit, t=$elapsedAfterLand)",
                    abs(cardBottom - contentBottomLimit) <= 2,
                )

                val prevNow = visible.firstOrNull { it.key == prevKey }
                if (prevNow != null) {
                    assertTrue(
                        "previous item must move monotonically upward as slot opens (cur=${prevNow.offset}, prevMin=$minPrevOffset)",
                        prevNow.offset <= minPrevOffset + 1,
                    )
                    minPrevOffset = minOf(minPrevOffset, prevNow.offset)
                }
            }
            val endImg = h.pump(frames = 6)
            h.dumpFrameIfRequested("pinned", "05_end", endImg)

            // Final verification: card is open at full height and thread endpoint meets the card's right edge
            val finalCard = h.listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == cardKey }
            assertNotNull("final card must be visible", finalCard)
            assertTrue("final card must have full height (> 50px, was ${finalCard!!.size})", finalCard.size > 50)
            assertTrue("must end pinned at exact bottom", h.pinnedRef() && !h.listState.canScrollForward)

            // Stage Y of the card (LazyColumn top padding is 16dp; card top gap is 24dp)
            val beforePad = h.listState.layoutInfo.beforeContentPadding
            val finalSlotStageTop = finalCard.offset + beforePad
            val finalCardStageTop = finalSlotStageTop + 24f
            val finalCardStageBottom = finalSlotStageTop + finalCard.size.toFloat()
            val readingLeft = max(24f, (840f - 780f) / 2f)
            val expectedRightEdge = readingLeft + 780f + 1f
            assertTrue(
                "Condition 3: thread end X (${p3.x}) must meet card right edge ($expectedRightEdge)",
                abs(p3.x - expectedRightEdge) <= 2f,
            )
            assertTrue(
                "Condition 3: thread end Y (${p3.y}) must lie on the card's right edge [$finalCardStageTop, $finalCardStageBottom]",
                p3.y in (finalCardStageTop - 1f)..(finalCardStageBottom + 1f),
            )
        } finally {
            h.close()
        }
    }

    @Test
    fun returningThreadLandsBeforeTranscriptMakesRoomWhenShort() = runBlocking(Dispatchers.Swing) {
        val t1 = makeTask("t1", agent = "claude")
        val h = buildHarness(messageCount = 3, tasks = listOf(t1))
        try {
            h.pump(frames = 8)
            assertTrue("short transcript must start pinned", h.pinnedRef())
            assertTrue("short transcript must fit viewport without scrolling", !h.listState.canScrollBackward && !h.listState.canScrollForward)

            val offsetsBefore = h.listState.layoutInfo.visibleItemsInfo.associate { it.key to it.offset }

            h.store.ingest(
                100,
                returnEventUpdate("ret-short", listOf("t1" to "Short transcript return")),
                live = true,
            )
            val cardKey = h.store.displayItems().last().id
            val startImg = h.stepFrame(16L)
            h.dumpFrameIfRequested("short", "01_start", startImg)

            val flight = h.threads.activeFlights.firstOrNull()
            assertNotNull("returning flight must launch in short transcript", flight)
            val landingSec = flight!!.launchedAtSec + flight.delaySec + flight.flight.landingTime
            val p3 = flight.flight.curve.p3

            // Condition 1: Before arrival, card slot is 0 high and existing items stay still
            var lastPreArrivalImg = startImg
            while (h.clock.nowSec + 0.016 < landingSec - 0.004) {
                lastPreArrivalImg = h.stepFrame(16L)
                val visible = h.listState.layoutInfo.visibleItemsInfo
                for ((k, expectedOffset) in offsetsBefore) {
                    assertEquals(
                        "Condition 1 (short): item $k must not move before landing",
                        expectedOffset,
                        visible.first { it.key == k }.offset,
                    )
                }
                val cardNow = visible.firstOrNull { it.key == cardKey }
                if (cardNow != null) {
                    assertEquals("Condition 1 (short): card slot must be 0 high before landing", 0, cardNow.size)
                }
            }
            h.dumpFrameIfRequested("short", "02_just_before_arrival", lastPreArrivalImg)

            val arrivalImg = h.stepFrame(24L)
            h.dumpFrameIfRequested("short", "03_arrival", arrivalImg)

            // During opening: grows downward, items above never move, height grows monotonically
            var maxCardSize = 0
            var dumpedHalf = false
            val openEndSec = landingSec + 0.45
            while (h.clock.nowSec < openEndSec) {
                val img = h.stepFrame(16L)
                if (!dumpedHalf && h.clock.nowSec - landingSec >= 0.08) {
                    h.dumpFrameIfRequested("short", "04_half_open", img)
                    dumpedHalf = true
                }
                val visible = h.listState.layoutInfo.visibleItemsInfo
                for ((k, expectedOffset) in offsetsBefore) {
                    assertEquals(
                        "Condition 3 (short): existing item $k must stay put while card grows downward",
                        expectedOffset,
                        visible.first { it.key == k }.offset,
                    )
                }
                val cardInfo = visible.firstOrNull { it.key == cardKey }
                assertNotNull(cardInfo)
                assertTrue("card height must grow monotonically (cur=${cardInfo!!.size}, prevMax=$maxCardSize)", cardInfo.size >= maxCardSize)
                maxCardSize = cardInfo.size
            }
            val endImg = h.pump(frames = 6)
            h.dumpFrameIfRequested("short", "05_end", endImg)

            val finalCard = h.listState.layoutInfo.visibleItemsInfo.first { it.key == cardKey }
            assertTrue("final card must have full height (> 50px, was ${finalCard.size})", finalCard.size > 50)
            val beforePad = h.listState.layoutInfo.beforeContentPadding
            val finalSlotStageTop = finalCard.offset + beforePad
            val finalCardStageTop = finalSlotStageTop + 24f
            val finalCardStageBottom = finalSlotStageTop + finalCard.size.toFloat()
            val readingLeft = max(24f, (840f - 780f) / 2f)
            val expectedRightEdge = readingLeft + 780f + 1f
            assertTrue(
                "Condition 3 (short): thread end X (${p3.x}) must meet card right edge ($expectedRightEdge)",
                abs(p3.x - expectedRightEdge) <= 2f,
            )
            assertTrue(
                "Condition 3 (short): thread end Y (${p3.y}) must lie on the card's right edge [$finalCardStageTop, $finalCardStageBottom]",
                p3.y in (finalCardStageTop - 1f)..(finalCardStageBottom + 1f),
            )
        } finally {
            h.close()
        }
    }

    @Test
    fun interruptionSnapsCollapsedCardToFullHeightAtOnce() = runBlocking(Dispatchers.Swing) {
        val t1 = makeTask("t1", agent = "agy")
        val h = buildHarness(messageCount = 60, tasks = listOf(t1))
        try {
            h.pump(frames = 8)
            h.store.ingest(100, returnEventUpdate("ret-int", listOf("t1" to "Interrupted return")), live = true)
            val cardKey = h.store.displayItems().last().id
            h.pump(frames = 4) // mid-flight, card still collapsed
            val beforeInterrupt = h.listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == cardKey }
            assertEquals("card should be collapsed mid-flight", 0, beforeInterrupt?.size ?: 0)

            h.threads.interrupt()
            h.stepFrame(16L)
            val afterInterrupt = h.listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == cardKey }
            assertNotNull("card must be visible immediately after interrupt", afterInterrupt)
            assertTrue("Condition 4: card must stand at full height at once after interrupt (size=${afterInterrupt!!.size})", afterInterrupt.size > 50)
            assertTrue("flights must clear on interrupt", h.threads.activeFlights.isEmpty())
        } finally {
            h.close()
        }
    }

    @Test
    fun multipleTasksInOneCardOpenOnceAndAllLandOnCardEdge() = runBlocking(Dispatchers.Swing) {
        val tasks = listOf(makeTask("t1", "claude"), makeTask("t2", "codex"), makeTask("t3", "agy"))
        val h = buildHarness(messageCount = 60, tasks = tasks)
        try {
            h.pump(frames = 8)
            h.store.ingest(
                100,
                returnEventUpdate(
                    "ret-multi",
                    listOf("t1" to "First task", "t2" to "Second task", "t3" to "Third task"),
                ),
                live = true,
            )
            val cardKey = h.store.displayItems().last().id
            h.stepFrame(16L)

            val flights = h.threads.activeFlights.toList()
            assertEquals("expected 3 returning flights", 3, flights.size)
            val firstLanding = flights.minOf { it.launchedAtSec + it.delaySec + it.flight.landingTime }

            while (h.clock.nowSec + 0.016 < firstLanding - 0.004) {
                h.stepFrame(16L)
                val c = h.listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == cardKey }
                assertEquals("card stays 0 high until FIRST thread arrives", 0, c?.size ?: 0)
            }

            var prevSize = 0
            while (h.clock.nowSec < firstLanding + 0.70) {
                h.stepFrame(16L)
                val c = h.listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == cardKey }
                assertNotNull(c)
                assertTrue("Condition 5: card opens once without collapsing again (cur=${c!!.size}, prev=$prevSize)", c.size >= prevSize)
                prevSize = c.size
            }

            val finalCard = h.listState.layoutInfo.visibleItemsInfo.first { it.key == cardKey }
            val beforePad = h.listState.layoutInfo.beforeContentPadding
            val finalCardStageTop = finalCard.offset + beforePad + 24f
            val finalCardStageBottom = finalCard.offset + beforePad + finalCard.size.toFloat()
            val readingLeft = max(24f, (840f - 780f) / 2f)
            val expectedRightEdge = readingLeft + 780f + 1f
            flights.forEachIndexed { idx, f ->
                val p3 = f.flight.curve.p3
                assertTrue("flight #$idx X (${p3.x}) must meet right edge ($expectedRightEdge)", abs(p3.x - expectedRightEdge) <= 2f)
                assertTrue(
                    "Condition 5: flight #$idx Y (${p3.y}) must land on card's real edge [$finalCardStageTop, $finalCardStageBottom]",
                    p3.y in (finalCardStageTop - 1f)..(finalCardStageBottom + 1f),
                )
            }
        } finally {
            h.close()
        }
    }

    @Test
    fun reduceMotionCardOpensAtFullHeightWithNoFlight() = runBlocking(Dispatchers.Swing) {
        val t1 = makeTask("t1", agent = "agy")
        val h = buildHarness(messageCount = 60, tasks = listOf(t1), reduceMotion = true)
        try {
            h.pump(frames = 8)
            h.store.ingest(100, returnEventUpdate("ret-rm", listOf("t1" to "Reduce motion task")), live = true)
            val cardKey = h.store.displayItems().last().id
            h.stepFrame(16L)

            assertTrue("Condition 6: reduce motion must launch zero flights", h.threads.activeFlights.isEmpty())
            val cardInfo = h.listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == cardKey }
            assertNotNull(cardInfo)
            assertTrue("Condition 6: reduce motion card must stand at full height immediately (size=${cardInfo!!.size})", cardInfo.size > 50)
        } finally {
            h.close()
        }
    }
}
