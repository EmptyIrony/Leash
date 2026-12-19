package dev.leash.personal.text

import android.content.res.Resources
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import dev.leash.personal.R
import dev.leash.personal.core.ActivitySummary
import dev.leash.personal.core.DurationPart
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.Issue
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.LiveAction
import dev.leash.personal.core.Problem
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.SubagentLine
import dev.leash.personal.core.SummaryKind
import dev.leash.personal.core.protocol.AgentFeature
import dev.leash.personal.core.protocol.AgentInstall
import dev.leash.personal.core.protocol.AgentProblem
import dev.leash.personal.core.protocol.AgentProblemKind
import dev.leash.personal.core.protocol.AgentUpdateFailure
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.LockHolder
import dev.leash.personal.core.protocol.MissingPiece
import dev.leash.personal.core.protocol.RewindRefusal
import dev.leash.personal.core.toProblem
import java.util.Locale

// The words for what core reports as data (see core/Issue.kt, ActivitySummary, LiveAction, durations): core has no resources, so
// it stays JVM-testable, and everything the user reads is worded here from res/values*/ in the device language (the bridge's own
// failures too, by their CallProblem kind). Text that came from an agent, the network stack or Tailscale is shown as it is.

/** The resources of the current configuration: a composable that reads them is redone when the language changes. */
@Composable
@ReadOnlyComposable
fun res(): Resources {
    LocalConfiguration.current
    return LocalContext.current.resources
}

/** The locale text is formatted in: the app's own language (per-app language on Android 13+), else the system's. */
val Resources.locale: Locale get() = configuration.locales[0]

// MARK: agents

/** Why an agent is down, in words, then its own text (stderr lines, the bridge's setup hint) as it is. */
fun Resources.agentProblemText(p: AgentProblem): String {
    val head = when (p.kind) {
        AgentProblemKind.NotInstalled -> getString(R.string.agent_problem_not_installed)
        AgentProblemKind.StartFailed -> getString(R.string.agent_problem_start_failed)
        AgentProblemKind.Exited -> when {
            p.signal != null -> getString(R.string.agent_problem_exited_signal, p.signal)
            p.code != null -> getString(R.string.agent_problem_exited_code, p.code)
            else -> getString(R.string.agent_problem_exited)
        }
    }
    val lines = listOf(head) + p.install.orEmpty().map { agentInstallText(it) } + listOfNotNull(p.detail?.takeIf { it.isNotEmpty() })
    return lines.joinToString("\n")
}

/** One way to get a missing agent going; `run` (a shell command) is shown as it is. */
fun Resources.agentInstallText(i: AgentInstall): String = when (i.missing) {
    MissingPiece.AgyCli -> getString(R.string.agent_install_agy_cli)
    MissingPiece.JsRuntime -> getString(R.string.agent_install_js_runtime)
    MissingPiece.ClaudeAdapter -> getString(R.string.agent_install_claude_adapter, i.run.orEmpty())
    MissingPiece.CodexAdapter -> getString(R.string.agent_install_codex_adapter, i.run.orEmpty())
    MissingPiece.Command -> getString(R.string.agent_install_command, i.command.orEmpty(), i.configPath.orEmpty())
}

/** Why a native update failed (its `detail`, the CLI's own words, goes under it). */
fun Resources.agentUpdateFailureText(f: AgentUpdateFailure?): String = getString(
    when (f) {
        AgentUpdateFailure.CliNotFound -> R.string.agent_update_failed_cli_not_found
        AgentUpdateFailure.TimedOut -> R.string.agent_update_failed_timed_out
        AgentUpdateFailure.RestartFailed -> R.string.agent_update_failed_restart
        AgentUpdateFailure.RestartTimedOut -> R.string.agent_update_failed_restart_timed_out
        AgentUpdateFailure.CommandFailed, AgentUpdateFailure.Error, null -> R.string.agent_update_failed
    },
)

// MARK: durations

private fun Resources.unit(u: DurationUnit, value: Long): String = getString(
    when (u) {
        DurationUnit.Day -> R.string.duration_day
        DurationUnit.Hour -> R.string.duration_hour
        DurationUnit.Minute -> R.string.duration_minute
        DurationUnit.Second -> R.string.duration_second
    }, value,
)

/** "1m 3s" in English, "1分钟3秒" in Chinese: the units and their order come from the resources. */
fun Resources.durationText(parts: List<DurationPart>): String =
    parts.joinToString(getString(R.string.duration_separator)) { unit(it.unit, it.value) }

