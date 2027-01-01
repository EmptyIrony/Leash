package dev.leash.personal.desktop.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerButtons
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerKeyboardModifiers
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.MessageItem
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.chat.CodeText
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.ShellOutputView
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.components.CodeBlock
import dev.leash.personal.ui.design.components.DiffBlock
import dev.leash.personal.ui.design.components.DiffLineModel
import dev.leash.personal.ui.markdown.MarkdownView
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.EncodedImageFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Wide tables, code blocks, diffs and output boxes on the desktop show a horizontal scrollbar inside the card below the
 * content, scroll with Shift+wheel / sideways wheel / trackpad while leaving vertical wheel to the transcript, never jump
 * on the first frame or when fitting, do not select text when the scrollbar is dragged, and keep the transcript pinned.
 */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
class DesktopHorizontalScrollTest {

    /** Requirement 1: 3-column wide Chinese table at 460 dp has a visible scrollbar below text that drags and clicks. */
    @Test
    fun wideChineseTableAt460DpShowsScrollbarThatDragsAndClicksWithoutCoveringText() = chat(
        answer(WIDE_CHINESE_TABLE),
        width = NARROW_WIDTH,
        height = 560,
    ) {
        val rowInfo = list.layoutInfo.visibleItemsInfo.single()
        val topPad = list.layoutInfo.beforeContentPadding.toFloat()
        val cardTop = topPad + rowInfo.offset
        val cardBottom = cardTop + rowInfo.size
        val bmp = Bitmap.makeFromImage(scene.render(t))

        // Find the bottom of the last row's text so we can verify the scrollbar sits cleanly below it.
        val lastRowY = end("手机端保持触摸滑动不受桌面改动影响并且不增加额外占位").y
        val barCenterY = cardBottom - 8f
        assertTrue(
            "scrollbar center ($barCenterY) must sit below the last row text ($lastRowY) without covering it",
            barCenterY > lastRowY + 14f,
        )

        // Inside the card above the bottom border, a visible thumb contrasts with the card background.
        val cardBg = bmp.getColor(NARROW_WIDTH / 2, (cardBottom - 3f).toInt())
        val thumbRange = thumbPixelRange(bmp, barCenterY.toInt(), CARD_LEFT + 6, NARROW_WIDTH - CARD_LEFT - 6, cardBg)
        assertTrue("wide table must draw a visible horizontal scrollbar thumb at y=${barCenterY.toInt()}", thumbRange != null)
        val thumb = thumbRange!!
        assertTrue("thumb must start near the left side of the track (got $thumb)", thumb.first < NARROW_WIDTH / 3)
        assertTrue("thumb must be narrower than the track so room remains to scroll (got $thumb)", thumb.last < NARROW_WIDTH - CARD_LEFT - 30)

        // Dragging the thumb to the right scrolls the rightmost column leftward into view.
        val col3Before = start("回归验证、边界测试与注意事项完整说明").x
        assertTrue("third column starts clipped past the 460 dp card right edge (x=$col3Before)", col3Before > NARROW_WIDTH - CARD_LEFT)
        val thumbMid = Offset((thumb.first + thumb.last) / 2f, barCenterY)
        drag(thumbMid, Offset(NARROW_WIDTH - CARD_LEFT - 20f, barCenterY))
        frames(8)
        val col3AfterDrag = start("回归验证、边界测试与注意事项完整说明").x
        assertTrue("dragging the scrollbar thumb must scroll the table right ($col3Before -> $col3AfterDrag)", col3AfterDrag < col3Before - 120f)

        // Clicking in the track to the left of the thumb scrolls the table back toward the left.
        click(Offset(CARD_LEFT + 20f, barCenterY))
        frames(10)
        val col3AfterTrackLeft = start("回归验证、边界测试与注意事项完整说明").x
        assertTrue("clicking the track to the left of the thumb must scroll left ($col3AfterDrag -> $col3AfterTrackLeft)", col3AfterTrackLeft > col3AfterDrag + 40f)

        // Clicking in the track to the right of the thumb scrolls the table right again.
        click(Offset(NARROW_WIDTH - CARD_LEFT - 20f, barCenterY))
        frames(10)
        val col3AfterTrackRight = start("回归验证、边界测试与注意事项完整说明").x
        assertTrue("clicking the track to the right of the thumb must scroll right ($col3AfterTrackLeft -> $col3AfterTrackRight)", col3AfterTrackRight < col3AfterTrackLeft - 40f)
    }

