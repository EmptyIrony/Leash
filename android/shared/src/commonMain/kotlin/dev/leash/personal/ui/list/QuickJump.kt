package dev.leash.personal.ui.list

import dev.leash.personal.core.AppState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.folderShown
import dev.leash.personal.core.team.TeamThread

/**
 * The desktop's quick switcher (Ctrl+K, ios Overlays/MacQuickSwitcher): which conversations, Team threads and actions match the
 * typed text, best first. Actions come in as their id and the words they are found by (title, subtitle, keywords); the app
 * draws and runs them.
 */
object QuickJump {
    const val LIMIT = 18
    /** With nothing typed: the first few actions and the newest conversations. */
    const val EMPTY_ACTIONS = 5
    const val EMPTY_SESSIONS = 10

    data class Action(val id: String, val searchText: String)

    sealed interface Kind {
        data class Session(val session: SessionSummary) : Kind
        data class Thread(val thread: TeamThread) : Kind
        data class Act(val actionId: String) : Kind
    }

    data class Entry(val id: String, val kind: Kind, val score: Int)

    /** At most [LIMIT] entries for [query]: highest score first, then by id. */
    fun entries(query: String, actions: List<Action>, state: AppState, openThreads: List<TeamThread>): List<Entry> {
        val q = query.trim().lowercase()
        val out = mutableListOf<Entry>()
        actions.forEachIndexed { i, a ->
            if (q.isEmpty()) {
                if (i < EMPTY_ACTIONS) out += Entry("act:" + a.id, Kind.Act(a.id), 40 - i)
            } else {
                fuzzyScore(q, a.searchText)?.let { out += Entry("act:" + a.id, Kind.Act(a.id), it + 25) }
            }
        }
        state.sessions.forEachIndexed { i, s ->
            if (q.isEmpty()) {
                if (i < EMPTY_SESSIONS) {
                    val boost = if (s.pendingCount > 0) 500 else if (s.running) 250 else 100
                    out += Entry("ses:" + s.id, Kind.Session(s), boost - i)
                }
            } else {
                val text = (s.displayTitle ?: "") + " " + state.folderShown(s) + " " + state.agentLabel(s.agent)
                fuzzyScore(q, text)?.let {
                    val boost = if (s.pendingCount > 0) 40 else if (s.running) 20 else 0
                    out += Entry("ses:" + s.id, Kind.Session(s), it + boost)
                }
            }
        }
        for (t in openThreads) {
            if (q.isEmpty()) {
                out += Entry("thr:" + t.id, Kind.Thread(t), 150)
            } else {
                fuzzyScore(q, t.label + " " + t.title + " team thread " + (t.holder ?: ""))?.let { out += Entry("thr:" + t.id, Kind.Thread(t), it + 15) }
            }
        }
        return out.sortedWith(compareByDescending<Entry> { it.score }.thenBy { it.id }).take(LIMIT)
    }

    /**
     * How well [query] (already lowercased) matches [target]: a prefix 300, a substring 200 minus its length (at most 100), else
     * its letters in order with runs scoring more; null when they are not all there.
     */
    fun fuzzyScore(query: String, target: String): Int? {
        val lower = target.lowercase()
        if (lower.startsWith(query)) return 300
        if (query in lower) return 200 - minOf(lower.length, 100)
        var idx = 0
        var streak = 0
        var score = 0
        for (ch in query) {
            val found = lower.indexOf(ch, idx)
            if (found < 0) return null
            if (found == idx) { streak += 1; score += 10 + streak * 4 } else { streak = 0; score += 4 }
            idx = found + 1
        }
        return if (query.isNotEmpty()) score else null
    }

    /** Wraps around both ends (the switcher's arrow keys). */
    fun move(selected: Int, delta: Int, count: Int): Int = if (count <= 0) 0 else ((selected + delta) % count + count) % count
}
