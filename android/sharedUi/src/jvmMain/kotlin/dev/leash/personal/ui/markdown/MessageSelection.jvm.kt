package dev.leash.personal.ui.markdown

import androidx.compose.foundation.ContextMenuState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.text.LocalTextContextMenu
import androidx.compose.foundation.text.TextContextMenu
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.text.selection.SelectionState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isPrimaryPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalFocusManager
import dev.leash.personal.ui.design.plainTextClipEntry
import kotlinx.coroutines.launch

internal actual val pointerSelectsText: Boolean = true

private class MouseSelection : MessageSelection {
    val state = SelectionState()
    var pressed by mutableStateOf(false)
    var focused = false

    /** Whether the message may have the keyboard focus. Compose asks for it on every press, also one that selects nothing. */
    var takesFocus = false

    val any: Boolean get() = state.selectedTexts.any { it.isNotEmpty() }
    override val text: String? get() = joinSelection(state.selectedTexts).ifEmpty { null }
    override fun clear() = state.clear()

    companion object {
        /** The message that has the selection (there is one keyboard focus, so one selection), and the one last pressed. */
        var current: MouseSelection? = null
        var underPress: MouseSelection? = null
    }
}

@Composable
internal actual fun rememberMessageSelection(): MessageSelection? = remember { MouseSelection() }

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal actual fun SelectableMessage(selection: MessageSelection?, content: @Composable () -> Unit) {
    val s = selection as? MouseSelection ?: return content()
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val returnFocus by rememberUpdatedState(LocalReturnFocus.current)
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()

    // The focus follows the selection once the button is up: Ctrl+C goes to the message while something is selected in it, and
    // back to the composer afterwards. A press that selects nothing never takes it from the composer.
    LaunchedEffect(s) {
        snapshotFlow { s.any to s.pressed }.collect { (any, pressed) ->
            if (any) MouseSelection.current = s
            if (pressed || any == s.takesFocus) return@collect
            if (any) {
                s.takesFocus = true
                focus.requestFocus()
            } else {
                if (s.focused) returnFocus?.invoke() ?: focusManager.clearFocus()
                s.takesFocus = false
            }
        }
    }

    CompositionLocalProvider(LocalMessageSelection provides s, LocalTextContextMenu provides NoTextMenu) {
        SelectionContainer(
            state = s.state,
            modifier = Modifier
                .pointerInput(s) {
                    awaitPointerEventScope {
                        try {
                            while (true) {
                                val ev = awaitPointerEvent(PointerEventPass.Initial)
                                if (ev.type == PointerEventType.Press) MouseSelection.underPress = s
                                s.pressed = ev.buttons.isPrimaryPressed
                            }
                        } finally {
                            s.pressed = false
                        }
                    }
                }
                // before the container's own copy, which puts every text (each table cell) on a line of its own; that one also
                // runs when the key is released, so the release is taken too
                .onPreviewKeyEvent { e ->
                    val copies = (e.key == Key.C && e.isCtrlPressed) || e.key == Key.Copy
                    val text = if (copies) s.text else null
                    if (text != null && e.type == KeyEventType.KeyDown) {
                        scope.launch { clipboard.setClipEntry(plainTextClipEntry("message", text)) }
                    }
                    text != null
                }
                .focusRequester(focus)
                .onFocusChanged { s.focused = it.hasFocus }
                .focusProperties {
                    canFocus = s.takesFocus
                    // refused here, a press's request would go on to a button inside (a code block's copy); Tab still gets there
                    onEnter = { if (!s.takesFocus && requestedFocusDirection == FocusDirection.Enter) cancelFocusChange() }
                },
            content = content,
        )
    }
}

actual fun Modifier.messageSelectionArea(): Modifier = pointerInput(Unit) {
    awaitPointerEventScope {
        while (true) {
            val ev = awaitPointerEvent(PointerEventPass.Initial)
            if (ev.type != PointerEventType.Press || !ev.buttons.isPrimaryPressed) continue
            MouseSelection.underPress = null
            awaitPointerEvent(PointerEventPass.Main)   // the same press, once the message under it has seen it
            MouseSelection.current?.takeIf { it !== MouseSelection.underPress }?.let {
                it.clear()
                MouseSelection.current = null
            }
        }
    }
}

/** No context menu: the message's own menu copies the selection. */
@OptIn(ExperimentalFoundationApi::class)
private object NoTextMenu : TextContextMenu {
    @Composable
    override fun Area(textManager: TextContextMenu.TextManager, state: ContextMenuState, content: @Composable () -> Unit) = content()
}
