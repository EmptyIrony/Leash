package dev.leash.personal.desktop.chat

/**
 * Snapshot of the transcript list's scroll and layout state fed into [TranscriptPinController.onSnapshot].
 */
internal data class TranscriptSnapshot(
    val totalItems: Int,
    val isScrollInProgress: Boolean,
    val nearEnd: Boolean,
    val atExactEnd: Boolean,
    val layoutSignature: Any,
)

/**
 * Decision produced by [TranscriptPinController.onSnapshot].
 */
internal data class TranscriptPinAction(
    val pinned: Boolean,
    val pinnedChanged: Boolean,
    val followEnd: Boolean,
)

/**
 * Decides whether a transcript stays pinned to its newest row and when it should jump to follow the end.
 *
 * Only a person's scroll (wheel, touchpad, scrollbar drag, touch, keyboard) can change pinning: rows arriving, rows growing,
 * window or composer resizing, the history loader appearing or disappearing, and programmatic jumps never unpin.
 */
internal class TranscriptPinController(initialPinned: Boolean = true) {
    var pinned: Boolean = initialPinned
        private set

    private var selfScrollDepth: Int = 0
    private var scrollbarScrollDepth: Int = 0
    private var userScrollSignalVersion: Int = 0
    private var handledUserScrollVersion: Int = 0
    private var wasUserScrolling: Boolean = false
    private var needsFollow: Boolean = initialPinned
    private var lastLayoutSignature: Any? = null

    val isSelfScrolling: Boolean get() = selfScrollDepth > 0

    fun beginSelfScroll() {
        selfScrollDepth++
    }

    fun endSelfScroll() {
        if (selfScrollDepth > 0) selfScrollDepth--
    }

    /** Called when the user starts moving the vertical scrollbar. */
    fun beginScrollbarScroll() {
        scrollbarScrollDepth++
    }

    /**
     * Called when a vertical scrollbar step finishes. Updates [pinned] from [nearEnd] immediately so a drag or track click
     * cannot be overridden by a follow-the-end jump. Returns true when [pinned] changed.
     */
    fun endScrollbarScroll(nearEnd: Boolean): Boolean {
        if (scrollbarScrollDepth > 0) scrollbarScrollDepth--
        return recordUserScroll(nearEnd)
    }

    /**
     * Called from a NestedScrollConnection when user or fling scroll moved the list (`consumed.y != 0`). Updates [pinned]
     * from [nearEnd] immediately. Returns true when [pinned] changed.
     */
    fun onUserScrollMoved(nearEnd: Boolean): Boolean = recordUserScroll(nearEnd)

    private fun recordUserScroll(nearEnd: Boolean): Boolean {
        userScrollSignalVersion++
        needsFollow = false
        val old = pinned
        pinned = nearEnd
        return pinned != old
    }

    /** Syncs an external pin change (jump-to-latest button, sending a message, continuing a turn). */
    fun setExternalPinned(value: Boolean) {
        pinned = value
        needsFollow = value
    }

    /**
     * Evaluates a new list snapshot. Always resolves user-scroll pinning before deciding whether to follow the end, so
     * follow-the-end can never race ahead of a user's unpin.
     */
    fun onSnapshot(snapshot: TranscriptSnapshot): TranscriptPinAction {
        val userScrollNow = (snapshot.isScrollInProgress && selfScrollDepth == 0) || scrollbarScrollDepth > 0
        val userScrollJustEnded = wasUserScrolling && !userScrollNow
        val hadUserSignal = userScrollSignalVersion != handledUserScrollVersion
        val userCausedChange = userScrollNow || userScrollJustEnded || hadUserSignal

        wasUserScrolling = userScrollNow
        handledUserScrollVersion = userScrollSignalVersion

        val oldPinned = pinned
        if (userCausedChange) {
            pinned = snapshot.nearEnd
            needsFollow = false
            lastLayoutSignature = snapshot.layoutSignature
        } else if (selfScrollDepth == 0) {
            val layoutChanged = lastLayoutSignature != snapshot.layoutSignature
            lastLayoutSignature = snapshot.layoutSignature
            if (pinned && (needsFollow || layoutChanged) && !snapshot.atExactEnd && snapshot.totalItems > 0) {
                needsFollow = true
            } else if (snapshot.atExactEnd) {
                needsFollow = false
            }
        }

        val shouldFollow = pinned && needsFollow && !userScrollNow && selfScrollDepth == 0 && !snapshot.atExactEnd && snapshot.totalItems > 0
        if (shouldFollow) {
            needsFollow = false
        }
        return TranscriptPinAction(
            pinned = pinned,
            pinnedChanged = pinned != oldPinned,
            followEnd = shouldFollow,
        )
    }
}
