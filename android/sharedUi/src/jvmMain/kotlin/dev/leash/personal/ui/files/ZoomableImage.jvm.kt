package dev.leash.personal.ui.files

import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.image_zoomable_desktop
import kotlin.math.pow
import org.jetbrains.compose.resources.StringResource

internal actual val zoomHint: StringResource get() = Res.string.image_zoomable_desktop

// one wheel notch is about 12%: up zooms in, down zooms out
internal actual fun Modifier.wheelZoom(key: Any?, onZoom: (Float) -> Unit): Modifier = pointerInput(key) {
    awaitPointerEventScope {
        while (true) {
            val ev = awaitPointerEvent()
            if (ev.type != PointerEventType.Scroll) continue
            val dy = ev.changes.sumOf { it.scrollDelta.y.toDouble() }.toFloat()
            if (dy == 0f) continue
            ev.changes.forEach { it.consume() }
            onZoom(1.12f.pow(-dy))
        }
    }
}
