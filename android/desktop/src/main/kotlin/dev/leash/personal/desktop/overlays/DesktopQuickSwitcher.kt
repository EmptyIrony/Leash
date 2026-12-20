package dev.leash.personal.desktop.overlays

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.SearchOff
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.ShellCommand
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.qs_clear
import dev.leash.personal.desktop.res.qs_hint_navigate
import dev.leash.personal.desktop.res.qs_hint_open
import dev.leash.personal.desktop.res.qs_hint_toggle
import dev.leash.personal.desktop.res.qs_no_match
import dev.leash.personal.desktop.res.qs_placeholder
import dev.leash.personal.desktop.res.qs_results
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.Keycap
import dev.leash.personal.desktop.ui.deskShadow
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.list.QuickJump
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/**
 * The Spotlight-style quick switcher and command bar (Ctrl+K, ios MacQuickSwitcher): a 580 dp card 72 dp from the top over a
 * light scrim, finding conversations, Team threads and commands as you type ([QuickJump] ranks them). Up / Down move, Enter
 * opens, Esc or a click outside closes.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun DesktopQuickSwitcher(onClose: () -> Unit, onOpenQuota: () -> Unit) {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val state by shell.model.state.collectAsState()
    val sample by shell.team.sampleState.collectAsState()
    val board = remember(state, sample) { shell.team.board(state, sample) }
    var query by remember { mutableStateOf("") }
    var selected by remember { mutableIntStateOf(0) }
    val actions = switcherActions(shell, state, onOpenQuota)
    val items = QuickJump.entries(query, actions.map { QuickJump.Action(it.id, it.searchText) }, state, board.open)
    val index = selected.coerceIn(0, (items.size - 1).coerceAtLeast(0))
    val listState = rememberLazyListState()
    val focus = remember { FocusRequester() }
    val shape = ContinuousShape(18.dp)
    val c = Leash.colors

    fun execute(entry: QuickJump.Entry) {
        onClose()
        when (val k = entry.kind) {
            is QuickJump.Kind.Session -> nav.openConversation(k.session.id)
            is QuickJump.Kind.Thread -> nav.openThread(k.thread.id)
            is QuickJump.Kind.Act -> actions.firstOrNull { it.id == k.actionId }?.run?.invoke()
        }
    }

    LaunchedEffect(Unit) { focus.requestFocus() }
    LaunchedEffect(index, items.size) { if (items.isNotEmpty()) listState.animateScrollToItem(index) }

    Box(Modifier.fillMaxSize()) {
        // the scrim: a click outside closes
        Box(
            Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.24f))
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onClose),
        )
        Column(
            Modifier.align(Alignment.TopCenter).padding(top = 72.dp).width(580.dp)
                .deskShadow(shape, Color.Black.copy(alpha = 0.22f), 36.dp, y = 18.dp)
                .background(c.panel, shape)
                .border(1.dp, Desk.colors.cardBorder, shape)
                // swallow clicks on the card so they do not reach the scrim
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = {}),
        ) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(LeashIcons.search, null, Modifier.size(18.dp), tint = c.accent)
                Box(Modifier.weight(1f)) {
                    if (query.isEmpty()) Text(stringResource(Res.string.qs_placeholder), style = DeskType.of(16f), color = c.textTertiary, maxLines = 1)
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it; selected = 0 },
                        singleLine = true,
                        textStyle = DeskType.of(16f).copy(color = c.textPrimary),
                        cursorBrush = SolidColor(c.accent),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = { items.getOrNull(index)?.let(::execute) }),
                        modifier = Modifier.fillMaxWidth().focusRequester(focus).onPreviewKeyEvent { e ->
                            if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                            when (e.key) {
                                Key.DirectionUp -> { selected = QuickJump.move(index, -1, items.size); true }
                                Key.DirectionDown -> { selected = QuickJump.move(index, 1, items.size); true }
                                Key.Enter, Key.NumPadEnter -> { items.getOrNull(index)?.let(::execute); true }
                                Key.Escape -> { onClose(); true }
                                else -> false
                            }
                        },
                    )
                }
                if (query.isNotEmpty()) {
                    val clear = stringResource(Res.string.qs_clear)
                    Icon(
                        Icons.Rounded.Cancel, clear,
                        Modifier.size(16.dp).pressable(onClickLabel = clear, onClick = { query = ""; selected = 0 }),
                        tint = c.textTertiary,
                    )
                }
                Keycap("Esc")
            }
            Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))

            if (items.isEmpty()) {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 36.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(Icons.Rounded.SearchOff, null, Modifier.size(24.dp), tint = c.textTertiary)
                    Text(stringResource(Res.string.qs_no_match), style = DeskType.of(13f), color = c.textSecondary)
                }
            } else {
                LazyColumn(
                    Modifier.fillMaxWidth().heightIn(max = 380.dp),
                    state = listState,
                    contentPadding = PaddingValues(8.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    itemsIndexed(items, key = { _, e -> e.id }) { i, entry ->
                        SwitcherRow(
                            entry = entry,
                            selected = i == index,
                            actions = actions,
                            board = board,
                            state = state,
                            modifier = Modifier
                                .onPointerEvent(PointerEventType.Enter) { if (selected != i) selected = i }
                                .pressable(onClick = { selected = i; execute(entry) }),
                        )
                    }
                }
            }

            Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))
            Row(
                Modifier.fillMaxWidth().background(c.bgSunken.copy(alpha = 0.45f)).padding(horizontal = 14.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                KeyHint("↑↓", stringResource(Res.string.qs_hint_navigate))
                KeyHint("Enter", stringResource(Res.string.qs_hint_open))
                KeyHint(ShellCommand.QuickJump.shortcutLabel.orEmpty(), stringResource(Res.string.qs_hint_toggle))
                Spacer(Modifier.weight(1f))
                Text(pluralStringResource(Res.plurals.qs_results, items.size, items.size), style = DeskType.of(11f).tabular(), color = c.textTertiary)
            }
        }
    }
}

@Composable
private fun KeyHint(key: String, label: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        Keycap(key)
        Text(label, style = DeskType.of(11f), color = Leash.colors.textTertiary)
    }
}
