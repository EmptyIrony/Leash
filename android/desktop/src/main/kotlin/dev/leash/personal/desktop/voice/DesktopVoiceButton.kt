package dev.leash.personal.desktop.voice

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.voice.VoiceLocaleChoice
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.voice_help_ai_studio
import dev.leash.personal.desktop.res.voice_help_connecting
import dev.leash.personal.desktop.res.voice_help_connecting_device
import dev.leash.personal.desktop.res.voice_help_stop
import dev.leash.personal.desktop.res.voice_locale_auto
import dev.leash.personal.desktop.res.voice_locale_en
import dev.leash.personal.desktop.res.voice_locale_help
import dev.leash.personal.desktop.res.voice_locale_zh
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import org.jetbrains.compose.resources.stringResource

/**
 * The composer's microphone (ios MacVoiceButton): a plain mic glyph at rest; while it dictates here, a red capsule with
 * the live 4-bar meter and a stop square, and the language pill (Auto / 中 / EN) beside it. Blue with a spinner and a cross
 * while the microphone opens (a click cancels), a spinner while the last words are polished.
 */
@Composable
fun DesktopVoiceButton(ownerId: String, draft: () -> String, onDraft: (String) -> Unit, enabled: Boolean = true, onFocus: () -> Unit = {}) {
    val shell = LocalDesktopShell.current
    val voice = shell.voice
    val snap by voice.state.collectAsState()
    val appState by shell.model.state.collectAsState()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val activeHere = snap.isActivelyCapturing(ownerId)
    val preparing = activeHere && snap.isPreparingMicrophone
    val help = when {
        preparing -> snap.connectingDeviceName?.takeIf { it.isNotEmpty() }?.let { stringResource(Res.string.voice_help_connecting_device, it) }
            ?: stringResource(Res.string.voice_help_connecting)
        activeHere -> stringResource(Res.string.voice_help_stop)
        else -> stringResource(Res.string.voice_help_ai_studio)
    }
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        AnimatedVisibility(activeHere && !snap.isFinalizing && !snap.isPreparingMicrophone, enter = Motion.trailingPopEnter(reduced), exit = Motion.trailingPopExit(reduced)) {
            val label = when (VoiceLocaleChoice.fromStored(appState.voiceLocale)) {
                VoiceLocaleChoice.Auto -> stringResource(Res.string.voice_locale_auto)
                VoiceLocaleChoice.Chinese -> stringResource(Res.string.voice_locale_zh)
                VoiceLocaleChoice.English -> stringResource(Res.string.voice_locale_en)
            }
            val localeHelp = stringResource(Res.string.voice_locale_help)
            DeskTooltip(localeHelp) {
                Box(
                    Modifier.defaultMinSize(26.dp, 26.dp).background(c.danger.copy(alpha = 0.16f), LeashShapes.capsule)
                        .pressable(onClickLabel = localeHelp) { voice.switchLocale(shell.model, draft(), onDraft) }
                        .padding(horizontal = 7.dp),
                    contentAlignment = Alignment.Center,
                ) { Text(label, style = DeskType.of(10f, FontWeight.SemiBold), color = c.danger, maxLines = 1) }
            }
        }
        DeskTooltip(help) {
            val fill = when {
                !activeHere -> Color.Transparent
                snap.isPreparingMicrophone -> c.accent.copy(alpha = 0.85f)
                else -> c.danger.copy(alpha = 0.85f)
            }
            val clickable = (enabled || activeHere) && !snap.isFinalizing
            Row(
                Modifier.height(28.dp).defaultMinSize(minWidth = 28.dp)
                    .pressable(enabled = clickable, onClickLabel = help) {
                        onFocus()
                        voice.toggle(shell.model, ownerId, draft(), onDraft)
                    }
                    .then(if (activeHere) Modifier.background(fill, LeashShapes.capsule) else Modifier.deskHover(7.dp))
                    .animateContentSize(Motion.quick())
                    .padding(horizontal = if (activeHere) 10.dp else 0.dp),
                horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                when {
                    !activeHere -> Icon(Icons.Rounded.Mic, null, Modifier.size(15.dp), tint = if (enabled) c.textSecondary else c.textTertiary)
                    snap.isPreparingMicrophone -> {
                        Spinner(size = 11.dp, color = Color.White)
                        Icon(Icons.Rounded.Close, null, Modifier.size(10.dp), tint = Color.White)
                    }
                    snap.isFinalizing -> Spinner(size = 11.dp, color = Color.White)
                    else -> {
                        VoiceMeter(snap.audioLevel)
                        Icon(Icons.Rounded.Stop, null, Modifier.size(11.dp), tint = Color.White)
                    }
                }
            }
        }
    }
}

private val METER_WEIGHTS = floatArrayOf(0.55f, 1f, 0.78f, 0.45f)

/** Four white bars that move only with the real input level (no idle motion), scaled rather than re-laid out. */
@Composable
private fun VoiceMeter(level: Float) {
    val reduced = LocalReduceMotion.current
    // the bars follow the real input level; with reduced motion they jump instead of springing
    val animated by animateFloatAsState(level, spring(dampingRatio = 0.72f, stiffness = 900f), label = "voiceMeter")
    val l = if (reduced) level else animated
    Row(Modifier.height(13.dp), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
        for (w in METER_WEIGHTS) {
            val h = (3f + l * 11f * w).coerceIn(3f, 13f)
            Box(
                Modifier.width(2.dp).height(13.dp)
                    .graphicsLayer { scaleY = h / 13f; transformOrigin = TransformOrigin.Center }
                    .background(Color.White, LeashShapes.capsule),
            )
        }
    }
}
