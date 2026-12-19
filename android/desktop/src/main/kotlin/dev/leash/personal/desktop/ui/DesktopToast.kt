package dev.leash.personal.desktop.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashDesignColors
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.ToastCenter
import dev.leash.personal.ui.design.glass
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/** A toast's glyph colour, by meaning. */
enum class ToastTint {
    Accent, Success, Danger, Running, Attention, Secondary;

    fun color(c: LeashDesignColors): Color = when (this) {
        Accent -> c.accent
        Success -> c.success
        Danger -> c.danger
        Running -> c.running
        Attention -> c.attention
        Secondary -> c.textSecondary
    }
}

data class DesktopToast(val message: String, val icon: ImageVector, val tint: ToastTint, val id: PlatformUuid = randomUuid())

/**
 * Feedback as a small glass pill at the top centre for 2.1 s (ios MacToastCenter). Shared leaf UI that calls the phone's
 * [ToastCenter] shows here too ([DesktopToastOverlay] forwards it).
 */
object DesktopToasts {
    private val _current = MutableStateFlow<DesktopToast?>(null)
    val current: StateFlow<DesktopToast?> = _current

    const val DURATION_MS = 2_100L

    fun show(message: String, icon: ImageVector = LeashIcons.doneFilled, tint: ToastTint = ToastTint.Accent) {
        _current.value = DesktopToast(message, icon, tint)
    }

    fun dismiss(id: PlatformUuid) {
        if (_current.value?.id == id) _current.value = null
    }
}

@Composable
fun DesktopToastOverlay(modifier: Modifier = Modifier) {
    val shared by ToastCenter.current.collectAsState()
    LaunchedEffect(shared?.id) {
        val t = shared ?: return@LaunchedEffect
        DesktopToasts.show(t.message, t.icon, if (t.isError) ToastTint.Danger else ToastTint.Success)
        ToastCenter.dismiss(t.id)
    }
    val toast by DesktopToasts.current.collectAsState()
    LaunchedEffect(toast?.id) {
        val t = toast ?: return@LaunchedEffect
        delay(DesktopToasts.DURATION_MS)
        DesktopToasts.dismiss(t.id)
    }
    // the last toast stays drawn while it leaves
    val shown = remember { mutableToast() }
    toast?.let { shown.value = it }
    val reduced = LocalReduceMotion.current
    Box(modifier.fillMaxSize().padding(top = 12.dp), contentAlignment = Alignment.TopCenter) {
        AnimatedVisibility(toast != null, enter = Motion.bannerEnter(reduced), exit = Motion.bannerExit(reduced)) {
            val t = shown.value ?: return@AnimatedVisibility
            val c = Leash.colors
            Row(
                Modifier.glass(LeashShapes.capsule, blur = false).padding(horizontal = 14.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(t.icon, null, Modifier.size(15.dp), tint = t.tint.color(c))
                Text(t.message, style = DeskType.of(12.5f, FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

private fun mutableToast() = androidx.compose.runtime.mutableStateOf<DesktopToast?>(null)