    /** Requirement 2: Shift+wheel and sideways wheel scroll the table; ordinary vertical wheel scrolls the transcript. */
    @Test
    fun shiftWheelAndHorizontalWheelScrollTableWhileVerticalWheelScrollsTranscript() {
        val history = (0 until 24).map { i ->
            val role = if (i % 2 == 0) MessageItem.Role.User else MessageItem.Role.Agent
            val item = MessageItem(role, "历史消息第 $i 条\n用于让会话列表本身可以上下滚动。", "h-$i")
            if (role == MessageItem.Role.User) DisplayItem.User(item) else DisplayItem.Answer(item)
        }
        chat(*(history + answer(WIDE_CHINESE_TABLE, "a-table")).toTypedArray(), width = NARROW_WIDTH, height = 560) {
            assertTrue("starts pinned", pinned)
            assertFalse("starts at bottom", list.canScrollForward)
            val overTable = Offset(NARROW_WIDTH / 2f, middle("桌面端会话记录列表组件与滚动容器").y)
            val col3Initial = start("回归验证、边界测试与注意事项完整说明").x

            // Shift + vertical wheel scrolls the table horizontally without moving the transcript vertically.
            val beforeVertical = list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset
            scene.sendPointerEvent(
                PointerEventType.Scroll, overTable, scrollDelta = Offset(0f, 1f),
                keyboardModifiers = PointerKeyboardModifiers(isShiftPressed = true), timeMillis = t / 1_000_000L,
            )
            frames(8)
            val col3AfterShift = start("回归验证、边界测试与注意事项完整说明").x
            assertTrue("Shift+wheel must scroll the wide table right ($col3Initial -> $col3AfterShift)", col3AfterShift < col3Initial - 40f)
            assertEquals("Shift+wheel over a wide table must not scroll the transcript vertically", beforeVertical, list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset)
            assertTrue("transcript stays pinned after Shift+wheel", pinned)

            // Horizontal wheel (tilting wheel / AWT sideways wheel / touchpad swipe) scrolls right and back left.
            repeat(2) {
                scene.sendPointerEvent(PointerEventType.Scroll, overTable, scrollDelta = Offset(1.5f, 0f), timeMillis = t / 1_000_000L)
                frames(8)
            }
            val col3AfterHRight = start("回归验证、边界测试与注意事项完整说明").x
            assertTrue("horizontal wheel right must scroll further right ($col3AfterShift -> $col3AfterHRight)", col3AfterHRight < col3AfterShift - 20f)

            repeat(4) {
                scene.sendPointerEvent(PointerEventType.Scroll, overTable, scrollDelta = Offset(-2f, 0f), timeMillis = t / 1_000_000L)
                frames(8)
            }
            val col3AfterHLeft = start("回归验证、边界测试与注意事项完整说明").x
            assertTrue("horizontal wheel left must scroll back left ($col3AfterHRight -> $col3AfterHLeft)", col3AfterHLeft > col3AfterHRight + 40f)
            assertTrue("transcript stays pinned after horizontal wheel", pinned)

            // Compose takes what the wheel does next for the sideways movement until that has ended, which it measures in real time.
            delay(300)

            // Ordinary vertical wheel over the wide table still scrolls the conversation vertically and leaves table x alone.
            val col3BeforeVert = start("回归验证、边界测试与注意事项完整说明").x
            repeat(4) {
                scene.sendPointerEvent(PointerEventType.Scroll, overTable, scrollDelta = Offset(0f, -4f), timeMillis = t / 1_000_000L)
                frames(8)
            }
            assertFalse("ordinary vertical wheel over the table must scroll and unpin the transcript", pinned)
            assertTrue("transcript must have scrolled upward", list.canScrollForward)
            place("回归验证、边界测试与注意事项完整说明")?.let { (p, _) ->
                assertEquals("ordinary vertical wheel must not scroll the table horizontally", col3BeforeVert, p.x, 1f)
            }
        }
    }

