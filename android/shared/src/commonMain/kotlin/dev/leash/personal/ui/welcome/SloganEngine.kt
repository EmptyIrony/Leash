package dev.leash.personal.ui.welcome

import dev.leash.personal.core.AppState
import dev.leash.personal.ui.list.SessionGrouping
import kotlin.random.Random

/** The small tag beside a Welcome slogan; [Battery], [Pending], [Working], [Online] carry a number, [Project] a name. */
enum class SloganBadge { Battery, FullCharge, Pending, Working, Project, Online, LateNight, EarlyBird, MorningFlow, Midday, Afternoon, Evening, Night, Tgif, Weekend, Monday }

/** Which line Welcome shows; each app words it (Mac: MacSloganEngine's lines). */
enum class SloganKind(val badge: SloganBadge) {
    BatteryLow(SloganBadge.Battery), BatteryFull(SloganBadge.FullCharge),
    Pending(SloganBadge.Pending), Working(SloganBadge.Working), RecentProject(SloganBadge.Project), AllOnline(SloganBadge.Online),
    LateNight1(SloganBadge.LateNight), LateNight2(SloganBadge.LateNight), LateNight3(SloganBadge.LateNight),
    Dawn1(SloganBadge.EarlyBird), Dawn2(SloganBadge.EarlyBird),
    Morning1(SloganBadge.MorningFlow), Morning2(SloganBadge.MorningFlow), Morning3(SloganBadge.MorningFlow),
    Noon1(SloganBadge.Midday), Noon2(SloganBadge.Midday),
    Afternoon1(SloganBadge.Afternoon), Afternoon2(SloganBadge.Afternoon), Afternoon3(SloganBadge.Afternoon),
    Evening1(SloganBadge.Evening), Evening2(SloganBadge.Evening),
    Night1(SloganBadge.Night), Night2(SloganBadge.Night),
    Friday(SloganBadge.Tgif), Weekend(SloganBadge.Weekend), Monday(SloganBadge.Monday),
}

/**
 * One slogan: its [kind] and what its words need ([count]: a battery percentage, a number of requests, conversations or
 * agents; [project]: a folder's name; [hour] / [minute]: the time it was picked).
 */
data class Slogan(val kind: SloganKind, val count: Int = 0, val project: String? = null, val hour: Int = 0, val minute: Int = 0)

/** The battery when the computer has one. */
data class BatteryState(val percent: Int, val charging: Boolean)

/** What the slogans can mention. [isoDayOfWeek]: 1 Monday … 7 Sunday. */
data class SloganContext(
    val hour: Int,
    val minute: Int,
    val isoDayOfWeek: Int,
    val onlineCount: Int,
    val workingCount: Int,
    val pendingCount: Int,
    val recentProject: String?,
    val battery: BatteryState?,
)

/**
 * Welcome's playful one-liner (ios MacSloganEngine): a pool from the time of day, the weekday, the battery and what the
 * agents are doing, and a random pick that avoids repeating the last one. The Mac also weaves in the calendar and the city;
 * apps without those leave them out.
 */
object SloganEngine {
    fun context(state: AppState, hour: Int, minute: Int, isoDayOfWeek: Int, battery: BatteryState?): SloganContext {
        val recent = state.sessions.firstOrNull { !it.isTaskWorktree }?.let { s ->
            val (title, general) = SessionGrouping.folderTitle(s.cwd, if (s.isLocalWorkspace) null else state.home(s.agent))
            title.takeIf { !general && it.isNotEmpty() }
        }
        return SloganContext(
            hour = hour,
            minute = minute,
            isoDayOfWeek = isoDayOfWeek,
            onlineCount = maxOf(state.agents.count { it.isReady }, if (state.agentReady) 1 else 0),
            workingCount = state.running.size,
            pendingCount = state.pending.size,
            recentProject = recent,
            battery = battery,
        )
    }

    fun candidates(c: SloganContext): List<Slogan> {
        val pool = mutableListOf<Slogan>()
        fun add(kind: SloganKind, count: Int = 0, project: String? = null) { pool += Slogan(kind, count, project, c.hour, c.minute) }

        c.battery?.let { b ->
            if (!b.charging && b.percent <= 22) add(SloganKind.BatteryLow, b.percent)
            else if (b.charging && b.percent >= 95) add(SloganKind.BatteryFull, b.percent)
        }
        if (c.pendingCount > 0) add(SloganKind.Pending, c.pendingCount)
        if (c.workingCount > 0) add(SloganKind.Working, c.workingCount)
        c.recentProject?.let { add(SloganKind.RecentProject, project = it) }
        if (c.onlineCount >= 3) add(SloganKind.AllOnline, c.onlineCount)

        when (c.hour) {
            in 0..4 -> { add(SloganKind.LateNight1); add(SloganKind.LateNight2); add(SloganKind.LateNight3) }
            in 5..7 -> { add(SloganKind.Dawn1); add(SloganKind.Dawn2) }
            in 8..10 -> { add(SloganKind.Morning1); add(SloganKind.Morning2); add(SloganKind.Morning3) }
            in 11..13 -> { add(SloganKind.Noon1); add(SloganKind.Noon2) }
            in 14..17 -> { add(SloganKind.Afternoon1); add(SloganKind.Afternoon2, maxOf(1, c.onlineCount)); add(SloganKind.Afternoon3) }
            in 18..21 -> { add(SloganKind.Evening1); add(SloganKind.Evening2) }
            else -> { add(SloganKind.Night1); add(SloganKind.Night2) }
        }

        val weekend = c.isoDayOfWeek == 6 || c.isoDayOfWeek == 7
        when {
            c.isoDayOfWeek == 5 && c.hour >= 13 -> add(SloganKind.Friday)
            weekend -> add(SloganKind.Weekend)
            c.isoDayOfWeek == 1 && c.hour < 12 -> add(SloganKind.Monday)
        }
        return pool
    }

    /** A random candidate; with [forceNew], not [last] when there is another. Null for an empty pool. */
    fun pick(candidates: List<Slogan>, last: Slogan?, forceNew: Boolean, random: Random = Random.Default): Slogan? {
        if (candidates.isEmpty()) return null
        val filtered = if (forceNew && candidates.size > 1) candidates.filter { it != last } else candidates
        return filtered.ifEmpty { candidates }.random(random)
    }
}
