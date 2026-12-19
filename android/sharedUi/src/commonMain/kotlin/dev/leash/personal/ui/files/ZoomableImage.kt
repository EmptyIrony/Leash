package dev.leash.personal.ui.files

import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntSize
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res
import androidx.compose.ui.graphics.ImageBitmap

/** An image that pinches (or, with a mouse, wheels) to 6x, pans inside its bounds and toggles 2.5x on a double tap or click. */
@Composable
fun ZoomableImage(bitmap: ImageBitmap, description: String, modifier: Modifier = Modifier) {
    var scale by remember(bitmap) { mutableFloatStateOf(1f) }
    var offset by remember(bitmap) { mutableStateOf(Offset.Zero) }
    var box by remember { mutableStateOf(IntSize.Zero) }
    fun clamp(o: Offset, s: Float): Offset {
        val mx = box.width * (s - 1f) / 2f
        val my = box.height * (s - 1f) / 2f
        return Offset(o.x.coerceIn(-mx, mx), o.y.coerceIn(-my, my))
    }
    val hint = stringResource(zoomHint)
    androidx.compose.foundation.layout.Box(
        modifier.fillMaxSize().clipToBounds().onSizeChanged { box = it }
            .pointerInput(bitmap) {
                detectTransformGestures { _, pan, zoom, _ ->
                    val s = (scale * zoom).coerceIn(1f, 6f)
                    scale = s
                    offset = if (s <= 1f) Offset.Zero else clamp(offset + pan, s)
                }
            }
            .wheelZoom(bitmap) { factor ->
                val s = (scale * factor).coerceIn(1f, 6f)
                scale = s
                offset = if (s <= 1f) Offset.Zero else clamp(offset, s)
            }
            .pointerInput(bitmap) {
                detectTapGestures(onDoubleTap = {
                    if (scale > 1.01f) { scale = 1f; offset = Offset.Zero } else scale = 2.5f
                })
            }
            .semantics { contentDescription = description + ". " + hint },
    ) {
        Image(
            bitmap, null,
            Modifier.fillMaxSize().graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y },
            contentScale = ContentScale.Fit,
        )
    }
}

/** How the image says it zooms: pinch and double tap on a phone, the wheel and a double-click on a desktop. */
internal expect val zoomHint: org.jetbrains.compose.resources.StringResource

/** Mouse-wheel zoom where there is a mouse; [onZoom] gets the factor to multiply the scale by. Nothing on a phone. */
internal expect fun Modifier.wheelZoom(key: Any?, onZoom: (Float) -> Unit): Modifier
