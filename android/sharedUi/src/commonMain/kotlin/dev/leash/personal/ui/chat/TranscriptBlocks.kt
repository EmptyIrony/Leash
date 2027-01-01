package dev.leash.personal.ui.chat

import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.FileRef
import dev.leash.personal.core.StepRowModel
import dev.leash.personal.core.isStreamingMessage
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.ui.markdown.MarkdownStreamSanitizer
import dev.leash.personal.ui.markdown.MessageBlocks
import dev.leash.personal.ui.markdown.inlineBlocks
import dev.leash.personal.ui.markdown.markdownBlocks
import dev.leash.personal.ui.markdown.plainBlocks

/**
 * The messages in this row of a transcript, for a selection that reaches over rows that are not on screen: the texts its view
 * ([DisplayRow], [ProjectNoteRow]) makes selectable, under the same numbers. Empty for a row without such texts (tools, a notice).
 * Change one together with the other.
 */
fun DisplayItem.messageBlocks(store: ChatStore, liveTail: Boolean, unfolded: Boolean, statusLabel: (ProjectEvent) -> String): List<MessageBlocks> {
    val translates = store.thoughtTranslator?.state?.value?.enabled == true
    fun steps(rows: List<StepRowModel>, translate: Boolean): List<MessageBlocks> {
        val folded = if (unfolded) IntRange.EMPTY else foldedSteps(rows.size)
        return rows.mapIndexedNotNull { i, row ->
            if (i in folded) return@mapIndexedNotNull null
            when (val kind = row.kind) {
                is StepRowModel.Kind.Thought -> MessageBlocks(i, inlineBlocks(kind.item.displayedThoughtText(translate && translates)))
                is StepRowModel.Kind.Note -> MessageBlocks(i, inlineBlocks(kind.item.text.trim()))
                else -> null
            }
        }
    }
    return when (this) {
        is DisplayItem.Answer -> listOf(MessageBlocks(0, markdownBlocks(item.text, live = liveTail && store.isStreamingMessage(item))))
        is DisplayItem.Thought -> {
            val words = item.displayedThoughtText(store.isGemini && translates)
            val live = liveTail && store.isStreamingMessage(item)
            listOf(MessageBlocks(0, inlineBlocks(if (live) MarkdownStreamSanitizer.sanitizeInline(words) else words)))
        }
        is DisplayItem.User -> {
            val note = item.project?.takeIf { it.kind != ProjectNoteKind.Reply }
            if (note != null) listOf(MessageBlocks(0, projectNoteBlocks(note, item.text, unfolded, statusLabel)))
            else UserSegment.parse(FileRef.extractLinks(item.text).first).mapIndexedNotNull { i, s ->
                when (s) {
                    is UserSegment.Text -> MessageBlocks(i, plainBlocks(s.text))
                    is UserSegment.ShellInput -> MessageBlocks(i, plainBlocks(s.command))
                    else -> null
                }
            }
        }
        is DisplayItem.Activity ->
            if (group.id in store.expandedGroups) steps(StepRowModel.build(group.steps), store.isGeminiTurn(group)) else emptyList()
        is DisplayItem.Segment ->
            if (segment.id in store.expandedGroups) steps(StepRowModel.build(segment.steps), store.isGemini) else emptyList()
        is DisplayItem.Checklist, is DisplayItem.Stats, is DisplayItem.Notice, is DisplayItem.PlanDoc, is DisplayItem.Changes -> emptyList()
    }
}
