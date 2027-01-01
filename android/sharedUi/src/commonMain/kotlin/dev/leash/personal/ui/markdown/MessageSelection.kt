package dev.leash.personal.ui.markdown

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import dev.leash.personal.ui.design.isDesktopPlatform

// Text in a conversation that a mouse selects in place (the desktop). A lazy list only holds the rows on screen, so a selection
// is kept as places in the messages (a row, a message in it, a block of that message, an offset), and what Ctrl+C copies is cut
// from the messages themselves: a [MessageBlock] has the words its view draws under the same index. On a phone a long press
// opens the message's menu, and its Select text sheet has the platform's own selection; nothing here is in use there.

/** What separates a block from its neighbours in copied text. */
sealed interface BlockKind {
    data object Paragraph : BlockKind
    data object ListItem : BlockKind
    data class Cell(val row: Int, val column: Int) : BlockKind
}

/** One text of a message as it is drawn: [index] orders the texts and is the one its view gives [SelectableMessage.text]. */
class MessageBlock(val index: Long, val text: String, val kind: BlockKind = BlockKind.Paragraph)

/** The message with this [number] in its row of the list. */
class MessageBlocks(val number: Int, val blocks: List<MessageBlock>)

internal fun blockIndex(block: Int, cell: Int = 0): Long = (block.toLong() shl 32) or cell.toLong()

internal fun plainBlocks(text: String): List<MessageBlock> = listOf(MessageBlock(0, text))

internal fun inlineBlocks(text: String): List<MessageBlock> = plainBlocks(inlineWords(text))

private fun inlineWords(text: String) = MarkdownInline.parse(text).joinToString("") { it.text }

/** The blocks [MarkdownView] draws of [text]; of one still being written ([live]) without the syntax it holds back. */
internal fun markdownBlocks(text: String, live: Boolean = false): List<MessageBlock> = buildList {
    val source = if (live) MarkdownStreamSanitizer.sanitizeDocument(text) else text
    MarkdownParser.parse(source, streaming = live).forEachIndexed { i, b ->
        fun text(words: String, kind: BlockKind = BlockKind.Paragraph) = add(MessageBlock(blockIndex(i), words, kind))
        when (b) {
            is Block.Heading -> text(inlineWords(b.text))
            is Block.Paragraph -> text(inlineWords(b.text))
            is Block.Quote -> text(inlineWords(b.text))
            is Block.Bullet -> text(inlineWords(b.text), BlockKind.ListItem)
            is Block.Numbered -> text(inlineWords(b.text), BlockKind.ListItem)
            is Block.Code -> text(b.code)
            is Block.Table -> (listOf(b.header) + b.rows).forEachIndexed { row, cells ->
                for (col in b.header.indices) {
                    add(MessageBlock(blockIndex(i, row * b.header.size + col), inlineWords(cells.getOrNull(col) ?: ""), BlockKind.Cell(row, col)))
                }
            }
            Block.Rule, is Block.Embed, is Block.Image, is Block.MentionedImages -> Unit
        }
    }
}

/**
 * What stands between two selected blocks of one message in copied text: list items on consecutive lines, a table's cells
 * separated by tabs, other blocks by a blank line, as [MarkdownPlain] writes a whole message.
 */
internal fun blockSeparator(above: BlockKind, below: BlockKind): String {
    if (above == BlockKind.ListItem && below == BlockKind.ListItem) return "\n"
    if (above !is BlockKind.Cell || below !is BlockKind.Cell) return "\n\n"
    return when {
        // an empty cell is not in the selection: its tab keeps the columns in place
        below.row == above.row && below.column > above.column -> "\t".repeat(below.column - above.column)
        below.row > above.row -> "\n" + "\t".repeat(below.column)
        else -> "\n\n"   // the next table
    }
}

/** A row of the list of messages, for the messages in it. */
interface SelectionRow {
    /** Whether the row shows what it folds away (a long list of steps, the words of a note), for its texts once it is off screen. */
    var unfolded: Boolean

    fun message(number: Int): SelectableMessage
}

/** A message whose texts the mouse selects. */
interface SelectableMessage {
    /**
     * For the text drawn with the message's block [index]: takes it into the selection and paints what is selected of it. [drawn]
     * when [layout] is that of a text with unseen characters.
     */
    fun text(index: Long, text: String, layout: State<TextLayoutResult?>, drawn: DrawnWords? = null): Modifier

    /** The whole selection when the right-click that opens a menu now was on it; null when it was beside it. */
    val clickedText: String?
}

/** Null where nothing is selectable in place: on a phone, and outside a list of messages. */
internal val LocalSelectionRow = staticCompositionLocalOf<SelectionRow?> { null }

internal val LocalSelectableMessage = staticCompositionLocalOf<SelectableMessage?> { null }

/** Puts the keyboard focus back where one types (the composer) once the selection is gone. */
val LocalReturnFocus = staticCompositionLocalOf<(() -> Unit)?> { null }

/**
 * A message with the texts of [content] selectable, in one selection with the other messages of the list around it. Outside such a
 * list it has a selection of its own, over [blocks]. [content] gets null on a phone.
 */
@Composable
internal fun SelectableMessage(number: Int, blocks: () -> List<MessageBlock>, content: @Composable (SelectableMessage?) -> Unit) {
    val row = LocalSelectionRow.current
    if (row == null && isDesktopPlatform) {
        OwnSelection({ listOf(MessageBlocks(number, blocks())) }) { SelectableMessage(number, blocks, content) }
        return
    }
    val message = remember(row, number) { row?.message(number) }
    CompositionLocalProvider(LocalSelectableMessage provides message) { content(message) }
}

/** Makes [content] the only row of a selection of its own. */
@Composable
internal expect fun OwnSelection(blocks: () -> List<MessageBlocks>, content: @Composable () -> Unit)

/** A plain text of a message, selectable with the mouse as its block [index]. */
@Composable
internal fun BlockText(
    text: String,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    index: Long = 0,
    maxLines: Int = Int.MAX_VALUE,
    overflow: TextOverflow = TextOverflow.Clip,
    softWrap: Boolean = true,
) {
    val message = LocalSelectableMessage.current
    if (message == null) {
        Text(text, modifier, style = style, color = color, maxLines = maxLines, overflow = overflow, softWrap = softWrap)
        return
    }
    val layout = remember { mutableStateOf<TextLayoutResult?>(null) }
    Text(
        text, modifier.then(message.text(index, text, layout)), style = style, color = color,
        maxLines = maxLines, overflow = overflow, softWrap = softWrap, onTextLayout = { layout.value = it },
    )
}

/** For a part of the list with a selection of its own (a command's output): a press in it is not the start of one over the messages. */
internal fun Modifier.ownsPresses(): Modifier = if (!isDesktopPlatform) this else pointerInput(Unit) {
    awaitPointerEventScope {
        while (true) {
            val ev = awaitPointerEvent()
            if (ev.type == PointerEventType.Press) ev.changes.forEach { it.consume() }
        }
    }
}
