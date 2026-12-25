package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.OutgoingMessage
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.outgoing_discard
import dev.leash.personal.ui.res.outgoing_not_sent
import dev.leash.personal.ui.res.outgoing_sending
import dev.leash.personal.ui.res.outgoing_unsure
import dev.leash.personal.ui.res.outgoing_waiting
import dev.leash.personal.ui.res.send
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.stringResource

/**
 * The line under a message that is not in the transcript yet ([OutgoingNote]): what it waits for, and Send and Discard where
 * the user can decide. Its buttons are as tall as the row ([height]), which leaves the caption the usual gap to the bubble.
 */
@Composable
fun OutgoingCaption(
    model: AppModel, store: ChatStore, message: OutgoingMessage, online: Boolean, modifier: Modifier = Modifier,
    style: TextStyle = Leash.type.caption, height: Dp = 44.dp,
) {
    var slow by remember { mutableStateOf(false) }
    LaunchedEffect(message.id, message.underWay, online) { slow = false; if (online) { delay(OutgoingNote.SLOW_MS); slow = true } }
    val note = OutgoingNote.of(message, online, slow) ?: return
    val c = Leash.colors
    Row(modifier.fillMaxWidth().heightIn(min = height), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
        Text(
            stringResource(
                when (note) {
                    OutgoingNote.Sending -> Res.string.outgoing_sending
                    OutgoingNote.Waiting -> Res.string.outgoing_waiting
                    OutgoingNote.NotSent -> Res.string.outgoing_not_sent
                    OutgoingNote.Unsure -> Res.string.outgoing_unsure
                },
            ),
            style = style, color = c.textTertiary,
        )
        if (note.offersSend) CaptionButton(stringResource(Res.string.send), style, height) { model.sendAgain(store, message.id) }
        if (note.offersDiscard) CaptionButton(stringResource(Res.string.outgoing_discard), style, height, last = true) { model.discard(store, message.id) }
    }
}

/** " · Label": plain text in the accent colour. The one at the edge ends with its text, in line with the bubble. */
@Composable
private fun CaptionButton(label: String, style: TextStyle, height: Dp, last: Boolean = false, onClick: () -> Unit) {
    Text("·", Modifier.padding(start = 6.dp), style = style, color = Leash.colors.textTertiary)
    Box(
        Modifier.pressable(scale = PressScale.Text, onClick = onClick).heightIn(min = height).padding(start = 6.dp, end = if (last) 0.dp else 2.dp),
        contentAlignment = Alignment.Center,
    ) { Text(label, style = style, color = Leash.colors.accent) }
}
