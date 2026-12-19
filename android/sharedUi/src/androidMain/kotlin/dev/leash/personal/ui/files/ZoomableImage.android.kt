package dev.leash.personal.ui.files

import androidx.compose.ui.Modifier
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.image_zoomable
import org.jetbrains.compose.resources.StringResource

internal actual val zoomHint: StringResource get() = Res.string.image_zoomable

internal actual fun Modifier.wheelZoom(key: Any?, onZoom: (Float) -> Unit): Modifier = this
