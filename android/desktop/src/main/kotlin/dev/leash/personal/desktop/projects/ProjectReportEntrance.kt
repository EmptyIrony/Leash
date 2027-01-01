package dev.leash.personal.desktop.projects

import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import dev.leash.personal.desktop.app.DesktopPrefs
import kotlinx.coroutines.delay

/** What of a report's page has arrived. Stats, outputs and the text are there from the start. */
internal enum class ReportStage { Blank, Hero, Ring, Metrics, All }

/**
 * A report's entrance, with the Mac's timing (ios ProjectReportView `arrive`): the hero, then the ring, the metrics and the
 * lanes. Once [still] nothing on the page is animated any more: what [progress] returns is a constant, so a page at rest asks
 * for no frames.
 */
@Stable
internal class ReportEntrance(still: Boolean) {
    var stage by mutableStateOf(if (still) ReportStage.All else ReportStage.Blank)
        private set
    var still by mutableStateOf(still)
        private set

    /** The hero comes in before the report itself is there: its head is known from the list. */
    fun begin() {
        if (stage == ReportStage.Blank) stage = ReportStage.Hero
    }

    /** The rest, once the report is there. */
    suspend fun play() {
        for ((pause, next) in STEPS) {
            if (still) return
            delay(pause)
            if (still) return
            stage = next
        }
        delay(DRAWING_MS)
        still = true
    }

    /** Everything at once: the reader has moved on. */
    fun settle() {
        stage = ReportStage.All
        still = true
    }

    /** 0 before [from] is reached, then on to 1 by [spec], begun [waitMs] later. */
    @Composable
    fun progress(from: ReportStage, spec: FiniteAnimationSpec<Float>, waitMs: Long = 0): State<Float> {
        if (still) return Arrived
        var due by remember { mutableStateOf(waitMs == 0L) }
        val reached = stage >= from
        if (!due) LaunchedEffect(reached) {
            if (reached) {
                delay(waitMs)
                due = true
            }
        }
        return animateFloatAsState(if (reached && due) 1f else 0f, spec, label = "reportEntrance")
    }

    private companion object {
        val STEPS = listOf(100L to ReportStage.Ring, 150L to ReportStage.Metrics, 200L to ReportStage.All)
        const val DRAWING_MS = 800L
        val Arrived: State<Float> = mutableFloatStateOf(1f)
    }
}

/** The reports that were opened on this device (ios `projectsSeenReports`): no dot on those, and no entrance. */
@Stable
internal class SeenReports(private val prefs: DesktopPrefs = DesktopPrefs(null)) {
    private var ids by mutableStateOf(prefs.string(KEY)?.split(' ')?.filter { it.isNotEmpty() }.orEmpty())

    operator fun contains(reportId: String): Boolean = reportId in ids

    fun mark(reportId: String) {
        if (reportId in ids) return
        ids = (ids + reportId).takeLast(KEPT)
        prefs.set(KEY, ids.joinToString(" "))
    }

    companion object {
        const val KEY = "projectsSeenReports"
        private const val KEPT = 200
    }
}
