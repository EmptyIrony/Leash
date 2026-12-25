package dev.leash.personal.ui.chat

import dev.leash.personal.core.OutboxItem
import dev.leash.personal.core.OutgoingMessage

/** The line under a message that is not in the transcript yet. */
enum class OutgoingNote {
    Sending, Waiting, NotSent, Unsure;

    /** The user decides: it does not go out by itself. */
    val offersSend: Boolean get() = this == NotSent || this == Unsure
    val offersDiscard: Boolean get() = this != Sending

    companion object {
        /**
         * What to say about [m]: nothing while it is confirmed quickly. [online]: its conversation is on a working link; [slow]: it
         * has been for a while ([SLOW_MS]) and the message is still here.
         */
        fun of(m: OutgoingMessage, online: Boolean, slow: Boolean): OutgoingNote? = when {
            m.state == OutboxItem.State.Unsure -> Unsure
            m.state.isNotSent -> NotSent
            !online -> Waiting
            !slow -> null
            m.underWay -> Sending
            else -> Waiting
        }

        const val SLOW_MS = 2_000L
    }
}
