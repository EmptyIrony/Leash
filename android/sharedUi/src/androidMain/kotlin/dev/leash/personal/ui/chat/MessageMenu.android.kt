package dev.leash.personal.ui.chat

import android.view.HapticFeedbackConstants
import android.widget.ScrollView
import android.widget.TextView
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.runtime.Composable
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.viewinterop.AndroidView
import dev.leash.personal.ui.design.Leash

// a TextView: Compose selection inside a sheet has no loupe and loses its handles when the text scrolls
@Composable
internal actual fun SelectableText(text: String, modifier: Modifier) {
    val ink = Leash.colors.textPrimary
    val size = Leash.type.body.fontSize.value
    AndroidView(
        factory = { ctx ->
            ScrollView(ctx).apply {
                addView(TextView(ctx).apply {
                    setTextIsSelectable(true)
                    textSize = size
                    setLineSpacing(0f, 1.15f)
                    val pad = (16 * ctx.resources.displayMetrics.density).toInt()
                    setPadding(pad, pad / 2, pad, pad * 2)
                })
            }
        },
        update = { sv ->
            val tv = sv.getChildAt(0) as TextView
            if (tv.text.toString() != text) tv.text = text
            tv.setTextColor(ink.toArgb())
        },
        modifier = modifier,
    )
}

internal actual fun Modifier.messageMenuGesture(key: Any?, onOpen: (Offset) -> Unit): Modifier =
    pointerInput(key) { detectTapGestures(onLongPress = onOpen) }

@Composable
internal actual fun rememberLongPressFeedback(): () -> Unit {
    val view = LocalView.current
    return remember(view) { { view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS) } }
}