fun Resources.durationText(seconds: Double, maxUnits: Int = 2): String = durationText(dev.leash.personal.core.durationParts(seconds, maxUnits))

fun Resources.agoText(ago: QuotaFormat.Ago): String = when (ago) {
    QuotaFormat.Ago.JustNow -> getString(R.string.ago_just_now)
    is QuotaFormat.Ago.Minutes -> getQuantityString(R.plurals.ago_minutes, ago.count, ago.count)
    is QuotaFormat.Ago.Hours -> getQuantityString(R.plurals.ago_hours, ago.count, ago.count)
    is QuotaFormat.Ago.Days -> getQuantityString(R.plurals.ago_days, ago.count, ago.count)
}

// MARK: quota windows

fun Resources.quotaWindowLabel(window: String): String = when (window) {
    "5h" -> getString(R.string.quota_window_5h)
    "weekly" -> getString(R.string.quota_window_weekly)
    "daily" -> getString(R.string.quota_window_daily)
    "monthly" -> getString(R.string.quota_window_monthly)
    else -> window.replaceFirstChar { it.uppercase() }
}

/** Compact window tag next to a percentage: "5h", "wk", "day". */
fun Resources.quotaShortLabel(window: String): String = when (window) {
    "5h" -> getString(R.string.quota_short_5h)
    "weekly" -> getString(R.string.quota_short_weekly)
    "daily" -> getString(R.string.quota_short_daily)
    else -> window
}

/** The label of a window on the chat's quota chip: "5h", "Week". */
fun Resources.quotaChipLabel(window: String): String = when (window) {
    "5h" -> getString(R.string.quota_short_5h)
    "weekly" -> getString(R.string.quota_chip_weekly)
    "daily" -> getString(R.string.quota_chip_daily)
    "monthly" -> getString(R.string.quota_chip_monthly)
    else -> window.replaceFirstChar { it.uppercase() }
}

// MARK: issues

/** Leash's own wording of an [Issue]; null for a kind without a text of its own (never the case for the ones core raises). */
private fun Resources.issue(issue: Issue, detail: String?): String = when (issue) {
    Issue.SetAddressAndToken -> getString(R.string.issue_set_address)
    Issue.InvalidAddress -> getString(R.string.issue_invalid_address)
    Issue.InvalidToken -> getString(R.string.issue_invalid_token)
    Issue.TokenRejected -> getString(R.string.issue_token_rejected)
    Issue.NoReply -> getString(R.string.issue_no_reply)
    Issue.Closed -> getString(R.string.issue_closed)
    Issue.ClosedByBridge -> if (detail == null) getString(R.string.issue_closed_by_bridge) else getString(R.string.issue_closed_by_bridge_detail, detail)
    Issue.NotConnected -> getString(R.string.issue_not_connected)
    Issue.TimedOut -> getString(R.string.issue_timed_out)
    Issue.EmptyResponse -> getString(R.string.issue_empty_response)
    Issue.UnsupportedImage -> getString(R.string.image_unsupported)
    Issue.ImageTooLarge -> getString(R.string.image_too_large)
    Issue.FileTooLarge -> getString(R.string.issue_file_too_large, detail ?: "", FileLimits.MAX_UPLOAD_TEXT)
    Issue.UploadFailed -> getString(R.string.issue_upload_failed)
    Issue.NoFileData -> getString(R.string.issue_no_file_data)
    Issue.NoSessionId -> getString(R.string.issue_no_session_id)
    Issue.NoAnswer -> getString(R.string.issue_no_answer)
    Issue.TailnetUnreadable -> getString(R.string.issue_tailnet_unreadable)
    Issue.TailnetUnexpected -> getString(R.string.issue_tailnet_unexpected)
    Issue.TailnetNoRoute -> getString(R.string.issue_tailnet_no_route)
    Issue.TailnetLogoutFailed -> getString(R.string.issue_tailnet_logout_failed)
    Issue.TailnetNotStarted -> getString(R.string.issue_tailnet_not_started)
    Issue.TailnetNotConnected -> getString(R.string.issue_tailnet_not_connected)
    Issue.TailnetStatusFailed -> getString(R.string.issue_tailnet_status_failed)
    Issue.TailnetNeedsKey -> getString(R.string.issue_tailnet_needs_key)
    Issue.TailnetStopped -> getString(R.string.issue_tailnet_stopped)
    Issue.ProtocolMismatch -> getString(R.string.issue_protocol_mismatch)
}

