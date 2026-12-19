package dev.leash.personal.ui.team

import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamNext
import dev.leash.personal.core.team.TeamThread
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

// The Team Orbit stage (ios LeashMac Team/TeamOrbitCanvas + TeamOrbitLayers): which relay arcs connect the agent nodes, and
// where the nodes, arcs, arrowheads, labels and travelling particles sit. Plain numbers, so the desktop's Canvas draws them.

/** How a link between two agents looks. */
enum class OrbitLinkStyle {
    /** A handoff note being written right now (a bright stream). */
    HandingOff,
    /** A hand-over waiting for your approval (amber). */
    Approval,
    /** The next hop when the turn ends, or a hovered quick hand-over button (dashed, moving). */
    NextHop,
    /** The last relay (from -> holder) of a thread. */
    ActiveRelay,
}

/** The pill at a link's apex; the screen words it. */
sealed interface OrbitLinkLabel {
    data object HandOver : OrbitLinkLabel
    data object HandingOff : OrbitLinkLabel
    data object Approve : OrbitLinkLabel
    data object Next : OrbitLinkLabel
    data class Ref(val ref: String) : OrbitLinkLabel
    data class Round(val n: Int) : OrbitLinkLabel
}

data class OrbitLink(
    val id: String,
    val from: String,
    val to: String,
    val style: OrbitLinkStyle,
    val label: OrbitLinkLabel?,
    val emphasized: Boolean,
)

/** A hovered quick hand-over button on a card: the arc it would draw. */
data class OrbitPreview(val from: String, val to: String)

/**
 * The links on the stage: the hovered hand-over preview first, then per open thread the note being written, else the approval,
 * else the next hop, plus its last relay. One link per style and direction.
 */
fun teamOrbitLinks(board: TeamBoard, focused: TeamThread?, preview: OrbitPreview?): List<OrbitLink> {
    val result = mutableListOf<OrbitLink>()
    val seen = mutableSetOf<String>()
    fun add(key: String, link: () -> OrbitLink) {
        if (seen.add(key)) result += link()
    }
    if (preview != null && preview.from != preview.to) {
        val key = "preview:${preview.from}>${preview.to}"
        add(key) { OrbitLink(key, preview.from, preview.to, OrbitLinkStyle.NextHop, OrbitLinkLabel.HandOver, emphasized = true) }
    }
    for (t in board.open) {
        val isFocused = focused?.id == t.id
        val handoff = t.handoff
        val approval = t.approval
        val next = t.next
        val holder = t.holder
        when {
            handoff is TeamHandoff.Writing && holder != null && handoff.from != holder -> {
                val key = "handoff:${handoff.from}>$holder"
                add(key) { OrbitLink(key, handoff.from, holder, OrbitLinkStyle.HandingOff, OrbitLinkLabel.HandingOff, emphasized = true) }
            }
            approval != null && approval.from != approval.to -> {
                val key = "approval:${approval.from}>${approval.to}"
                add(key) { OrbitLink(key, approval.from, approval.to, OrbitLinkStyle.Approval, OrbitLinkLabel.Approve, isFocused || focused == null) }
            }
            next is TeamNext.HandOver && holder != null && holder != next.to -> {
                val key = "next:$holder>${next.to}"
                add(key) {
                    OrbitLink(key, holder, next.to, OrbitLinkStyle.NextHop, t.ref?.let { OrbitLinkLabel.Ref(it) } ?: OrbitLinkLabel.Next, isFocused || focused == null)
                }
            }
        }
        val from = t.from
        if (from != null && holder != null && from != holder) {
            val key = "relay:$from>$holder"
            add(key) {
                val label = if (!isFocused) null else if (t.round > 1) OrbitLinkLabel.Round(t.round) else t.ref?.let { OrbitLinkLabel.Ref(it) }
                OrbitLink(key, from, holder, OrbitLinkStyle.ActiveRelay, label, emphasized = isFocused)
            }
        }
    }
    return result
}

/** The arcs move (dash phase, particles) only when something on them is live, emphasized or previewed. */
fun teamOrbitAnimates(links: List<OrbitLink>, previewing: Boolean, reduceMotion: Boolean): Boolean {
    if (reduceMotion || links.isEmpty()) return false
    if (previewing) return true
    return links.any { it.style != OrbitLinkStyle.ActiveRelay || it.emphasized }
}

/** A thread dropped on an agent's node hands it over, unless that agent holds it or a note is being written. */
fun teamOrbitDropAllowed(board: TeamBoard, threadId: String, agent: String): Boolean {
    val t = board.thread(threadId) ?: return false
    return t.holder != agent && t.handoff == null
}

/** The agent whose tint lights the stage: the filter, else the previewed target, the focused holder, a running holder. */
fun teamOrbitGlowAgent(board: TeamBoard, filterAgent: String?, preview: OrbitPreview?, focused: TeamThread?): String? =
    filterAgent ?: preview?.to ?: focused?.holder ?: board.open.firstOrNull { it.running }?.holder

/** A node the focused thread or the preview is about to reach (drawn with a dashed border). */
fun teamOrbitIncoming(agent: String, focused: TeamThread?, preview: OrbitPreview?): Boolean =
    preview?.to == agent || focused?.next == TeamNext.HandOver(agent) || focused?.approval?.to == agent

data class OrbitPoint(val x: Float, val y: Float)

