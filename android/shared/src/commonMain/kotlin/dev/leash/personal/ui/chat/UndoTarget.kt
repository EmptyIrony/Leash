package dev.leash.personal.ui.chat

import dev.leash.personal.core.MessageItem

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
