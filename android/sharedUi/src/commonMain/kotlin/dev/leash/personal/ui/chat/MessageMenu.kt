package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.markdown.MarkdownPlain
import dev.leash.personal.ui.markdown.MessageBlock
import dev.leash.personal.ui.markdown.SelectableMessage
import dev.leash.personal.ui.markdown.markdownBlocks
import dev.leash.personal.ui.markdown.plainBlocks
import kotlinx.coroutines.launch
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.copied
import dev.leash.personal.ui.res.copy
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.design.plainTextClipEntry
import dev.leash.personal.ui.res.done
import dev.leash.personal.ui.res.fork_from_here
import dev.leash.personal.ui.res.select_text
import dev.leash.personal.ui.res.undo_to_this_point

/**
 * A message's menu, on a long press (a phone) or a right-click (a desktop): Copy (the original text, or all that is selected with
 * the mouse when the click is on it) and Select text (a sheet with the platform's own selection handles and loupe). [markdown]
 * messages offer their plain text there. On a desktop the texts of [content], the [blocks] of message [number] in its row, are
 * selectable in place.
 */
@Composable
fun MessageMenu(
    text: String,
    markdown: Boolean,
    modifier: Modifier = Modifier,
    onUndo: (() -> Unit)? = null,
    onFork: (() -> Unit)? = null,
    number: Int = 0,
    blocks: () -> List<MessageBlock> = { if (markdown) markdownBlocks(text) else plainBlocks(text) },
    content: @Composable () -> Unit,
) = SelectableMessage(number, blocks) { message ->
    var menu by remember { mutableStateOf(false) }
    var selecting by remember { mutableStateOf(false) }
    var offset by remember { mutableStateOf(DpOffset.Zero) }
    var heightPx by remember { mutableStateOf(0) }
    val density = LocalDensity.current
    val longPressFeedback = rememberLongPressFeedback()
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    var copied by remember { mutableStateOf(text) }
    Box(
        // the menu opens where the finger (or pointer) is: a menu anchored to the whole row would sit at its corner
        modifier.onSizeChanged { heightPx = it.height }.messageMenuGesture(text) { p ->
            offset = with(density) { DpOffset(p.x.toDp(), p.y.toDp() - heightPx.toDp()) }
            longPressFeedback()
            copied = message?.clickedText ?: text
            menu = true
        },
    ) {
        content()
        val copiedLabel = stringResource(Res.string.copied)
        LeashMenu(menu, { menu = false }, offset = offset) {
            LeashMenuItem(
                stringResource(Res.string.copy),
                {
                    menu = false
                    scope.launch {
                        clipboard.setClipEntry(plainTextClipEntry("message", copied))
                        dev.leash.personal.ui.design.ToastCenter.show(copiedLabel)
                    }
                },
                icon = LeashIcons.copy,
            )
            LeashMenuItem(stringResource(Res.string.select_text), { menu = false; selecting = true }, icon = LeashIcons.selectText)
            if (onFork != null) {
                LeashMenuItem(stringResource(Res.string.fork_from_here), { menu = false; onFork() }, icon = LeashIcons.subagent)
            }
            if (onUndo != null) {
                LeashMenuItem(stringResource(Res.string.undo_to_this_point), { menu = false; onUndo() }, icon = LeashIcons.undo)
            }
        }
    }
    if (selecting) SelectTextSheet(if (markdown) MarkdownPlain.text(text) else text) { selecting = false }
}

/** The message's text in a sheet where the system's selection (handles, loupe, toolbar) works over the whole text. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SelectTextSheet(text: String, onDismiss: () -> Unit) {
    LeashSheet(
        onDismiss = onDismiss, title = stringResource(Res.string.select_text), doneLabel = stringResource(Res.string.done), onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),   // at half height, dragging a selection handle would fight the sheet
    ) {
        Box(Modifier.fillMaxWidth().navigationBarsPadding()) {
            SelectableText(text, Modifier.fillMaxWidth().padding(bottom = 8.dp))
        }
    }
}

/**
 * [text] in the body style, selectable as a whole with the platform's own selection: a TextView on Android (handles, loupe,
 * toolbar across the whole text), Compose selection on the desktop.
 */
@Composable
internal expect fun SelectableText(text: String, modifier: Modifier)

/**
 * What opens a message's menu at the point [onOpen] gets: a long press on a phone, a secondary click (right-click) on a
 * desktop, where a press-and-hold would fight text selection.
 */
internal expect fun Modifier.messageMenuGesture(key: Any?, onOpen: (Offset) -> Unit): Modifier

/** The platform's long-press feedback (the view's LONG_PRESS haptic on Android, nothing on the desktop). */
@Composable
internal expect fun rememberLongPressFeedback(): () -> Unit