/** One quadratic curve: start, control, end. */
data class OrbitQuad(val p0: OrbitPoint, val ctrl: OrbitPoint, val p2: OrbitPoint)

/** A link placed on the stage: its curve, label point, arrowhead strokes, and how strongly it is drawn. */
data class OrbitArc(
    val link: OrbitLink,
    val index: Int,
    val curve: OrbitQuad,
    val apex: OrbitPoint,
    val headTip: OrbitPoint,
    val headA: OrbitPoint,
    val headB: OrbitPoint,
    val baseAlpha: Float,
    val lineWidth: Float,
)

object TeamOrbitGeometry {
    /** Gap between the node cards (dp). */
    const val SPACING = 14f
    /** Height at which arcs leave and reach the nodes' centres. */
    const val ANCHOR_Y = 26f
    /** The dashed constellation rail's height, and its bump between nodes. */
    const val RAIL_Y = 28f
    const val RAIL_LIFT_Y = 18f
    /** Where along an arc its arrowhead sits. */
    const val ARROW_T = 0.88f

    /** The centre of each of [count] equal node cards across [width]. */
    fun anchors(width: Float, count: Int): List<OrbitPoint> {
        if (count <= 0) return emptyList()
        val card = (width - SPACING * (count - 1)) / count
        return List(count) { i -> OrbitPoint(i * (card + SPACING) + card / 2, ANCHOR_Y) }
    }

    /** The quiet rail through all nodes: one bump per neighbour pair. */
    fun rail(centers: List<OrbitPoint>): List<OrbitQuad> =
        (1 until centers.size).map { i ->
            val a = OrbitPoint(centers[i - 1].x, RAIL_Y)
            val b = OrbitPoint(centers[i].x, RAIL_Y)
            OrbitQuad(a, OrbitPoint((a.x + b.x) / 2, RAIL_LIFT_Y), b)
        }

    fun quadPoint(q: OrbitQuad, t: Float): OrbitPoint {
        val mt = 1 - t
        return OrbitPoint(
            mt * mt * q.p0.x + 2 * mt * t * q.ctrl.x + t * t * q.p2.x,
            mt * mt * q.p0.y + 2 * mt * t * q.ctrl.y + t * t * q.p2.y,
        )
    }

    fun quadTangent(q: OrbitQuad, t: Float): OrbitPoint {
        val mt = 1 - t
        return OrbitPoint(
            2 * mt * (q.ctrl.x - q.p0.x) + 2 * t * (q.p2.x - q.ctrl.x),
            2 * mt * (q.ctrl.y - q.p0.y) + 2 * t * (q.p2.y - q.ctrl.y),
        )
    }

    /** Every link between two known, different members, placed over nodes [anchors] apart. */
    fun arcs(memberIds: List<String>, links: List<OrbitLink>, centers: List<OrbitPoint>): List<OrbitArc> {
        if (centers.size < 2 || links.isEmpty()) return emptyList()
        val index = memberIds.withIndex().associate { (i, id) -> id to i }
        val out = mutableListOf<OrbitArc>()
        links.forEachIndexed { idx, link ->
            val fromIdx = index[link.from] ?: return@forEachIndexed
            val toIdx = index[link.to] ?: return@forEachIndexed
            if (fromIdx == toIdx || fromIdx !in centers.indices || toIdx !in centers.indices) return@forEachIndexed
            val p0 = OrbitPoint(centers[fromIdx].x, ANCHOR_Y)
            val p2 = OrbitPoint(centers[toIdx].x, ANCHOR_Y)
            val lift = if (abs(toIdx - fromIdx) > 1) 4f else if (idx % 2 == 0) 10f else 15f
            val q = OrbitQuad(p0, OrbitPoint((p0.x + p2.x) / 2, lift), p2)
            val tip = quadPoint(q, ARROW_T)
            val tan = quadTangent(q, ARROW_T)
            val angle = atan2(tan.y, tan.x)
            val len = if (link.emphasized) 6.5f else 5f
            out += OrbitArc(
                link = link,
                index = idx,
                curve = q,
                apex = quadPoint(q, 0.5f),
                headTip = tip,
                headA = OrbitPoint(tip.x - len * cos(angle - 0.55f), tip.y - len * sin(angle - 0.55f)),
                headB = OrbitPoint(tip.x - len * cos(angle + 0.55f), tip.y - len * sin(angle + 0.55f)),
                baseAlpha = if (link.emphasized) 0.95f else if (link.style == OrbitLinkStyle.ActiveRelay) 0.45f else 0.75f,
                lineWidth = if (link.emphasized) 2.4f else 1.5f,
            )
        }
        return out
    }

    /** Whether an arc carries a travelling particle while the stage animates. */
    fun hasParticle(arc: OrbitArc): Boolean = arc.link.style != OrbitLinkStyle.ActiveRelay || arc.link.emphasized

    /** Where along its arc the particle is after [seconds] (0..1): a note in writing travels faster; arcs are staggered. */
    fun particleT(arc: OrbitArc, seconds: Double): Float {
        val speed = if (arc.link.style == OrbitLinkStyle.HandingOff) 0.72 else 0.42
        val v = (seconds * speed + arc.index * 0.31) % 1.0
        return (if (v < 0) v + 1.0 else v).toFloat()
    }

    /** The dashed next-hop stroke's phase after [seconds] (it flows towards the target). */
    fun dashPhase(seconds: Double): Float = (-seconds * 28).toFloat()
}
