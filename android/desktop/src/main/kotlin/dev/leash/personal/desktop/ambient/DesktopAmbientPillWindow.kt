package dev.leash.personal.desktop.ambient

import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.awt.ComposeDialog
import androidx.compose.ui.awt.SwingDialog
import dev.leash.personal.core.Clock
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.ambient.AmbientPillContent
import kotlinx.coroutines.delay
import java.awt.Frame
import java.awt.GraphicsEnvironment
import java.awt.Window

/**
 * The pill's own window (ios AmbientPillPanel): undecorated, transparent, always on top and never focused (it doesn't take
 * the keyboard from what you type in), with no taskbar button, at the top centre of the main screen. It shows while
 * [DesktopAmbientPill.shouldShow]; the pointer over it opens the card, which folds 210 ms after the pointer leaves and the
 * window shrinks back a little later. A click brings Leash forward to the conversation.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun DesktopAmbientPillWindow(shell: DesktopShell, pill: DesktopAmbientPill) {
    val model = shell.model
    val state by model.state.collectAsState()
    val show = pill.shouldShow(state)
    var panelExpanded by remember { mutableStateOf(false) }
    val hover = remember { MutableInteractionSource() }
    val hovering by hover.collectIsHoveredAsState()
    LaunchedEffect(Unit) {
        pill.openSession = { sid ->
            pill.isExpanded = false
            panelExpanded = false
            shell.showWindow()
            // as a notification click does (DesktopRoot's openRequest): overlays close, the conversation opens
            if (sid != null) shell.navigation.consumeOpenRequest(sid, null)
        }
    }
    LaunchedEffect(hovering, show) {
        when {
            !show -> {
                pill.isExpanded = false
                panelExpanded = false
            }
            hovering -> {
                panelExpanded = true
                pill.isExpanded = true
            }
            pill.isExpanded -> {
                delay(DesktopAmbientPill.COLLAPSE_GRACE_MS)
                pill.isExpanded = false
                delay(DesktopAmbientPill.SHRINK_DELAY_MS)
                panelExpanded = false
            }
        }
    }
    // the speed and elapsed time move on their own: look again every 350 ms while something runs and the pill shows
    var now by remember { mutableLongStateOf(Clock.now()) }
    val sampling = show && state.running.isNotEmpty()
    LaunchedEffect(sampling) {
        while (sampling) {
            delay(TELEMETRY_TICK_MS)
            now = Clock.now()
        }
    }
    val content = AmbientPillContent.of(state, model::existingStore, model::turnStartedAtMs, now)
    val (w, h) = DesktopAmbientPill.panelSize(panelExpanded, content.pending != null)
    SwingDialog(
        visible = show,
        create = {
            ComposeDialog(owner = null as Frame?, modal = false).apply {
                isUndecorated = true
                isTransparent = true
                isAlwaysOnTop = true
                isResizable = false
                focusableWindowState = false
                type = Window.Type.UTILITY
                title = ""
            }
        },
        dispose = ComposeDialog::dispose,
        update = { d ->
            val screen = GraphicsEnvironment.getLocalGraphicsEnvironment().maximumWindowBounds
            val x = screen.x + (screen.width - w) / 2
            val y = screen.y + DesktopAmbientPill.TOP_SCREEN_MARGIN - DesktopAmbientPill.TOP_SHADOW_INSET
            if (d.x != x || d.y != y || d.width != w || d.height != h) d.setBounds(x, y, w, h)
        },
    ) {
        DesktopTheme(dark = true) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
                AmbientPillSurface(
                    content = content,
                    expanded = pill.isExpanded,
                    pinned = pill.alwaysShow,
                    live = show,
                    agentLabel = state::agentLabel,
                    actions = AmbientPillActions(
                        open = pill.openSession,
                        togglePinned = { pill.togglePinned() },
                        allow = {
                            val p = content.pending
                            val a = content.allow
                            if (p != null) if (a != null) model.answerPermission(p, a.id, a.kind) else pill.openSession(p.sessionId)
                        },
                        deny = { content.pending?.let { p -> model.answerPermission(p, content.deny?.id, content.deny?.kind ?: "reject_once") } },
                        decline = { content.pending?.let { p -> model.answerElicitation(p, "decline") } },
                    ),
                    modifier = Modifier.hoverable(hover),
                )
            }
        }
    }
}

private const val TELEMETRY_TICK_MS = 350L
