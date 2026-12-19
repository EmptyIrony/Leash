package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import dev.leash.personal.R
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.RaisedCard

/** Couldn't load the transcript: a raised card with the reason and Try again. */
@Composable
internal fun LoadError(message: String, enabled: Boolean, onRetry: () -> Unit) {
    val c = Leash.colors
    RaisedCard(Modifier.fillMaxWidth().padding(top = 8.dp)) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Icon(LeashIcons.failed, null, Modifier.size(18.dp), tint = c.danger)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(R.string.couldnt_load_conversation), style = Leash.type.subheadline.semibold(), color = c.textPrimary)
                Text(message, style = Leash.type.footnote, color = c.textSecondary)
            }
        }
        LeashButton(stringResource(R.string.try_again), onRetry, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = enabled)
    }
}

/** One row of the transcript (omits inline Stats because telemetry lives in [LiveTelemetryPill] / [SettledTelemetryChip]). */
@Composable
fun DisplayRow(
    item: DisplayItem,
    isFirst: Boolean,
    store: ChatStore,
    blocked: Boolean,
    liveTail: Boolean = false,
    onUndoUser: (() -> Unit)? = null,
    onForkAnswer: (() -> Unit)? = null,
    onOpenSubagent: (String) -> Unit,
) {
    when (item) {
        is DisplayItem.User -> if (hasUserContent(item.item)) {
            val gap = if (isFirst || UserSegment.isContinuation(item.item.text)) 0.dp else 12.dp
            UserBubble(item.item, Modifier.padding(top = gap), onUndo = onUndoUser)
        }
        is DisplayItem.Activity -> ActivityRow(item.group, store, blocked = item.group.live && blocked, onOpenSubagent = onOpenSubagent)
        is DisplayItem.Segment -> SegmentRow(item.segment, store, blocked = item.segment.liveLine != null && blocked, onOpenSubagent = onOpenSubagent)
        is DisplayItem.Checklist -> LiveChecklistRow(item.checklist, store)
        is DisplayItem.Thought -> ThoughtRow(item.item, live = liveTail, translateToTarget = store.isGemini, translator = store.thoughtTranslator, onUpdated = { store.touch() })
        is DisplayItem.Answer -> AnswerView(item.item, live = liveTail, onFork = onForkAnswer)
        is DisplayItem.Stats -> Unit
        is DisplayItem.Notice -> NoticeView(item.notice)
        is DisplayItem.PlanDoc -> PlanCard(item.plan)
        is DisplayItem.Changes -> ChangesRow(item.changes)
    }
}

@Composable
internal fun stopText(reason: String) = stringResource(
    when (reason) {
        "agent_exited" -> R.string.stop_interrupted
        "max_tokens" -> R.string.stop_max_tokens
        "max_turn_requests" -> R.string.stop_max_turn
        "refusal" -> R.string.stop_refusal
        else -> R.string.stop_generic
    },
)

internal fun canContinueStop(reason: String) =
    reason == "agent_exited" || reason == "max_tokens" || reason == "max_turn_requests" || reason == "error"

@Composable
internal fun lockText(by: String) = stringResource(
    when (by) {
        "cli" -> R.string.lock_cli
        "claude-desktop" -> R.string.lock_desktop
        "antigravity" -> R.string.lock_agy
        else -> R.string.lock_other
    },
)
