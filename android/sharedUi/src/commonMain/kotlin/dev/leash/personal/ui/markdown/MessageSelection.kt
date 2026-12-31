package dev.leash.personal.ui.markdown

import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withAnnotation

/**
 * What is selected in one message with the mouse. Only on a desktop ([pointerSelectsText]): on a phone a long press opens the
 * message's menu, and its Select text sheet has the platform's own selection.
 */
internal interface MessageSelection {
    /** The selection as plain text, its blocks apart ([joinSelection]); null while nothing is selected. */
    val text: String?

    fun clear()
}

/** True where a mouse selects text in place (the desktop); false where a long press opens the message's menu (a phone). */
internal expect val pointerSelectsText: Boolean

/** The selection of one message, for [SelectableMessage]; null where [pointerSelectsText] is false. */
@Composable
internal expect fun rememberMessageSelection(): MessageSelection?

/**
 * [content] with its texts selectable as one: a drag runs across them, a double click takes a word, a triple click a paragraph,
 * and Ctrl+C copies [MessageSelection.text]. It has no context menu of its own (the message's menu asks [selection] what to
 * copy) and takes the keyboard focus only while something is selected. Just [content] where [selection] is null.
 */
@Composable
internal expect fun SelectableMessage(selection: MessageSelection?, content: @Composable () -> Unit)

/** For the list of messages: a press outside the message that has the selection ends that selection, as in a browser. */
expect fun Modifier.messageSelectionArea(): Modifier

/** The selection of the message around a text. */
internal val LocalMessageSelection = staticCompositionLocalOf<MessageSelection?> { null }

/** Puts the keyboard focus back where one types (the composer) once a message's selection is gone. */
val LocalReturnFocus = staticCompositionLocalOf<(() -> Unit)?> { null }

/** The annotation tag that says what a text of a message is: [LIST_ITEM] or a [tableCell]; anything else is a block of its own. */
internal const val BLOCK_TAG = "leash.block"

internal const val LIST_ITEM = "item"

internal fun tableCell(row: Int, column: Int) = "cell $row $column"

/** Plain [text] that a copied selection knows as [block]. */
internal fun textInBlock(text: String, block: String) = buildAnnotatedString { withAnnotation(BLOCK_TAG, block) { append(text) } }

private fun cellOf(block: String?): Pair<Int, Int>? {
    val parts = block?.split(' ')?.takeIf { it.size == 3 && it[0] == "cell" } ?: return null
    return parts[1].toInt() to parts[2].toInt()
}

/**
 * The selected parts of a message's texts, top to bottom, as one plain text: list items on consecutive lines, a table's cells
 * separated by tabs, other blocks by a blank line, as [MarkdownPlain] writes a whole message. Bullets and numbers are not text
 * and are left out.
 */
internal fun joinSelection(parts: List<AnnotatedString>): String = buildString {
    var last: String? = null
    for (part in parts) {
        if (part.isEmpty()) continue
        val block = part.getStringAnnotations(BLOCK_TAG, 0, part.length).firstOrNull()?.item
        if (isNotEmpty()) append(between(last, block))
        append(part.text)
        last = block
    }
}

private fun between(above: String?, below: String?): String {
    if (above == LIST_ITEM && below == LIST_ITEM) return "\n"
    val (row, column) = cellOf(above) ?: return "\n\n"
    val (nextRow, nextColumn) = cellOf(below) ?: return "\n\n"
    return when {
        // an empty cell has no part of its own: its tab keeps the columns in place
        nextRow == row && nextColumn > column -> "\t".repeat(nextColumn - column)
        nextRow > row -> "\n" + "\t".repeat(nextColumn)
        else -> "\n\n"   // the next table
    }
}
