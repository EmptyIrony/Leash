package dev.leash.personal.ui.chat

import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp

/** How close to the end a person's scroll has to stop to follow the newest output again. */
private val REPIN_DISTANCE = 48.dp

/** As an offset into the last row: beyond any end, which the list then stops at. */
private const val PAST_THE_END = Int.MAX_VALUE / 4

/**
 * Where a transcript was left: at its end ([rows] is empty), or with these rows on screen, each with the distance of its top
 * from the top of the list. Rows are named by their key: what came or went meanwhile does not move the place.
 */
class TranscriptPlace(val rows: List<Pair<Any, Int>>)

/** The places of the conversations left last, for as long as the app runs. */
class TranscriptPlaces {
    private val places = LinkedHashMap<String, TranscriptPlace>()

    /** How tall the dock over the transcript's end was last: a transcript that opens leaves that room from its first frame. */
    var dockPx = 0

    operator fun get(sessionId: String): TranscriptPlace? = places[sessionId]

    operator fun set(sessionId: String, place: TranscriptPlace) {
        places.remove(sessionId)
        places[sessionId] = place
        if (places.size > KEPT) places.remove(places.keys.first())
    }

    private companion object { const val KEPT = 64 }
}

/**
 * Keeps a transcript at its newest row until a person scrolls away from it ([TranscriptPinController] decides). What
 * [FollowTranscriptEnd] or [contentGrew] hear of is at the end in the same frame; what else grows, in the next one.
 */
@Stable
class TranscriptFollower(val list: LazyListState, pinned: Boolean) {
    private val pin = TranscriptPinController(pinned)
    private var userScrolls by mutableIntStateOf(0)
    internal var repinPx = 0f

    /** The list follows its end. */
    var pinned by mutableStateOf(pinned)
        private set

    /** For the list's `nestedScroll`: hears a finger and its fling, and not what the list does itself. */
    val userScroll = object : NestedScrollConnection {
        override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
            if (consumed.y != 0f && !pin.isSelfScrolling) {
                pin.onUserScrollMoved(nearEnd())
                userScrolls++
                this@TranscriptFollower.pinned = pin.pinned
            }
            return Offset.Zero
        }
    }

    /** Goes to the end and follows it from now on (a message was sent). */
    fun pinToEnd() {
        follows(true)
        val last = list.layoutInfo.totalItemsCount - 1
        if (last >= 0) list.requestScrollToItem(last, PAST_THE_END)
    }

    /** Stays where it is, whatever comes (a row was opened to be read). */
    fun unpin() = follows(false)

    /** [pinToEnd], gliding there. */
    suspend fun glideToEnd() {
        follows(true)
        val last = list.layoutInfo.totalItemsCount - 1
        if (last >= 0) selfScroll { list.animateScrollToItem(last, PAST_THE_END) }
    }

    /** A row is about to be laid out taller (LocalContentGrew). */
    fun contentGrew() = keepEnd(list.layoutInfo.totalItemsCount - 1)

    /** Puts the row at [index] with its top at [top]: older rows came in above it. */
    suspend fun holdRow(index: Int, top: Int) = selfScroll {
        list.scrollToItem(index, maxOf(0, -top))
        if (top > 0) list.scrollBy(-top.toFloat())
    }

    /** Where it is now, null while there is nothing in it. [isRow] tells its rows from what else the list holds. */
    fun place(isRow: (Any) -> Boolean): TranscriptPlace? {
        val rows = list.layoutInfo.visibleItemsInfo.filter { isRow(it.key) }.map { it.key to it.offset }
        return if (rows.isEmpty()) null else if (pinned) TranscriptPlace(emptyList()) else TranscriptPlace(rows)
    }

    /** The end moves with the next layout: it is there at once, if the list stood at the end and nobody scrolls. */
    internal fun keepEnd(last: Int) {
        if (last >= 0 && pin.pinned && !list.isScrollInProgress && !list.canScrollForward) list.requestScrollToItem(last, PAST_THE_END)
    }

    internal suspend fun follow() = snapshotFlow {
        val info = list.layoutInfo
        val last = info.visibleItemsInfo.lastOrNull()
        userScrolls to TranscriptSnapshot(
            totalItems = info.totalItemsCount,
            isScrollInProgress = list.isScrollInProgress,
            nearEnd = nearEnd(),
            atExactEnd = !list.canScrollForward,
            layoutSignature = listOf(
                info.totalItemsCount, last?.index, last?.key, (last?.offset ?: 0) + (last?.size ?: 0),
                info.viewportEndOffset, info.afterContentPadding,
            ),
        )
    }.collect { (_, snapshot) ->
        val action = pin.onSnapshot(snapshot)
        pinned = pin.pinned
        if (action.followEnd) selfScroll { list.scrollToItem(list.layoutInfo.totalItemsCount - 1, PAST_THE_END) }
    }

    private fun follows(value: Boolean) {
        pin.setExternalPinned(value)
        pinned = value
    }

    private suspend fun selfScroll(scroll: suspend () -> Unit) {
        pin.beginSelfScroll()
        try { scroll() } finally { pin.endSelfScroll() }
    }

    private fun nearEnd(): Boolean {
        if (!list.canScrollForward) return true
        val info = list.layoutInfo
        val last = info.visibleItemsInfo.lastOrNull() ?: return true
        if (last.index < info.totalItemsCount - 1) return false
        return last.offset + last.size - (info.viewportEndOffset - info.afterContentPadding) <= repinPx
    }

    companion object {
        /**
         * For a transcript with [rows] (their keys), after [before] other items of the list, that was left at [place]. Without a
         * place, or when none of its rows is there any more, it opens at its end. Its first frame is there already.
         */
        fun open(place: TranscriptPlace?, rows: List<Any>, before: Int): TranscriptFollower {
            for ((key, top) in place?.rows.orEmpty()) {
                val i = rows.indexOf(key)
                if (i >= 0) return TranscriptFollower(LazyListState(before + i, maxOf(0, -top)), pinned = false)
            }
            val list = if (rows.isEmpty()) LazyListState() else LazyListState(before + rows.lastIndex, PAST_THE_END)
            return TranscriptFollower(list, pinned = true)
        }
    }
}

/**
 * Runs [follower] where its list is composed. [lastRow] is the index of the transcript's last row in the list (-1: none yet);
 * [changes] are what its height or its rows depend on.
 */
@Composable
fun FollowTranscriptEnd(follower: TranscriptFollower, lastRow: Int, vararg changes: Any?) {
    val now = listOf(lastRow, *changes)
    val repinPx = with(LocalDensity.current) { REPIN_DISTANCE.toPx() }
    val seen = remember(follower) { arrayOfNulls<List<Any?>>(1) }
    // runs before the layout that shows the change
    SideEffect {
        follower.repinPx = repinPx
        if (seen[0] != now) {
            seen[0] = now
            follower.keepEnd(lastRow)
        }
    }
    LaunchedEffect(follower) { follower.follow() }
}