    /** Requirement 3: Fitting tables have no scrollbar or extra room, no Frame-0 flash/jump, and streaming widens calmly. */
    @Test
    fun fittingTableHasNoScrollbarNoFirstFrameJumpAndStreamingStaysCalm() {
        runBlocking(Dispatchers.Swing) {
            // 1. Fitting table: identical on frame 0 and frame 2, and shorter than an overflowing table with the same row count.
            val fit = measureCardFrames(NARROW_WIDTH) { MarkdownView(FITTING_TABLE, onOpenFile = {}) }
            assertEquals("fitting table must not change between frame 0 and settled frame", 0, diffPixels(fit.frame0, fit.frame2))
            assertEquals("fitting table height must be settled from frame 0", fit.height0, fit.height2)

            // 2. Finished wide 3-column Chinese table: settled height from frame 0 (no 1-frame height jump).
            val wide = measureCardFrames(NARROW_WIDTH) { MarkdownView(WIDE_CHINESE_TABLE, onOpenFile = {}) }
            assertEquals("wide table height must be settled from frame 0", wide.height0, wide.height2)
            // Same 1 header + 1 single-line row (no cell wrapping): wide version must be taller by the exact scrollbar strip.
            val oneRowFit = measureCardFrames(NARROW_WIDTH) {
                MarkdownView("| C1 | C2 | C3 |\n|---|---|---|\n| a | b | c |", onOpenFile = {})
            }
            val oneRowWide = measureCardFrames(NARROW_WIDTH) {
                MarkdownView(
                    "| C1 | C2 | C3 | C4 | C5 | C6 | C7 |\n|---|---|---|---|---|---|---|\n| a | b | c | d | e | f | g |",
                    onOpenFile = {},
                )
            }
            val fitBg = oneRowFit.frame2.getColor(CARD_LEFT + 4, 12 + oneRowFit.height2 - 8)
            assertNull(
                "fitting table must draw no scrollbar at the bottom",
                findScrollbarY(oneRowFit.frame2, 12 + oneRowFit.height2 - 16, 12 + oneRowFit.height2 - 1, CARD_LEFT + 6, NARROW_WIDTH - CARD_LEFT - 6, fitBg),
            )
            val wideBg = oneRowWide.frame2.getColor(CARD_LEFT + 4, 12 + oneRowWide.height2 - 24)
            assertTrue(
                "wide table must draw a scrollbar at the bottom",
                findScrollbarY(oneRowWide.frame2, 12 + oneRowWide.height2 - 18, 12 + oneRowWide.height2 - 1, CARD_LEFT + 6, NARROW_WIDTH - CARD_LEFT - 6, wideBg) != null,
            )
            assertEquals(
                "wide 1-row table must add exactly the 14 dp scrollbar strip height over fitting 1-row table",
                oneRowFit.height2 + 14,
                oneRowWide.height2,
            )
            assertEquals("fitting 1-row table has no frame-0 flash", 0, diffPixels(oneRowFit.frame0, oneRowFit.frame2))
            assertEquals("wide 1-row table height settled from frame 0", oneRowWide.height0, oneRowWide.height2)
        }

        // 3. Streaming table that starts narrow (fits) and becomes wide when later rows arrive: never shrinks, widens at most once.
        val doc = """
            | 列 | 说明 | 备注 |
            |---|---|---|
            | a | 短 | ok |
            | b | ${"这一行包含非常长的中文说明用来触发列宽重新分配并超过四百六十像素宽度的容器区域".repeat(2)} | ${"这是第三列的超长中文备注说明内容用于确认滚动条只出现一次".repeat(2)} |
            | c | ${"再追加一行同样较长的中文内容确认后续流式输出不会再次跳动高度".repeat(2)} | 完成 |
        """.trimIndent()
        val growing = MessageItem(MessageItem.Role.Agent, doc.take(1), "a-stream")
        chat(user("对比一下"), DisplayItem.Answer(growing), width = NARROW_WIDTH, height = 600, running = true, motion = false) {
            val heights = mutableListOf<Int>()
            var fed = 1
            while (fed < doc.length) {
                fed = (fed + 12).coerceAtMost(doc.length)
                growing.text = doc.substring(0, fed)
                version++
                frames(2)
                list.layoutInfo.visibleItemsInfo.lastOrNull { it.index == 1 }?.let { heights += it.size }
            }
            store.running = false
            version++
            frames(20)
            list.layoutInfo.visibleItemsInfo.lastOrNull { it.index == 1 }?.let { heights += it.size }
            val shrinks = heights.zipWithNext().filter { (a, b) -> b < a }
            assertEquals("streaming table that becomes wide must never shrink in height", emptyList<Pair<Int, Int>>(), shrinks)
            assertTrue("streaming table must stay pinned to end", pinned)
            assertFalse("streaming table must stay at bottom", list.canScrollForward)
        }
    }