fun Resources.problemText(p: Problem): String = p.issue?.let { issue(it, p.detail) } ?: p.call?.let { callText(it, p.agentName) } ?: p.message

/** Who has a conversation open and busy (`lockedElsewhere`): the app by its entrypoint, an unknown one by its own name. */
private fun Resources.holderText(h: LockHolder?): String = when (val e = h?.entrypoint) {
    "cli" -> getString(R.string.call_holder_cli)
    "claude-desktop" -> getString(R.string.call_holder_desktop)
    null, "" -> getString(R.string.call_holder_other)
    else -> e
}

/** The bridge's failure of a call, worded from its kind; [agentName] is the app's name for its agent. */
fun Resources.callText(p: CallProblem, agentName: String?): String {
    val agent = agentName ?: p.agent ?: ""
    return when (p.kind) {
        CallFailure.UnknownSession -> getString(R.string.call_unknown_session)
        CallFailure.NotAttached -> getString(R.string.call_not_attached)
        CallFailure.MessageNotFound -> getString(R.string.call_message_not_found)
        CallFailure.ImageNotAvailable -> getString(R.string.call_image_not_available)
        CallFailure.LockedElsewhere -> getString(R.string.call_locked_elsewhere, holderText(p.holder))
        CallFailure.ChangedElsewhere -> getString(R.string.call_changed_elsewhere)
        CallFailure.AgentWorking -> if (p.agent != null) getString(R.string.call_agent_working_named, agent) else getString(R.string.call_agent_working)
        CallFailure.RequestsPending -> getString(R.string.call_requests_pending)
        CallFailure.ShellRunning -> getString(R.string.call_shell_running)
        CallFailure.AlreadySent -> getString(R.string.call_already_sent)
        CallFailure.Reattach -> getString(R.string.call_reattach)
        CallFailure.AlreadyResolved -> getString(R.string.call_already_resolved)
        CallFailure.AgentNotReady ->
            (listOf(getString(R.string.call_agent_not_ready, agent)) + listOfNotNull(p.agentProblem?.let { agentProblemText(it) })).joinToString("\n")
        CallFailure.AgentRestarted -> getString(R.string.call_agent_restarted)
        CallFailure.AgentExited -> getString(R.string.call_agent_exited)
        CallFailure.TimedOut -> getString(R.string.call_timed_out)
        CallFailure.BridgeStopping -> getString(R.string.call_bridge_stopping)
        CallFailure.Unsupported -> getString(
            when (p.feature) {
                AgentFeature.Steering -> R.string.call_unsupported_steering
                AgentFeature.UndoHere -> R.string.call_unsupported_undo_here
                AgentFeature.Fork -> R.string.call_unsupported_fork
                AgentFeature.ForkMidway -> R.string.call_unsupported_fork_midway
                AgentFeature.Turbo -> R.string.call_unsupported_turbo
                AgentFeature.Orchestrator -> R.string.call_unsupported_orchestrator
                AgentFeature.SideQuestions -> R.string.call_unsupported_side_questions
                AgentFeature.NativeUpdate -> R.string.call_unsupported_native_update
                AgentFeature.PhoneUse, null -> R.string.call_unsupported_phone_use
            },
            agent,
        )
        CallFailure.CannotResume -> getString(R.string.call_cannot_resume, agent)
        CallFailure.UnknownAgent -> getString(R.string.call_unknown_agent, agent)
        CallFailure.RewindRefused -> getString(
            when (p.rewind) {
                RewindRefusal.Busy -> R.string.call_rewind_busy
                RewindRefusal.BackgroundWork -> R.string.call_rewind_background
                RewindRefusal.ProviderRefused -> R.string.call_rewind_provider
                RewindRefusal.Refused, null -> R.string.call_rewind_refused
            },
        )
        CallFailure.NoCheckpoint -> getString(R.string.call_no_checkpoint)
        CallFailure.OutsideHome -> getString(R.string.call_outside_home)
        CallFailure.NotAFile -> getString(R.string.call_not_a_file)
        CallFailure.FileTooLarge -> getString(R.string.call_file_too_large, FileLimits.sizeText(p.size ?: 0), FileLimits.sizeText(p.limit ?: 0))
        CallFailure.FileNotFound -> getString(R.string.call_file_not_found, p.path.orEmpty())
        CallFailure.FileUnreadable -> getString(R.string.call_file_unreadable, p.path.orEmpty(), p.io.orEmpty())
        CallFailure.UploadFailed -> getString(R.string.call_upload_failed)
        CallFailure.NoThread -> getString(R.string.call_no_thread)
        CallFailure.AlreadyInThread -> getString(R.string.call_already_in_thread)
        CallFailure.NobodyHolds -> getString(R.string.call_nobody_holds)
        CallFailure.HandOverUnderway -> getString(R.string.call_hand_over_underway)
        CallFailure.ThreadDone -> getString(R.string.call_thread_done)
        CallFailure.AlreadyHolds -> getString(R.string.call_already_holds, agent)
        CallFailure.NeedsFolder -> getString(R.string.call_needs_folder, agent)
        CallFailure.NoConversationYet -> getString(R.string.call_no_conversation_yet, agent)
        CallFailure.NoSchedule -> getString(R.string.call_no_schedule)
        CallFailure.ScheduleStarting -> getString(R.string.call_schedule_starting)
        CallFailure.NothingToApprove -> getString(R.string.call_nothing_to_approve)
    }
}

