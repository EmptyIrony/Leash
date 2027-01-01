package dev.leash.personal.core

import dev.leash.personal.core.protocol.NoticeKind
import dev.leash.personal.ui.chat.UserSegment

// A message sent into a running turn is taken up only once the step under way has finished. Until then the agent is still
// at that step, though the message already stands below it (ios Core/Chat/ChatStore+Carried.swift).

/** The step the agent is still at while a message sent into its turn waits. */
class CarriedStep(
    val step: ChatEntry,
    /** The user's own message is taken up once this step ends, for certain (see [ChatStore.surelyWaitsFor]). */
    val messageNext: Boolean,
) {
    /** As it was when this was made: the row that fades once the step has ended still shows the step. */
    val action: LiveAction = ActivityGroup(step.id, mutableListOf(step)).liveAction
    /** When it began; null when this device did not see it begin. */
    val startedAtMs: Long? get() = when (step) {
        is ChatEntry.Tool -> step.item.startedAtMs
        is ChatEntry.Subagent -> step.item.startedAtMs
        else -> null
    }
}

/** The step carried over the message(s) at the end of the transcript, the latest begun of several; null once the agent has gone on. */
val ChatStore.carriedStep: CarriedStep?
    get() {
        if (!running || !endsWithUserMessage) return null
        val step = openSteps().firstOrNull() ?: return null
        val own = entries.asReversed().takeWhile { it !== step }.any { it is ChatEntry.Message && it.item.isUsersOwnWords }
        return CarriedStep(step, messageNext = own && step is ChatEntry.Tool && surelyWaitsFor(step.item))
    }

internal val ChatStore.endsWithUserMessage: Boolean
    get() = (entries.lastOrNull() as? ChatEntry.Message)?.item?.role == MessageItem.Role.User

/**
 * The unfinished steps of the running turn that the agent waits for, latest first. Work it left in the background is not
 * among them: it has thought or written since, or, where an unfinished step may be either, it has gone on to another one.
 * Claude Code leaves no call unfinished that it does not wait for, whatever it thought or wrote after the call began.
 */
internal fun ChatStore.openSteps(): List<ChatEntry> {
    if (!running) return emptyList()
    val open = mutableListOf<ChatEntry>()
    var wentOn = false
    var laterTool = false
    var laterStep = false
    for (e in entries.asReversed()) {
        when (e) {
            is ChatEntry.Message -> when {
                // a turn the bridge runs begins with its own echo: anything else is an old turn, replayed without its end
                e.item.role == MessageItem.Role.User -> if (!e.item.synthetic) return emptyList()
                e.item.hasVisibleContent -> wentOn = true
            }
            is ChatEntry.Tool -> if (!e.item.isStepsTool) {
                if (e.item.isUnfinished && (endsEveryCall || !wentOn && (surelyWaitsFor(e.item) || !laterStep))) open += e
                laterTool = true
                laterStep = true
            }
            is ChatEntry.Subagent -> {
                if (!wentOn && e.item.isRunning && !laterTool) open += e
                laterStep = true
            }
            is ChatEntry.Stats -> return open
            is ChatEntry.Notice -> if (e.item.kind == NoticeKind.PromptFailed) return open
            is ChatEntry.Plan -> {}
        }
        if (wentOn && open.isEmpty() && !endsEveryCall) return open
    }
    return open
}

/** Claude Code ends the call of a command it moves to the background; the others may leave it unfinished and go on. */
private val ChatStore.endsEveryCall: Boolean get() = agent == "claude"

/** An unfinished call of this tool always holds the agent up. */
private fun ChatStore.surelyWaitsFor(t: ToolItem): Boolean = endsEveryCall || t.kind != "execute"

/** Not a "!" command, a "continue", or a project's note to the agent. */
private val MessageItem.isUsersOwnWords: Boolean
    get() = role == MessageItem.Role.User && !fromProject &&
        !text.trimStart().startsWith("<bash-input>") && !UserSegment.isContinuation(text)