    /** Requirement 4: Dragging the scrollbar selects no text; cross-message selection works; edge drag scrolls table along. */
    @Test
    fun scrollbarDragSelectsNoTextAndEdgeDragScrollsWideTableAlong() = chat(
        answer("表格之前的段落文字。\n\n$WIDE_CHINESE_TABLE\n\n表格之后的结尾段落。"),
        width = NARROW_WIDTH,
        height = 700,
    ) {
        // Locate the table card's scrollbar below the tallest cell of its last row (columns may wrap to different line counts)
        // and above the paragraph that follows the card.
        val lastRowBottom = maxOf(
            bounds("代码块差异对比与命令输出展示卡片").bottom,
            bounds("统一通过共享组件接入桌面端横向滚动条支持避免各处重复实现").bottom,
            bounds("手机端保持触摸滑动不受桌面改动影响并且不增加额外占位").bottom,
        )
        val afterTop = bounds("表格之后的结尾段落。").top
        val bmp = Bitmap.makeFromImage(scene.render(t))
        val cardBg = bmp.getColor(CARD_LEFT + 4, (lastRowBottom + 2f).toInt())
        val barY = findScrollbarY(
            bmp,
            (lastRowBottom + 1f).toInt(),
            (afterTop - 2f).toInt(),
            CARD_LEFT + 6,
            NARROW_WIDTH - CARD_LEFT - 6,
            cardBg,
        )
        assertTrue("must find the table's horizontal scrollbar below its last row", barY != null)
        val thumb = thumbPixelRange(bmp, barY!!, CARD_LEFT + 6, NARROW_WIDTH - CARD_LEFT - 6, cardBg)!!

        // 1. Dragging the scrollbar thumb scrolls the table and selects NO text.
        val col3Before = start("回归验证、边界测试与注意事项完整说明").x
        drag(Offset((thumb.first + thumb.last) / 2f, barY.toFloat()), Offset(NARROW_WIDTH - CARD_LEFT - 20f, barY.toFloat()))
        frames(6)
        assertTrue("thumb drag moved the table", start("回归验证、边界测试与注意事项完整说明").x < col3Before - 120f)
        assertNull("dragging the horizontal scrollbar must select no text", copy())
        assertTrue("composer keeps focus when scrollbar is dragged", composerFocused)

        // Scroll back to the start for selection tests.
        drag(Offset(NARROW_WIDTH - CARD_LEFT - 30f, barY.toFloat()), Offset(CARD_LEFT + 20f, barY.toFloat()))
        frames(6)
        assertNull("dragging back still selects no text", copy())

        // 2. Selecting text across the whole message (above, wide table, below) works as before with tabs.
        drag(start("表格之前的段落文字"), end("表格之后的结尾段落。"))
        val copiedAll = copy()
        assertTrue("cross-block selection must start before the table (got $copiedAll)", copiedAll?.startsWith("表格之前的段落文字。") == true)
        assertTrue(
            "cross-block selection must contain table cells separated by tabs (got $copiedAll)",
            copiedAll?.contains("桌面端会话记录列表组件与滚动容器\t负责渲染多条消息并保持底部跟随与滚轮响应和布局稳定\t在窄窗口中需要完整阅读所有列并且支持鼠标滚轮与滑块拖动") == true,
        )
        assertTrue("cross-block selection must end after the table (got $copiedAll)", copiedAll?.endsWith("表格之后的结尾段落。") == true)

        // 3. Dragging a selection from column 1 to the table's right edge scrolls the table right and selects into column 3.
        val startCell = start("桌面端会话记录列表组件与滚动容器")
        val col3StartBeforeEdgeDrag = start("回归验证、边界测试与注意事项完整说明").x
        t += 1_000_000_000L
        press(startCell)
        val rightEdge = Offset((NARROW_WIDTH - CARD_LEFT - 2).toFloat(), startCell.y)
        moveTo(startCell, rightEdge, steps = 4)
        repeat(60) {
            event(PointerEventType.Move, rightEdge, primary = true)
            frames(2)
        }
        release(rightEdge)
        val col3AfterEdgeDrag = start("回归验证、边界测试与注意事项完整说明").x
        assertTrue("dragging selection to the table's right edge must scroll it right ($col3StartBeforeEdgeDrag -> $col3AfterEdgeDrag)", col3AfterEdgeDrag < col3StartBeforeEdgeDrag - 120f)
        val copiedRow = copy()
        assertTrue("edge-drag selection must include column 1 and extend into column 3 (got $copiedRow)", copiedRow != null && copiedRow.contains("桌面端会话记录列表组件") && copiedRow.contains("在窄窗口中"))

        // 4. Dragging a selection from column 3 back to the table's left edge scrolls the table left.
        val col3Cell = start("在窄窗口中需要完整阅读所有列并且支持鼠标滚轮与滑块拖动")
        val col3BeforeLeftDrag = start("回归验证、边界测试与注意事项完整说明").x
        t += 1_000_000_000L
        press(col3Cell)
        val leftEdge = Offset((CARD_LEFT + 2).toFloat(), col3Cell.y)
        moveTo(col3Cell, leftEdge, steps = 4)
        repeat(60) {
            event(PointerEventType.Move, leftEdge, primary = true)
            frames(2)
        }
        release(leftEdge)
        val col3AfterLeftDrag = start("回归验证、边界测试与注意事项完整说明").x
        assertTrue("dragging selection to the table's left edge must scroll it left ($col3BeforeLeftDrag -> $col3AfterLeftDrag)", col3AfterLeftDrag > col3BeforeLeftDrag + 120f)
    }