fun Resources.errorText(e: Throwable): String = problemText(e.toProblem())

/** Why the link is down, in words; the system's own text when Leash did not find the problem itself. */
fun Resources.linkText(reason: String, issue: Issue?, detail: String?): String = issue?.let { issue(it, detail) } ?: reason

fun Resources.linkText(s: LinkState.Waiting): String = linkText(s.reason, s.issue, s.detail)

fun Resources.linkText(s: LinkState.Failed): String = linkText(s.reason, s.issue, s.detail)

// MARK: what the agent did and does

/** "Explored 12 files, ran 6 commands, edited 3 files +1 more"; empty for nothing yet. */
fun Resources.summaryText(s: ActivitySummary): String {
    if (s.thoughtOnly) return getString(R.string.summary_thought)
    if (s.isEmpty) return ""
    val shown = s.clauses.joinToString(getString(R.string.summary_separator)) { c ->
        val id = when (c.kind) {
            SummaryKind.Agents -> R.plurals.summary_agents
            SummaryKind.Explored -> R.plurals.summary_explored
            SummaryKind.Ran -> R.plurals.summary_ran
            SummaryKind.Edited -> R.plurals.summary_edited
            SummaryKind.Browsed -> R.plurals.summary_browsed
            SummaryKind.Tools -> R.plurals.summary_tools
        }
        getQuantityString(id, c.count, c.count)
    } + (if (s.more > 0) getString(R.string.summary_more, s.more) else "")
    return shown.replaceFirstChar { it.titlecase(locale) }
}

/** "Running npm test…", "Reading Parser.kt…", "Thinking…": what the agent is doing right now. */
fun Resources.liveText(a: LiveAction): String = when (a) {
    is LiveAction.Running -> getString(R.string.live_running, a.command)
    is LiveAction.Reading -> getString(R.string.live_reading, a.file ?: getString(R.string.live_file))
    LiveAction.Searching -> getString(R.string.live_searching)
    is LiveAction.Editing -> getString(R.string.live_editing, a.file ?: getString(R.string.live_file))
    LiveAction.Browsing -> getString(R.string.live_browsing)
    is LiveAction.Tool -> getString(R.string.live_tool, toolTitle(a.title, a.asked))
    LiveAction.Thinking -> getString(R.string.live_thinking)
    is LiveAction.Step -> a.title
    LiveAction.NeedsApproval -> getString(R.string.needs_approval)
    is LiveAction.Subagent -> getString(R.string.live_subagent, a.name ?: getString(R.string.subagent_unnamed), liveText(a.action))
    is LiveAction.Summary -> summaryText(a.summary)
}

fun Resources.toolTitle(title: String, asked: Boolean): String = if (asked) getString(R.string.asked_prefix, title) else title

/** "Explore · Fable 5.2 · Running git status…" while a subagent runs, "Explore · 42 steps · 1m 3s" once done. */
fun Resources.subagentLineText(l: SubagentLine): String {
    val parts = mutableListOf<String>()
    l.agentType?.let { parts += it }
    l.model?.let { parts += it }
    l.action?.let { parts += liveText(it) }
    l.steps?.let { parts += getQuantityString(R.plurals.steps_count, it, it) }
    l.durationSeconds?.let { parts += durationText(it) }
    if (l.stopped) parts += getString(R.string.stopped)
    return parts.joinToString(" · ")
}
