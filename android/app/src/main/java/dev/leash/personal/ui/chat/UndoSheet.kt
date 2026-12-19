package dev.leash.personal.ui.chat

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.protocol.FileRevertUnavailable
import dev.leash.personal.core.protocol.UndoKind
import dev.leash.personal.core.protocol.UndoPreview
import dev.leash.personal.core.protocol.UndoResult
import dev.leash.personal.core.protocol.UndoUnavailable
import dev.leash.personal.text.errorText
import dev.leash.personal.text.res
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.semibold
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** Identifies a user message targeted by "Undo to this point". */
data class UndoTarget(
    val seq: Int?,
    val messageId: String?,
    val userIndex: Int?,
    val previewText: String,
) {
    companion object {
        fun from(item: MessageItem, userIndex: Int?) = UndoTarget(
            seq = item.firstSeq,
            messageId = item.messageId,
            userIndex = userIndex,
            previewText = item.text.trim(),
        )
    }
}

/** Confirmation sheet for "Undo to this point" (native rewind vs. per-turn branch + optional file rollback). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun UndoSheet(
    model: AppModel,
    store: ChatStore,
    target: UndoTarget,
    onDismiss: () -> Unit,
    onCompleted: (UndoResult) -> Unit,
) {
    val c = Leash.colors
    val res = res()
    val scope = rememberCoroutineScope()
    var preview by remember(target) { mutableStateOf<UndoPreview?>(null) }
    var loading by remember(target) { mutableStateOf(true) }
    var executing by remember(target) { mutableStateOf(false) }
    var errorMessage by remember(target) { mutableStateOf<String?>(null) }

    val haptics = dev.leash.personal.ui.design.rememberHaptics()
    BackHandler(enabled = executing) {}

    LaunchedEffect(target) {
        haptics.touch(dev.leash.personal.core.Haptic.Selection)
        loading = true
        errorMessage = null
        try {
            preview = model.undoPreview(store, target.seq, target.messageId, target.userIndex)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            errorMessage = res.errorText(e)
        } finally {
            loading = false
        }
    }

    fun runUndo(revertFiles: Boolean) {
        if (executing) return
        executing = true
        errorMessage = null
        scope.launch {
            try {
                val result = model.performUndo(store, target.seq, target.messageId, target.userIndex, revertFiles)
                onDismiss()
                onCompleted(result)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                errorMessage = res.errorText(e)
                executing = false
            }
        }
    }

    LeashSheet(
        onDismiss = { if (!executing) onDismiss() },
        title = stringResource(R.string.undo_to_this_point),
        doneLabel = stringResource(R.string.cancel),
        onDone = { if (!executing) onDismiss() },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp)
                .navigationBarsPadding(),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            val excerpt = preview?.plan?.promptText?.takeIf { it.isNotBlank() } ?: target.previewText
            if (excerpt.isNotBlank()) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        stringResource(R.string.undo_prompt_restore_label),
                        style = Leash.type.caption.medium(),
                        color = c.textTertiary,
                    )
                    Text(
                        excerpt,
                        style = Leash.type.callout,
                        color = c.textPrimary,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(LeashShapes.inset)
                            .background(c.bgSunken)
                            .padding(12.dp),
                    )
                }
            }

            if (loading) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.padding(vertical = 8.dp),
                ) {
                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = c.accent)
                    Text(stringResource(R.string.undo_checking_files), style = Leash.type.callout, color = c.textSecondary)
                }
            } else {
                val pv = preview
                val p = pv?.plan
                if (p != null) {
                    RaisedCard(Modifier.fillMaxWidth()) {
                        Row(
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Icon(
                                if (p.mode == UndoKind.Rewind) LeashIcons.undo else LeashIcons.subagent,
                                null,
                                Modifier.size(18.dp).padding(top = 2.dp),
                                tint = c.accent,
                            )
                            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                val titleRes = when (p.mode) {
                                    UndoKind.Rewind -> R.string.undo_mode_rewind_title
                                    UndoKind.NewSession -> R.string.undo_mode_new_title
                                    UndoKind.Fork -> R.string.undo_mode_fork_title
                                }
                                Text(stringResource(titleRes), style = Leash.type.callout.semibold(), color = c.textPrimary)
                                val desc = when (p.mode) {
                                    UndoKind.Rewind -> stringResource(R.string.undo_mode_rewind_desc, maxOf(0L, p.turnsRemoved - 1))
                                    UndoKind.NewSession -> stringResource(R.string.undo_mode_new_desc)
                                    UndoKind.Fork -> stringResource(R.string.undo_mode_fork_desc)
                                }
                                Text(desc, style = Leash.type.footnote, color = c.textSecondary)
                            }
                        }
                    }

                    if (p.canRevertFiles && p.changedFileCount > 0) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Icon(LeashIcons.diff, null, Modifier.size(16.dp), tint = c.attention)
                                Text(
                                    stringResource(R.string.undo_files_changed_count, p.changedFileCount),
                                    style = Leash.type.callout.semibold(),
                                    color = c.textPrimary,
                                )
                            }
                            Column(
                                Modifier
                                    .fillMaxWidth()
                                    .clip(LeashShapes.inset)
                                    .background(c.bgSunken)
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                p.changedFiles.take(8).forEach { file ->
                                    Text(
                                        file,
                                        style = Leash.type.mono,
                                        color = c.textSecondary,
                                        maxLines = 1,
                                        overflow = TextOverflow.MiddleEllipsis,
                                    )
                                }
                                if (p.changedFileCount > 8) {
                                    Text(
                                        stringResource(R.string.undo_files_more, p.changedFileCount - 8),
                                        style = Leash.type.caption,
                                        color = c.textTertiary,
                                    )
                                }
                            }
                            if (p.headChanged) {
                                Row(
                                    verticalAlignment = Alignment.Top,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Icon(LeashIcons.info, null, Modifier.size(15.dp).padding(top = 1.dp), tint = c.attention)
                                    Text(stringResource(R.string.undo_head_changed_note), style = Leash.type.caption, color = c.attention)
                                }
                            }
                        }
                    } else if (p.canRevertFiles) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(LeashIcons.done, null, Modifier.size(16.dp), tint = c.textSecondary)
                            Text(stringResource(R.string.undo_no_file_changes), style = Leash.type.footnote, color = c.textSecondary)
                        }
                    } else {
                        val reasonRes = when (p.fileRevertUnavailable) {
                            FileRevertUnavailable.NotGit -> R.string.undo_files_not_git
                            FileRevertUnavailable.MissingTree -> R.string.undo_files_missing_tree
                            else -> R.string.undo_files_no_checkpoint
                        }
                        Row(
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(LeashIcons.info, null, Modifier.size(15.dp).padding(top = 1.dp), tint = c.textTertiary)
                            Text(stringResource(reasonRes), style = Leash.type.footnote, color = c.textTertiary)
                        }
                    }

                    if (errorMessage != null) {
                        Text(
                            errorMessage!!,
                            style = Leash.type.footnote,
                            color = c.danger,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(LeashShapes.inset)
                                .background(c.danger.copy(alpha = 0.1f))
                                .padding(10.dp),
                        )
                    }

                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (p.canRevertFiles && p.changedFileCount > 0) {
                            LeashButton(
                                stringResource(R.string.undo_conversation_and_files, p.changedFileCount),
                                onClick = { runUndo(revertFiles = true) },
                                modifier = Modifier.fillMaxWidth(),
                                style = ButtonStyle.Destructive,
                                size = ButtonSize.Large,
                                enabled = !executing,
                            )
                            LeashButton(
                                stringResource(R.string.undo_conversation_only),
                                onClick = { runUndo(revertFiles = false) },
                                modifier = Modifier.fillMaxWidth(),
                                style = ButtonStyle.Tinted,
                                size = ButtonSize.Large,
                                enabled = !executing,
                            )
                        } else {
                            LeashButton(
                                stringResource(if (p.canRevertFiles) R.string.undo_to_this_point else R.string.undo_conversation_only),
                                onClick = { runUndo(revertFiles = false) },
                                modifier = Modifier.fillMaxWidth(),
                                style = ButtonStyle.Prominent,
                                size = ButtonSize.Large,
                                enabled = !executing,
                            )
                        }
                    }
                } else if (pv != null) {
                    val reasonRes = when (pv.unavailable) {
                        UndoUnavailable.Busy -> R.string.undo_unsupported_busy
                        UndoUnavailable.MessageNotFound -> R.string.undo_unsupported_not_found
                        else -> R.string.undo_unsupported_agent
                    }
                    Text(stringResource(reasonRes), style = Leash.type.callout, color = c.textSecondary)
                } else if (errorMessage != null) {
                    Text(errorMessage!!, style = Leash.type.footnote, color = c.danger)
                }
            }
            Spacer(Modifier.height(8.dp))
        }
    }
}