    /** A path is drawn with unseen characters at which its lines may end; scrolled sideways it is still found, opened and copied as written. */
    @Test
    fun aPathInAWideTableIsOpenedAndCopiedAsWrittenAfterScrollingSideways() {
        val path = """C:\Projects\notes\src\main\kotlin\export\MarkdownExporter.kt"""
        chat(
            answer("| 模块 | 说明 | 文件 |\n|---|---|---|\n| 桌面端会话记录列表组件与滚动容器 | 负责渲染多条消息并保持底部跟随与滚轮响应和布局稳定 | `$path` |"),
            width = NARROW_WIDTH,
            height = 560,
        ) {
            val before = start("MarkdownExporter.kt").x
            val from = start("桌面端会话记录列表组件与滚动容器")
            t += 1_000_000_000L
            press(from)
            val edge = Offset((NARROW_WIDTH - CARD_LEFT - 2).toFloat(), from.y)
            moveTo(from, edge, steps = 4)
            repeat(60) {
                event(PointerEventType.Move, edge, primary = true)
                frames(2)
            }
            release(edge)
            assertTrue("the table went along ($before -> ${start("MarkdownExporter.kt").x})", start("MarkdownExporter.kt").x < before - 60f)
            assertFalse("no unseen characters are copied", copy().orEmpty().any { it.category == CharCategory.FORMAT })

            drag(start("C:\\Projects"), end("MarkdownExporter.kt"))
            assertEquals(path, copy())
            assertEquals("a drag opens nothing", emptyList<String>(), opened)
            click(middle("MarkdownExporter.kt"))
            assertEquals(listOf(path), opened)
        }
    }

    /** Requirement 5: CodeBlock, DiffBlock, ShellOutputView and CodeText all share the horizontal scrollbar behavior. */
    @Test
    fun codeBlockDiffAndOutputBoxesShareHorizontalScrollbar() {
        val longLine = "val veryLongIdentifierForHorizontalScrollCheck = " + (1..8).joinToString(" + ") { "segment_$it" }
        val boxes = listOf<Pair<String, @Composable (Boolean) -> Unit>>(
            "CodeBlock" to { wide ->
                CodeBlock(if (wide) "$longLine\nprintln(veryLongIdentifierForHorizontalScrollCheck)" else "val x = 1\nprintln(x)", language = "kotlin")
            },
            "DiffBlock" to { wide ->
                DiffBlock(
                    path = "src/Main.kt", adds = 1, dels = 1,
                    lines = listOf(
                        DiffLineModel.Del(if (wide) "old: $longLine" else "old: 1"),
                        DiffLineModel.Add(if (wide) "new: $longLine" else "new: 2"),
                    ),
                )
            },
            "ShellOutputView" to { wide ->
                ShellOutputView(stdout = if (wide) longLine else "ok", stderr = "", exitCode = 0)
            },
            "CodeText" to { wide ->
                CodeText(if (wide) longLine else "short output")
            },
        )
        runBlocking(Dispatchers.Swing) {
            for ((name, box) in boxes) {
                val fit = measureCardFrames(NARROW_WIDTH) { box(false) }
                val wide = measureCardFrames(NARROW_WIDTH) { box(true) }
                assertEquals("$name fitting must not flash on frame 0", 0, diffPixels(fit.frame0, fit.frame2))
                assertEquals("$name fitting height must settle on frame 0", fit.height0, fit.height2)
                assertEquals("$name wide height must settle on frame 0", wide.height0, wide.height2)
                assertTrue(
                    "$name wide (${wide.height2}px) must add room for the horizontal scrollbar over fitting (${fit.height2}px)",
                    wide.height2 >= fit.height2 + 8,
                )
                // Drag the scrollbar thumb in the wide box and verify the text moves left.
                assertScrollbarDragsContent(name, NARROW_WIDTH) { box(true) }
            }
        }

        // Also verify dragging a CodeBlock's scrollbar inside DesktopTranscript selects no text.
        chat(answer("Before\n\n```kotlin\n$longLine\n```\n\nAfter"), width = NARROW_WIDTH, height = 560) {
            val codeY = end("segment_1").y
            val beforeBmp = Bitmap.makeFromImage(scene.render(t))
            val cardBg = beforeBmp.getColor(CARD_LEFT + 4, (codeY - 12f).toInt())
            val barY = findScrollbarY(beforeBmp, (codeY + 8f).toInt(), (codeY + 40f).toInt(), CARD_LEFT + 4, NARROW_WIDTH - CARD_LEFT - 4, cardBg)
            assertTrue("wide CodeBlock in transcript must show horizontal scrollbar", barY != null)
            val thumb = thumbPixelRange(beforeBmp, barY!!, CARD_LEFT + 4, NARROW_WIDTH - CARD_LEFT - 4, cardBg)!!
            drag(Offset((thumb.first + thumb.last) / 2f, barY.toFloat()), Offset(NARROW_WIDTH - CARD_LEFT - 20f, barY.toFloat()))
            frames(6)
            val afterBmp = Bitmap.makeFromImage(scene.render(t))
            val moved = diffPixelsInRect(beforeBmp, afterBmp, CARD_LEFT + 8, (codeY - 8f).toInt(), NARROW_WIDTH - CARD_LEFT - 8, (codeY + 8f).toInt())
            assertTrue("dragging CodeBlock scrollbar must scroll code pixels (diff=$moved)", moved > 80)
            assertNull("dragging CodeBlock scrollbar must select no text", copy())
            assertTrue("composer keeps focus after CodeBlock scrollbar drag", composerFocused)
        }
    }

