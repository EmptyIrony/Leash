package dev.leash.personal.core

/**
 * How long the link to the bridge is waited for: when a silent one counts as dead, and how long one being opened gets. Bytes
 * still under way get their time at [SLOWEST_BYTES_PER_SECOND], so a long upload or a large transcript on a slow link is not
 * taken for a dead one. The bridge measures its side the same way (bridge-rs server.rs). Times are in ms.
 */
class LinkTiming {
    /** Bytes given to the socket so far, and how many of them a pong has confirmed. */
    var sent = 0L
        private set
    private var confirmed = 0L
    /** Announced by the bridge (`bulk`) and not here yet. */
    private var announced = 0L

    fun sending(bytes: Int) { sent += bytes }
    /** The answer to a ping sent when [sent] was [mark]: everything before it has arrived. */
    fun confirmedUpTo(mark: Long) { confirmed = maxOf(confirmed, mark) }
    fun bulk(bytes: Long) { announced += maxOf(0, bytes) }
    fun arrived(bytes: Int) { if (bytes >= BULK_FRAME) announced = maxOf(0, announced - bytes) }

    private fun extra(bytes: Long, most: Long) = minOf(most, bytes * 1000 / SLOWEST_BYTES_PER_SECOND)

    /** When a link being opened is given up: it has until [OPEN_MS] to open, and from there until the bridge's `ready`. */
    fun openingDeadline(startedAt: Long, openedAt: Long?): Long =
        if (openedAt == null) startedAt + OPEN_MS else openedAt + READY_MS + extra(announced, MOST_EXTRA_FOR_READY_MS)

    /** When a link whose ping is still unanswered counts as dead. Any frame that arrives is a sign of life. */
    fun deadline(pingedAt: Long, heardAt: Long, patienceMs: Long, mostExtraMs: Long = MOST_EXTRA_MS): Long =
        maxOf(pingedAt, heardAt) + patienceMs + extra(sent - confirmed + announced, mostExtraMs)

    companion object {
        const val PING_EVERY_MS = 15_000L
        /** A ping's answer, on a link with nothing else under way. */
        const val PONG_MS = 10_000L
        /** The same when there is a reason to doubt the link (back in front, another network). */
        const val CHECK_MS = 5_000L
        /** Built-in Tailscale first has to find its way over the new network. */
        const val CHECK_THROUGH_TAILNET_MS = 10_000L
        /** Until the WebSocket is open: an unreachable host is reported after this. */
        const val OPEN_MS = 20_000L
        /** From there until the bridge's `ready`. */
        const val READY_MS = 30_000L
        const val SLOWEST_BYTES_PER_SECOND = 16L * 1024
        /** At most this much more for bytes under way. */
        const val MOST_EXTRA_MS = 10 * 60_000L
        const val MOST_EXTRA_FOR_READY_MS = 2 * 60_000L
        /** The same when there is a reason to doubt the link: what was given to a dead one must not hide that for minutes. */
        const val MOST_EXTRA_FOR_CHECK_MS = 30_000L
        /** The bridge announces frames from this size on. */
        const val BULK_FRAME = 64 * 1024
        /** A changed network is acted on once it has been quiet this long, and starts at most one connection every [NETWORK_SPACING_MS]. */
        const val NETWORK_SETTLE_MS = 500L
        const val NETWORK_SPACING_MS = 3_000L
    }
}

/**
 * How much of a transcript is asked for at once. A page that did not come in time is asked for again in smaller ones, until the
 * network changes.
 */
class PageSize {
    /** Null: as large as the bridge makes them. */
    var bytes: Long? = null
        private set

    fun missed(afterMs: Long, timedOut: Boolean) {
        if (timedOut || afterMs >= SLOW_MS) bytes = maxOf(SMALLEST, (bytes ?: STANDARD) / 4)
    }

    fun reset() { bytes = null }

    private companion object {
        /** The bridge's own page, and the smallest it makes (bridge-rs snapshot.rs). */
        const val STANDARD = 512L * 1024
        const val SMALLEST = 64L * 1024
        /** A connection that goes sooner did not go because of the page. */
        const val SLOW_MS = 10_000L
    }
}

/** How many bytes [text] takes on the wire. */
internal fun utf8Size(text: String): Int {
    var n = 0
    for (c in text) n += when {
        c.code < 0x80 -> 1
        c.code < 0x800 || c.isSurrogate() -> 2   // a surrogate pair is 4 bytes
        else -> 3
    }
    return n
}
