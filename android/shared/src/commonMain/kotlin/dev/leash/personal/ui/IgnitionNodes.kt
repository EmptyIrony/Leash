package dev.leash.personal.ui

import dev.leash.personal.core.AgentInfo

/** One agent's capsule in the cold-boot ignition: its id, a short monospaced call sign, and whether it is up. */
data class IgnitionNode(val id: String, val callsign: String, val isReady: Boolean)

/** Which agents the ignition shows (ios MacIgnitionOverlay.resolveNodes): Antigravity, Claude, Codex first, at most four. */
object IgnitionNodes {
    private val canonical = listOf("agy", "claude", "codex")
    const val MAX = 4

    /** No agents yet (not connected): the three known ones, lit. */
    fun resolve(agents: List<AgentInfo>): List<IgnitionNode> {
        if (agents.isEmpty()) return canonical.map { IgnitionNode(it, callsign(it, it), true) }
        val rank = { id: String -> canonical.indexOf(id).let { if (it < 0) canonical.size else it } }
        return agents.sortedWith(compareBy<AgentInfo>({ rank(it.id) }, { it.id })).take(MAX)
            .map { IgnitionNode(it.id, callsign(it.id, it.label), it.isReady) }
    }

    fun callsign(id: String, fallback: String): String = when (id) {
        "agy" -> "AGY"
        "claude" -> "CLAUDE"
        "codex" -> "CODEX"
        else -> fallback.trim().take(8).uppercase()
    }
}