    /** Requirement 6: Transcript stays pinned to its end when a wide table with a scrollbar is its last content. */
    @Test
    fun transcriptStaysPinnedWhenWideTableWithScrollbarIsLastContent() {
        val history = (0 until 20).map { i ->
            val role = if (i % 2 == 0) MessageItem.Role.User else MessageItem.Role.Agent
            val item = MessageItem(role, "前面的一段对话内容 #$i\n用于把最后的宽表格推到页面底部。", "p-$i")
            if (role == MessageItem.Role.User) DisplayItem.User(item) else DisplayItem.Answer(item)
        }
        chat(*(history + answer(WIDE_CHINESE_TABLE, "a-last")).toTypedArray(), width = NARROW_WIDTH, height = 560) {
            assertTrue("must start pinned with wide table last", pinned)
            assertFalse("must be at the very end of the transcript", list.canScrollForward)
            val lastInfo = list.layoutInfo.visibleItemsInfo.last()
            assertEquals("last item is the table answer", history.size, lastInfo.index)
            val cardBottom = list.layoutInfo.beforeContentPadding + lastInfo.offset + lastInfo.size
            assertTrue("the bottom of the table card (including its scrollbar) must fit inside the viewport", cardBottom <= list.layoutInfo.viewportEndOffset)

            // Dragging the scrollbar and Shift+wheeling must keep the transcript pinned at the exact end.
            val bmp = Bitmap.makeFromImage(scene.render(t))
            val barY = cardBottom - 8
            val cardBg = bmp.getColor(NARROW_WIDTH / 2, (cardBottom - 3).coerceIn(0, bmp.height - 1))
            val thumb = thumbPixelRange(bmp, barY, CARD_LEFT + 6, NARROW_WIDTH - CARD_LEFT - 6, cardBg)!!
            drag(Offset((thumb.first + thumb.last) / 2f, barY.toFloat()), Offset(NARROW_WIDTH - CARD_LEFT - 20f, barY.toFloat()))
            frames(8)
            assertTrue("dragging the last table's scrollbar must keep transcript pinned", pinned)
            assertFalse("dragging the last table's scrollbar must keep transcript at bottom", list.canScrollForward)

            val overTable = Offset(NARROW_WIDTH / 2f, (cardBottom - 40).toFloat())
            scene.sendPointerEvent(
                PointerEventType.Scroll, overTable, scrollDelta = Offset(0f, -1f),
                keyboardModifiers = PointerKeyboardModifiers(isShiftPressed = true), timeMillis = t / 1_000_000L,
            )
            frames(8)
            assertTrue("Shift+wheel on the last table must keep transcript pinned", pinned)
            assertFalse("Shift+wheel on the last table must keep transcript at bottom", list.canScrollForward)
        }
    }

    private class CardFrames(val height0: Int, val height2: Int, val frame0: Bitmap, val frame2: Bitmap)

    private suspend fun measureCardFrames(width: Int, content: @Composable () -> Unit): CardFrames {
        var measuredHeight = 0
        val scene = ImageComposeScene(width = width, height = 400, density = Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(dark = false) {
                CompositionLocalProvider(LocalOpenFile provides {}, LocalReduceMotion provides true) {
                    Box(Modifier.fillMaxSize().background(Leash.colors.bgBase).padding(horizontal = 24.dp, vertical = 12.dp)) {
                        Box(Modifier.fillMaxWidth().onSizeChanged { measuredHeight = it.height }) {
                            content()
                        }
                    }
                }
            }
        }
        try {
            val frame0 = Bitmap.makeFromImage(scene.render(0L))
            val h0 = measuredHeight
            yield()
            scene.render(16_666_667L)
            yield()
            val frame2 = Bitmap.makeFromImage(scene.render(33_333_334L))
            val h2 = measuredHeight
            return CardFrames(h0, h2, frame0, frame2)
        } finally {
            scene.close()
        }
    }

