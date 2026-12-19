package dev.leash.personal.ui.chat

import androidx.compose.runtime.Composable
import dev.leash.personal.core.ActivitySummary
import dev.leash.personal.core.DurationPart
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.LiveAction
import dev.leash.personal.core.SubagentLine
import dev.leash.personal.core.SummaryKind
import dev.leash.personal.core.durationParts
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.asked_prefix
import dev.leash.personal.ui.res.duration_day
import dev.leash.personal.ui.res.duration_hour
import dev.leash.personal.ui.res.duration_minute
import dev.leash.personal.ui.res.duration_second
import dev.leash.personal.ui.res.duration_separator
import dev.leash.personal.ui.res.live_browsing
import dev.leash.personal.ui.res.live_editing
import dev.leash.personal.ui.res.live_file
import dev.leash.personal.ui.res.live_reading
import dev.leash.personal.ui.res.live_running
import dev.leash.personal.ui.res.live_searching
import dev.leash.personal.ui.res.live_subagent
import dev.leash.personal.ui.res.live_thinking
import dev.leash.personal.ui.res.live_tool
import dev.leash.personal.ui.res.needs_approval
import dev.leash.personal.ui.res.steps_count
import dev.leash.personal.ui.res.stopped
import dev.leash.personal.ui.res.subagent_unnamed
import dev.leash.personal.ui.res.summary_agents
import dev.leash.personal.ui.res.summary_browsed
import dev.leash.personal.ui.res.summary_edited
import dev.leash.personal.ui.res.summary_explored
import dev.leash.personal.ui.res.summary_more
import dev.leash.personal.ui.res.summary_ran
import dev.leash.personal.ui.res.summary_separator
import dev.leash.personal.ui.res.summary_thought
import dev.leash.personal.ui.res.summary_tools
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

// The words for what the agent did and does (core's ActivitySummary, LiveAction, SubagentLine, durations), from the shared
// resources in the app's language, for the transcript rows both apps draw.

/** "1m 3s" in English, "1分钟3秒" in Chinese: the units and their order come from the resources. */
@Composable
fun durationText(parts: List<DurationPart>): String {
    val separator = stringResource(Res.string.duration_separator)
    return parts.map { p ->
        stringResource(
            when (p.unit) {
                DurationUnit.Day -> Res.string.duration_day
                DurationUnit.Hour -> Res.string.duration_hour
                DurationUnit.Minute -> Res.string.duration_minute
                DurationUnit.Second -> Res.string.duration_second
            },
            p.value,
        )
    }.joinToString(separator)
}

@Composable
fun durationText(seconds: Double, maxUnits: Int = 2): String = durationText(durationParts(seconds, maxUnits))

/** "Explored 12 files, ran 6 commands, edited 3 files +1 more"; empty for nothing yet. */
@Composable
fun summaryText(s: ActivitySummary): String {
    if (s.thoughtOnly) return stringResource(Res.string.summary_thought)
    if (s.isEmpty) return ""
    val separator = stringResource(Res.string.summary_separator)
    val clauses = s.clauses.map { c ->
        val id = when (c.kind) {
            SummaryKind.Agents -> Res.plurals.summary_agents
            SummaryKind.Explored -> Res.plurals.summary_explored
            SummaryKind.Ran -> Res.plurals.summary_ran
            SummaryKind.Edited -> Res.plurals.summary_edited
            SummaryKind.Browsed -> Res.plurals.summary_browsed
            SummaryKind.Tools -> Res.plurals.summary_tools
        }
        pluralStringResource(id, c.count, c.count)
    }
    val more = if (s.more > 0) stringResource(Res.string.summary_more, s.more) else ""
    return (clauses.joinToString(separator) + more).replaceFirstChar { it.titlecase() }
}

/** "Running npm test…", "Reading Parser.kt…", "Thinking…": what the agent is doing right now. */
@Composable
fun liveText(a: LiveAction): String = when (a) {
    is LiveAction.Running -> stringResource(Res.string.live_running, a.command)
    is LiveAction.Reading -> stringResource(Res.string.live_reading, a.file ?: stringResource(Res.string.live_file))
    LiveAction.Searching -> stringResource(Res.string.live_searching)
    is LiveAction.Editing -> stringResource(Res.string.live_editing, a.file ?: stringResource(Res.string.live_file))
    LiveAction.Browsing -> stringResource(Res.string.live_browsing)
    is LiveAction.Tool -> stringResource(Res.string.live_tool, toolTitle(a.title, a.asked))
    LiveAction.Thinking -> stringResource(Res.string.live_thinking)
    is LiveAction.Step -> a.title
    LiveAction.NeedsApproval -> stringResource(Res.string.needs_approval)
    is LiveAction.Subagent -> stringResource(Res.string.live_subagent, a.name ?: stringResource(Res.string.subagent_unnamed), liveText(a.action))
    is LiveAction.Summary -> summaryText(a.summary)
}

@Composable
fun toolTitle(title: String, asked: Boolean): String = if (asked) stringResource(Res.string.asked_prefix, title) else title

/** "Explore · Fable 5.2 · Running git status…" while a subagent runs, "Explore · 42 steps · 1m 3s" once done. */
@Composable
fun subagentLineText(l: SubagentLine): String {
    val parts = mutableListOf<String>()
    l.agentType?.let { parts += it }
    l.model?.let { parts += it }
    l.action?.let { parts += liveText(it) }
    l.steps?.let { parts += pluralStringResource(Res.plurals.steps_count, it, it) }
    l.durationSeconds?.let { parts += durationText(it) }
    if (l.stopped) parts += stringResource(Res.string.stopped)
    return parts.joinToString(" · ")
}
