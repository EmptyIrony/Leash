package dev.leash.personal.ui.design

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

data class ToastItem(
    val id: PlatformUuid = randomUuid(),
    val message: String,
    val icon: ImageVector = LeashIcons.check,
    val isError: Boolean = false,
)

/**
 * Global non-blocking floating toast controller mirroring iOS `IOSToastCenter`.
 */
object ToastCenter {
    private val _current = MutableStateFlow<ToastItem?>(null)
    val current: StateFlow<ToastItem?> = _current

    fun show(message: String, icon: ImageVector = LeashIcons.check, isError: Boolean = false) {
        _current.value = ToastItem(message = message, icon = icon, isError = isError)
    }

    fun dismiss(id: PlatformUuid) {
        if (_current.value?.id == id) _current.value = null
    }
}

@Composable
fun ToastOverlay(modifier: Modifier = Modifier) {
    val item by ToastCenter.current.collectAsStateWithLifecycle()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current

    LaunchedEffect(item?.id) {
        val current = item ?: return@LaunchedEffect
        delay(1_350L)
        ToastCenter.dismiss(current.id)
    }

    Box(
        modifier
            .fillMaxSize()
            .zIndex(30f)
            .statusBarsPadding()
            .padding(top = 8.dp, start = 24.dp, end = 24.dp),
        contentAlignment = Alignment.TopCenter,
    ) {
        AnimatedVisibility(
            visible = item != null,
            enter = Motion.popEnter(reduced),
            exit = Motion.popExit(reduced),
        ) {
            item?.let { toast ->
                val tint = if (toast.isError) c.danger else c.success
                Row(
                    Modifier
                        .shadow(12.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.14f), spotColor = Color.Black.copy(alpha = 0.14f))
                        .glass(CircleShape, blur = true, frosted = true)
                        .padding(horizontal = 14.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(toast.icon, contentDescription = null, tint = tint, modifier = Modifier.size(14.dp))
                    Text(
                        toast.message,
                        style = Leash.type.footnote.semibold(),
                        color = c.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}