    private suspend fun assertScrollbarDragsContent(name: String, width: Int, content: @Composable () -> Unit) {
        var cardHeight = 0
        val scene = ImageComposeScene(width = width, height = 400, density = Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(dark = false) {
                CompositionLocalProvider(LocalOpenFile provides {}, LocalReduceMotion provides true) {
                    Box(Modifier.fillMaxSize().background(Leash.colors.bgBase).padding(horizontal = 24.dp, vertical = 12.dp)) {
                        Box(Modifier.fillMaxWidth().onSizeChanged { cardHeight = it.height }) {
                            content()
                        }
                    }
                }
            }
        }
        try {
            var t = 0L
            suspend fun pump(n: Int = 6) = repeat(n) {
                scene.render(t)
                t += 16_000_000L
                yield()
            }
            pump(8)
            val beforeBmp = Bitmap.makeFromImage(scene.render(t))
            val cardBottom = 12 + cardHeight
            val cardBg = beforeBmp.getColor(width / 2, (cardBottom - 3).coerceAtLeast(16))
            val barY = findScrollbarY(beforeBmp, (cardBottom - 24).coerceAtLeast(16), cardBottom - 1, CARD_LEFT + 4, width - CARD_LEFT - 4, cardBg)
            assertTrue("$name wide must draw a horizontal scrollbar thumb near bottom of card ($cardBottom)", barY != null)
            val thumbBefore = thumbPixelRange(beforeBmp, barY!!, CARD_LEFT + 4, width - CARD_LEFT - 4, cardBg)!!
            val start = Offset((thumbBefore.first + thumbBefore.last) / 2f, barY.toFloat())
            val end = Offset((width - CARD_LEFT - 20).toFloat(), barY.toFloat())
            scene.sendPointerEvent(PointerEventType.Move, start, timeMillis = t / 1_000_000L)
            pump(1)
            scene.sendPointerEvent(PointerEventType.Press, start, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = true), button = PointerButton.Primary)
            pump(1)
            repeat(6) { i ->
                val p = start + (end - start) * ((i + 1f) / 6f)
                scene.sendPointerEvent(PointerEventType.Move, p, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = true))
                pump(1)
            }
            scene.sendPointerEvent(PointerEventType.Release, end, timeMillis = t / 1_000_000L, button = PointerButton.Primary)
            pump(6)
            val afterBmp = Bitmap.makeFromImage(scene.render(t))
            val thumbAfter = thumbPixelRange(afterBmp, barY, CARD_LEFT + 4, width - CARD_LEFT - 4, cardBg)!!
            assertTrue("$name dragging scrollbar thumb must move thumb right ($thumbBefore -> $thumbAfter)", thumbAfter.first > thumbBefore.first + 40)
            val contentMoved = diffPixelsInRect(beforeBmp, afterBmp, CARD_LEFT + 8, 16, width - CARD_LEFT - 8, barY - 6)
            assertTrue("$name dragging scrollbar thumb must scroll content pixels (diff=$contentMoved)", contentMoved > 80)
        } finally {
            scene.close()
        }
    }

    /** Renders the 3-column wide Chinese table and a wide code block at 460 dp in light and dark mode for visual checks. */
    @Test
    fun renderWideTableAndCodeBlockAt460DpLightAndDark() = runBlocking(Dispatchers.Swing) {
        val out = File("build/horizontal-scroll-preview").apply { mkdirs() }
        val code = "```kotlin\n" +
            "fun scrollTableHorizontally(state: ScrollState, viewportWidth: Int, contentWidth: Int): Int {\n" +
            "    return (contentWidth - viewportWidth).coerceAtLeast(0).also { require(state.value <= it) }\n" +
            "}\n" +
            "```"
        val doc = "下面是在 460 dp 窄窗口中的三列中文宽表格与宽代码块：\n\n$WIDE_CHINESE_TABLE\n\n$code"
        for (dark in listOf(false, true)) {
            var docHeight = 0
            val scene = ImageComposeScene(width = NARROW_WIDTH * 2, height = 620 * 2, density = Density(2f), coroutineContext = Dispatchers.Swing) {
                DesktopTheme(dark = dark) {
                    CompositionLocalProvider(LocalOpenFile provides {}, LocalReduceMotion provides true) {
                        Box(Modifier.fillMaxSize().background(Leash.colors.bgBase).padding(horizontal = 24.dp, vertical = 16.dp)) {
                            Box(Modifier.fillMaxWidth().onSizeChanged { docHeight = it.height }) {
                                MarkdownView(doc, onOpenFile = {})
                            }
                        }
                    }
                }
            }
            try {
                var t = 0L
                repeat(8) {
                    scene.render(t)
                    t += 16_000_000L
                    yield()
                }
                val img = scene.render(t)
                val bmp = Bitmap.makeFromImage(img)
                val mode = if (dark) "dark" else "light"
                // Verify the code block at the bottom has a visible scrollbar thumb in both light and dark modes.
                val codeBottom = 16 * 2 + docHeight
                val codeBg = bmp.getColor(NARROW_WIDTH, codeBottom - 6)
                val thumbRow = findScrollbarY(bmp, codeBottom - 36, codeBottom - 2, (CARD_LEFT + 6) * 2, (NARROW_WIDTH - CARD_LEFT - 6) * 2, codeBg)
                assertTrue("$mode mode 460 dp preview must show a visible scrollbar thumb (bottom=$codeBottom)", thumbRow != null)
                val name = "wide-460dp-$mode.png"
                File(out, name).writeBytes(img.encodeToData(EncodedImageFormat.PNG)!!.bytes)
            } finally {
                scene.close()
            }
        }
    }

    private fun diffPixelsInRect(a: Bitmap, b: Bitmap, left: Int, top: Int, right: Int, bottom: Int): Int {
        var n = 0
        for (y in top.coerceAtLeast(0) until bottom.coerceAtMost(minOf(a.height, b.height))) {
            for (x in left.coerceAtLeast(0) until right.coerceAtMost(minOf(a.width, b.width))) {
                if (a.getColor(x, y) != b.getColor(x, y)) n++
            }
        }
        return n
    }

    private fun thumbPixelRange(bmp: Bitmap, y: Int, minX: Int, maxX: Int, bg: Int): IntRange? {
        if (y !in 0 until bmp.height) return null
        var first = -1
        var last = -1
        for (x in minX.coerceAtLeast(0)..maxX.coerceAtMost(bmp.width - 1)) {
            if (bmp.getColor(x, y) != bg) {
                if (first < 0) first = x
                last = x
            }
        }
        return if (first >= 0 && last - first >= 12) first..last else null
    }

    private fun findScrollbarY(bmp: Bitmap, minY: Int, maxY: Int, minX: Int, maxX: Int, bg: Int): Int? {
        // Look for a contiguous band of at least 4 rows containing a horizontal thumb narrower than the full track.
        val trackWidth = maxX - minX
        val hits = (minY.coerceAtLeast(0)..maxY.coerceAtMost(bmp.height - 1)).filter { y ->
            val r = thumbPixelRange(bmp, y, minX, maxX, bg)
            r != null && (r.last - r.first) in 14..(trackWidth - 10)
        }
        return if (hits.size >= 4) hits[hits.size / 2] else null
    }

    private fun diffPixels(a: Bitmap, b: Bitmap): Int {
        var n = 0
        for (y in 0 until minOf(a.height, b.height)) {
            for (x in 0 until minOf(a.width, b.width)) {
                if (a.getColor(x, y) != b.getColor(x, y)) n++
            }
        }
        return n
    }

    private companion object {
        const val NARROW_WIDTH = 460
        const val CARD_LEFT = 24

        val WIDE_CHINESE_TABLE = """
            | 模块名称与核心职责详细说明 | 实现细节、约束与边界条件说明 | 回归验证、边界测试与注意事项完整说明 |
            |---|---|---|
            | 桌面端会话记录列表组件与滚动容器 | 负责渲染多条消息并保持底部跟随与滚轮响应和布局稳定 | 在窄窗口中需要完整阅读所有列并且支持鼠标滚轮与滑块拖动 |
            | 横向滚动容器与底部滑块指示条控件 | 宽度超出卡片区域时在底部留出空间显示滚动条且不遮挡文字 | 拖动滑块时不能误触发跨消息选字且点击轨道能够立刻移动 |
            | 代码块差异对比与命令输出展示卡片 | 统一通过共享组件接入桌面端横向滚动条支持避免各处重复实现 | 手机端保持触摸滑动不受桌面改动影响并且不增加额外占位 |
        """.trimIndent()

        val FITTING_TABLE = """
            | 模块 | 数量 | 状态 |
            |---|---:|---|
            | 协议 | 12 | 正常 |
            | 界面 | 8 | 正常 |
        """.trimIndent()
    }
}
