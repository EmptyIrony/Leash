package dev.leash.personal.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.Issue
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.Problem
import dev.leash.personal.core.protocol.AgentFeature
import dev.leash.personal.core.protocol.AgentInstall
import dev.leash.personal.core.protocol.AgentProblem
import dev.leash.personal.core.protocol.AgentProblemKind
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.LockHolder
import dev.leash.personal.core.protocol.MissingPiece
import dev.leash.personal.core.protocol.RewindRefusal
import dev.leash.personal.core.toProblem
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.agent_install_agy_cli
import dev.leash.personal.ui.res.agent_install_claude_adapter
import dev.leash.personal.ui.res.agent_install_codex_adapter
import dev.leash.personal.ui.res.agent_install_command
import dev.leash.personal.ui.res.agent_install_js_runtime
import dev.leash.personal.ui.res.agent_problem_exited
import dev.leash.personal.ui.res.agent_problem_exited_code
import dev.leash.personal.ui.res.agent_problem_exited_signal
import dev.leash.personal.ui.res.agent_problem_not_installed
import dev.leash.personal.ui.res.agent_problem_start_failed
import dev.leash.personal.ui.res.call_agent_exited
import dev.leash.personal.ui.res.call_agent_not_ready
import dev.leash.personal.ui.res.call_agent_restarted
import dev.leash.personal.ui.res.call_agent_working
import dev.leash.personal.ui.res.call_agent_working_named
import dev.leash.personal.ui.res.call_already_holds
import dev.leash.personal.ui.res.call_already_in_thread
import dev.leash.personal.ui.res.call_already_resolved
import dev.leash.personal.ui.res.call_already_sent
import dev.leash.personal.ui.res.call_bridge_stopping
import dev.leash.personal.ui.res.call_cannot_resume
import dev.leash.personal.ui.res.call_changed_elsewhere
import dev.leash.personal.ui.res.call_file_not_found
import dev.leash.personal.ui.res.call_file_too_large
import dev.leash.personal.ui.res.call_command_running
import dev.leash.personal.ui.res.call_file_unreadable
import dev.leash.personal.ui.res.call_hand_over_underway
import dev.leash.personal.ui.res.call_holder_cli
import dev.leash.personal.ui.res.call_holder_desktop
import dev.leash.personal.ui.res.call_holder_other
import dev.leash.personal.ui.res.call_image_not_available
import dev.leash.personal.ui.res.call_locked_elsewhere
import dev.leash.personal.ui.res.call_message_not_found
import dev.leash.personal.ui.res.call_needs_folder
import dev.leash.personal.ui.res.call_no_checkpoint
import dev.leash.personal.ui.res.call_no_conversation_yet
import dev.leash.personal.ui.res.call_no_schedule
import dev.leash.personal.ui.res.call_no_thread
import dev.leash.personal.ui.res.call_nobody_holds
import dev.leash.personal.ui.res.call_not_a_file
import dev.leash.personal.ui.res.call_not_attached
import dev.leash.personal.ui.res.call_nothing_to_approve
import dev.leash.personal.ui.res.call_no_project
import dev.leash.personal.ui.res.call_no_task
import dev.leash.personal.ui.res.call_no_report
import dev.leash.personal.ui.res.call_project_archived
import dev.leash.personal.ui.res.call_context_changed
import dev.leash.personal.ui.res.call_task_busy
import dev.leash.personal.ui.res.call_worktree_unmerged
import dev.leash.personal.ui.res.call_merge_conflict
import dev.leash.personal.ui.res.call_outside_home
import dev.leash.personal.ui.res.call_reattach
import dev.leash.personal.ui.res.call_requests_pending
import dev.leash.personal.ui.res.call_rewind_background
import dev.leash.personal.ui.res.call_rewind_busy
import dev.leash.personal.ui.res.call_rewind_provider
import dev.leash.personal.ui.res.call_rewind_refused
import dev.leash.personal.ui.res.call_schedule_starting
import dev.leash.personal.ui.res.call_shell_running
import dev.leash.personal.ui.res.call_thread_done
import dev.leash.personal.ui.res.call_timed_out
import dev.leash.personal.ui.res.call_unknown_agent
import dev.leash.personal.ui.res.call_unknown_session
import dev.leash.personal.ui.res.call_unsupported_fork
import dev.leash.personal.ui.res.call_unsupported_fork_midway
import dev.leash.personal.ui.res.call_unsupported_native_update
import dev.leash.personal.ui.res.call_unsupported_orchestrator
import dev.leash.personal.ui.res.call_unsupported_phone_use
import dev.leash.personal.ui.res.call_unsupported_workspace
import dev.leash.personal.ui.res.call_workspace_folder_not_allowed
import dev.leash.personal.ui.res.call_workspace_folder_not_allowed_path
import dev.leash.personal.ui.res.call_workspace_offline
import dev.leash.personal.ui.res.call_unsupported_side_questions
import dev.leash.personal.ui.res.call_unsupported_steering
import dev.leash.personal.ui.res.call_unsupported_turbo
import dev.leash.personal.ui.res.call_unsupported_undo_here
import dev.leash.personal.ui.res.call_upload_failed
import dev.leash.personal.ui.res.image_too_large
import dev.leash.personal.ui.res.image_unsupported
import dev.leash.personal.ui.res.issue_closed
import dev.leash.personal.ui.res.issue_closed_by_bridge
import dev.leash.personal.ui.res.issue_closed_by_bridge_detail
import dev.leash.personal.ui.res.issue_empty_response
import dev.leash.personal.ui.res.issue_file_too_large
import dev.leash.personal.ui.res.issue_invalid_address
import dev.leash.personal.ui.res.issue_invalid_token
import dev.leash.personal.ui.res.issue_no_answer
import dev.leash.personal.ui.res.issue_no_file_data
import dev.leash.personal.ui.res.issue_no_reply
import dev.leash.personal.ui.res.issue_no_session_id
import dev.leash.personal.ui.res.issue_not_connected
import dev.leash.personal.ui.res.issue_protocol_mismatch
import dev.leash.personal.ui.res.issue_set_address
import dev.leash.personal.ui.res.issue_tailnet_logout_failed
import dev.leash.personal.ui.res.issue_tailnet_needs_key
import dev.leash.personal.ui.res.issue_tailnet_no_route
import dev.leash.personal.ui.res.issue_tailnet_not_connected
import dev.leash.personal.ui.res.issue_tailnet_not_started
import dev.leash.personal.ui.res.issue_tailnet_status_failed
import dev.leash.personal.ui.res.issue_tailnet_stopped
import dev.leash.personal.ui.res.issue_tailnet_unexpected
import dev.leash.personal.ui.res.issue_tailnet_unreadable
import dev.leash.personal.ui.res.issue_timed_out
import dev.leash.personal.ui.res.issue_token_rejected
import dev.leash.personal.ui.res.issue_upload_failed
import dev.leash.personal.ui.res.issue_unanswered
import dev.leash.personal.ui.res.issue_unreadable
import dev.leash.personal.ui.res.issue_unreadable_photo
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource

// The words for what core reports as data (core/Issue.kt): Leash's own problems ([Issue]), the bridge's failures by their
// CallProblem kind, and why an agent is down. Text that came from an agent, the network stack or Tailscale is shown as it is.
// Both apps word errors from here (strings_errors.xml), in the app's language.

/**
 * Leash's error wording, usable outside composition (a coroutine's catch block keeps one): the templates of
 * strings_errors.xml read once in the current language, filled here as stringResource fills them (%N$s / %N$d).
 * Get it with [rememberErrorWords] or, below [ProvideErrorWords], from [LocalErrorWords].
 */
class ErrorWords internal constructor(private val templates: Map<StringResource, String>) {
    private fun s(res: StringResource, vararg args: Any): String {
        val t = templates[res] ?: error("${res.key} is not one of ErrorWords.keys")
        return if (args.isEmpty()) t else FORMAT.replace(t) { m -> args.getOrNull(m.groupValues[1].toInt() - 1)?.toString() ?: m.value }
    }

    /** Why an agent is down, in words, then its own text (stderr lines, the bridge's setup hint) as it is. */
    fun agentProblemText(p: AgentProblem): String {
        val head = when (p.kind) {
            AgentProblemKind.NotInstalled -> s(Res.string.agent_problem_not_installed)
            AgentProblemKind.StartFailed -> s(Res.string.agent_problem_start_failed)
            AgentProblemKind.Exited -> p.signal?.let { s(Res.string.agent_problem_exited_signal, it) }
                ?: p.code?.let { s(Res.string.agent_problem_exited_code, it) }
                ?: s(Res.string.agent_problem_exited)
        }
        val lines = listOf(head) + p.install.orEmpty().map { agentInstallText(it) } + listOfNotNull(p.detail?.takeIf { it.isNotEmpty() })
        return lines.joinToString("\n")
    }

    /** One way to get a missing agent going; `run` (a shell command) is shown as it is. */
    fun agentInstallText(i: AgentInstall): String = when (i.missing) {
        MissingPiece.AgyCli -> s(Res.string.agent_install_agy_cli)
        MissingPiece.JsRuntime -> s(Res.string.agent_install_js_runtime)
        MissingPiece.ClaudeAdapter -> s(Res.string.agent_install_claude_adapter, i.run.orEmpty())
        MissingPiece.CodexAdapter -> s(Res.string.agent_install_codex_adapter, i.run.orEmpty())
        MissingPiece.Command -> s(Res.string.agent_install_command, i.command.orEmpty(), i.configPath.orEmpty())
    }

    /** Leash's own wording of an [Issue]; null for a kind without a text of its own (never the case for the ones core raises). */
    private fun issue(issue: Issue, detail: String?): String = when (issue) {
        Issue.SetAddressAndToken -> s(Res.string.issue_set_address)
        Issue.InvalidAddress -> s(Res.string.issue_invalid_address)
        Issue.InvalidToken -> s(Res.string.issue_invalid_token)
        Issue.TokenRejected -> s(Res.string.issue_token_rejected)
        Issue.NoReply -> s(Res.string.issue_no_reply)
        Issue.Closed -> s(Res.string.issue_closed)
        Issue.ClosedByBridge -> if (detail == null) s(Res.string.issue_closed_by_bridge) else s(Res.string.issue_closed_by_bridge_detail, detail)
        Issue.NotConnected -> s(Res.string.issue_not_connected)
        Issue.TimedOut -> s(Res.string.issue_timed_out)
        Issue.EmptyResponse -> s(Res.string.issue_empty_response)
        Issue.UnsupportedImage -> s(Res.string.image_unsupported)
        Issue.ImageTooLarge -> s(Res.string.image_too_large)
        Issue.FileTooLarge -> s(Res.string.issue_file_too_large, detail ?: "", FileLimits.MAX_UPLOAD_TEXT)
        Issue.UploadFailed -> s(Res.string.issue_upload_failed)
        Issue.NoFileData -> s(Res.string.issue_no_file_data)
        Issue.Unreadable -> if (detail == null) s(Res.string.issue_unreadable_photo) else s(Res.string.issue_unreadable, detail)
        Issue.NoSessionId -> s(Res.string.issue_no_session_id)
        Issue.NoAnswer -> s(Res.string.issue_no_answer)
        Issue.Unanswered -> s(Res.string.issue_unanswered)
        Issue.TailnetUnreadable -> s(Res.string.issue_tailnet_unreadable)
        Issue.TailnetUnexpected -> s(Res.string.issue_tailnet_unexpected)
        Issue.TailnetNoRoute -> s(Res.string.issue_tailnet_no_route)
        Issue.TailnetLogoutFailed -> s(Res.string.issue_tailnet_logout_failed)
        Issue.TailnetNotStarted -> s(Res.string.issue_tailnet_not_started)
        Issue.TailnetNotConnected -> s(Res.string.issue_tailnet_not_connected)
        Issue.TailnetStatusFailed -> s(Res.string.issue_tailnet_status_failed)
        Issue.TailnetNeedsKey -> s(Res.string.issue_tailnet_needs_key)
        Issue.TailnetStopped -> s(Res.string.issue_tailnet_stopped)
        Issue.ProtocolMismatch -> s(Res.string.issue_protocol_mismatch)
    }

    fun problemText(p: Problem): String = p.issue?.let { issue(it, p.detail) } ?: p.call?.let { callText(it, p.agentName) } ?: p.message

    /** Who has a conversation open and busy (`lockedElsewhere`): the app by its entrypoint, an unknown one by its own name. */
    private fun holderText(h: LockHolder?): String = when (val e = h?.entrypoint) {
        "cli" -> s(Res.string.call_holder_cli)
        "claude-desktop" -> s(Res.string.call_holder_desktop)
        null, "" -> s(Res.string.call_holder_other)
        else -> e
    }

    /** The bridge's failure of a call, worded from its kind; [agentName] is the app's name for its agent. */
    fun callText(p: CallProblem, agentName: String?): String {
        val agent = agentName ?: p.agent ?: ""
        return when (p.kind) {
            CallFailure.UnknownSession -> s(Res.string.call_unknown_session)
            CallFailure.NotAttached -> s(Res.string.call_not_attached)
            CallFailure.MessageNotFound -> s(Res.string.call_message_not_found)
            CallFailure.ImageNotAvailable -> s(Res.string.call_image_not_available)
            CallFailure.LockedElsewhere -> s(Res.string.call_locked_elsewhere, holderText(p.holder))
            CallFailure.ChangedElsewhere -> s(Res.string.call_changed_elsewhere)
            CallFailure.AgentWorking -> if (p.agent != null) s(Res.string.call_agent_working_named, agent) else s(Res.string.call_agent_working)
            CallFailure.RequestsPending -> s(Res.string.call_requests_pending)
            CallFailure.ShellRunning -> s(Res.string.call_shell_running)
            CallFailure.AlreadySent -> s(Res.string.call_already_sent)
            CallFailure.Reattach -> s(Res.string.call_reattach)
            CallFailure.AlreadyResolved -> s(Res.string.call_already_resolved)
            CallFailure.AgentNotReady ->
                (listOf(s(Res.string.call_agent_not_ready, agent)) + listOfNotNull(p.agentProblem?.let { agentProblemText(it) })).joinToString("\n")
            CallFailure.AgentRestarted -> s(Res.string.call_agent_restarted)
            CallFailure.AgentExited -> s(Res.string.call_agent_exited)
            CallFailure.TimedOut -> s(Res.string.call_timed_out)
            CallFailure.BridgeStopping -> s(Res.string.call_bridge_stopping)
            CallFailure.Unsupported -> s(
                when (p.feature) {
                    AgentFeature.Steering -> Res.string.call_unsupported_steering
                    AgentFeature.UndoHere -> Res.string.call_unsupported_undo_here
                    AgentFeature.Fork -> Res.string.call_unsupported_fork
                    AgentFeature.ForkMidway -> Res.string.call_unsupported_fork_midway
                    AgentFeature.Turbo -> Res.string.call_unsupported_turbo
                    AgentFeature.Orchestrator -> Res.string.call_unsupported_orchestrator
                    AgentFeature.SideQuestions -> Res.string.call_unsupported_side_questions
                    AgentFeature.NativeUpdate -> Res.string.call_unsupported_native_update
                    AgentFeature.PhoneUse, null -> Res.string.call_unsupported_phone_use
                    AgentFeature.Workspace -> Res.string.call_unsupported_workspace
                },
                agent,
            )
            CallFailure.CannotResume -> s(Res.string.call_cannot_resume, agent)
            CallFailure.UnknownAgent -> s(Res.string.call_unknown_agent, agent)
            CallFailure.RewindRefused -> s(
                when (p.rewind) {
                    RewindRefusal.Busy -> Res.string.call_rewind_busy
                    RewindRefusal.BackgroundWork -> Res.string.call_rewind_background
                    RewindRefusal.ProviderRefused -> Res.string.call_rewind_provider
                    RewindRefusal.Refused, null -> Res.string.call_rewind_refused
                },
            )
            CallFailure.NoCheckpoint -> s(Res.string.call_no_checkpoint)
            CallFailure.OutsideHome -> s(Res.string.call_outside_home)
            CallFailure.NotAFile -> s(Res.string.call_not_a_file)
            CallFailure.FileTooLarge -> s(Res.string.call_file_too_large, FileLimits.sizeText(p.size ?: 0), FileLimits.sizeText(p.limit ?: 0))
            CallFailure.FileNotFound -> s(Res.string.call_file_not_found, p.path.orEmpty())
            CallFailure.FileUnreadable -> s(Res.string.call_file_unreadable, p.path.orEmpty(), p.io.orEmpty())
            CallFailure.UploadFailed -> s(Res.string.call_upload_failed)
            CallFailure.NoThread -> s(Res.string.call_no_thread)
            CallFailure.AlreadyInThread -> s(Res.string.call_already_in_thread)
            CallFailure.NobodyHolds -> s(Res.string.call_nobody_holds)
            CallFailure.HandOverUnderway -> s(Res.string.call_hand_over_underway)
            CallFailure.ThreadDone -> s(Res.string.call_thread_done)
            CallFailure.AlreadyHolds -> s(Res.string.call_already_holds, agent)
            CallFailure.NeedsFolder -> s(Res.string.call_needs_folder, agent)
            CallFailure.NoConversationYet -> s(Res.string.call_no_conversation_yet, agent)
            CallFailure.NoSchedule -> s(Res.string.call_no_schedule)
            CallFailure.ScheduleStarting -> s(Res.string.call_schedule_starting)
            CallFailure.NothingToApprove -> s(Res.string.call_nothing_to_approve)
            CallFailure.NoProject -> s(Res.string.call_no_project)
            CallFailure.NoTask -> s(Res.string.call_no_task)
            CallFailure.NoReport -> s(Res.string.call_no_report)
            CallFailure.ProjectArchived -> s(Res.string.call_project_archived)
            CallFailure.ContextChanged -> s(Res.string.call_context_changed)
            CallFailure.TaskBusy -> s(Res.string.call_task_busy)
            CallFailure.WorktreeUnmerged -> s(Res.string.call_worktree_unmerged)
            CallFailure.MergeConflict -> s(Res.string.call_merge_conflict)
            CallFailure.CommandRunning -> s(Res.string.call_command_running, p.command.orEmpty())
            CallFailure.WorkspaceOffline -> s(Res.string.call_workspace_offline)
            CallFailure.WorkspaceFolderNotAllowed -> p.path?.takeIf { it.isNotEmpty() }
                ?.let { s(Res.string.call_workspace_folder_not_allowed_path, it) }
                ?: s(Res.string.call_workspace_folder_not_allowed)
        }
    }

    fun errorText(e: Throwable): String = problemText(e.toProblem())

    /** Why the link is down, in words; the system's own text when Leash did not find the problem itself. */
    fun linkText(reason: String, issue: Issue?, detail: String?): String = issue?.let { issue(it, detail) } ?: reason

    fun linkText(state: LinkState.Waiting): String = linkText(state.reason, state.issue, state.detail)

    fun linkText(state: LinkState.Failed): String = linkText(state.reason, state.issue, state.detail)

    companion object {
        private val FORMAT = Regex("%(\\d+)\\$[ds]")

        /** Every string the wording reads: all of strings_errors.xml (a test holds the two together). */
        val keys: List<StringResource> = listOf(
            Res.string.agent_problem_not_installed,
            Res.string.agent_problem_start_failed,
            Res.string.agent_problem_exited,
            Res.string.agent_problem_exited_code,
            Res.string.agent_problem_exited_signal,
            Res.string.agent_install_agy_cli,
            Res.string.agent_install_js_runtime,
            Res.string.agent_install_claude_adapter,
            Res.string.agent_install_codex_adapter,
            Res.string.agent_install_command,
            Res.string.image_too_large,
            Res.string.image_unsupported,
            Res.string.issue_set_address,
            Res.string.issue_invalid_address,
            Res.string.issue_invalid_token,
            Res.string.issue_token_rejected,
            Res.string.issue_no_reply,
            Res.string.issue_closed,
            Res.string.issue_closed_by_bridge,
            Res.string.issue_closed_by_bridge_detail,
            Res.string.issue_not_connected,
            Res.string.issue_timed_out,
            Res.string.issue_empty_response,
            Res.string.issue_file_too_large,
            Res.string.issue_upload_failed,
            Res.string.issue_no_file_data,
            Res.string.issue_unreadable,
            Res.string.issue_unreadable_photo,
            Res.string.issue_no_session_id,
            Res.string.issue_no_answer,
            Res.string.issue_unanswered,
            Res.string.issue_tailnet_unreadable,
            Res.string.issue_tailnet_unexpected,
            Res.string.issue_tailnet_no_route,
            Res.string.issue_tailnet_logout_failed,
            Res.string.issue_tailnet_not_started,
            Res.string.issue_tailnet_not_connected,
            Res.string.issue_tailnet_status_failed,
            Res.string.issue_tailnet_needs_key,
            Res.string.issue_tailnet_stopped,
            Res.string.issue_protocol_mismatch,
            Res.string.call_unknown_session,
            Res.string.call_not_attached,
            Res.string.call_message_not_found,
            Res.string.call_image_not_available,
            Res.string.call_locked_elsewhere,
            Res.string.call_holder_cli,
            Res.string.call_holder_desktop,
            Res.string.call_holder_other,
            Res.string.call_changed_elsewhere,
            Res.string.call_agent_working,
            Res.string.call_agent_working_named,
            Res.string.call_requests_pending,
            Res.string.call_shell_running,
            Res.string.call_already_sent,
            Res.string.call_reattach,
            Res.string.call_already_resolved,
            Res.string.call_agent_not_ready,
            Res.string.call_agent_restarted,
            Res.string.call_agent_exited,
            Res.string.call_timed_out,
            Res.string.call_bridge_stopping,
            Res.string.call_cannot_resume,
            Res.string.call_unknown_agent,
            Res.string.call_unsupported_steering,
            Res.string.call_unsupported_undo_here,
            Res.string.call_unsupported_fork,
            Res.string.call_unsupported_fork_midway,
            Res.string.call_unsupported_turbo,
            Res.string.call_unsupported_orchestrator,
            Res.string.call_unsupported_side_questions,
            Res.string.call_unsupported_native_update,
            Res.string.call_unsupported_phone_use,
            Res.string.call_unsupported_workspace,
            Res.string.call_workspace_offline,
            Res.string.call_workspace_folder_not_allowed,
            Res.string.call_workspace_folder_not_allowed_path,
            Res.string.call_rewind_busy,
            Res.string.call_rewind_background,
            Res.string.call_rewind_provider,
            Res.string.call_rewind_refused,
            Res.string.call_no_checkpoint,
            Res.string.call_outside_home,
            Res.string.call_not_a_file,
            Res.string.call_file_too_large,
            Res.string.call_file_not_found,
            Res.string.call_file_unreadable,
            Res.string.call_upload_failed,
            Res.string.call_no_thread,
            Res.string.call_already_in_thread,
            Res.string.call_nobody_holds,
            Res.string.call_hand_over_underway,
            Res.string.call_thread_done,
            Res.string.call_already_holds,
            Res.string.call_needs_folder,
            Res.string.call_no_conversation_yet,
            Res.string.call_no_schedule,
            Res.string.call_schedule_starting,
            Res.string.call_nothing_to_approve,
            Res.string.call_no_project,
            Res.string.call_no_task,
            Res.string.call_no_report,
            Res.string.call_project_archived,
            Res.string.call_context_changed,
            Res.string.call_task_busy,
            Res.string.call_worktree_unmerged,
            Res.string.call_merge_conflict,
            Res.string.call_command_running,
        )
    }
}

/** The error wording in the current language; read again when the language changes. */
@Composable
fun rememberErrorWords(): ErrorWords {
    val texts = ErrorWords.keys.map { stringResource(it) }
    return remember(texts) { ErrorWords(ErrorWords.keys.zip(texts).toMap()) }
}

val LocalErrorWords = staticCompositionLocalOf<ErrorWords> { error("LocalErrorWords is not provided: the app root wraps its content in ProvideErrorWords") }

/** The current [ErrorWords] (the app root provides them with [ProvideErrorWords]). */
@Composable
fun errorWords(): ErrorWords = LocalErrorWords.current

/** Provides [LocalErrorWords] and, from the same words, [LocalErrorText] for the shared views below. */
@Composable
fun ProvideErrorWords(content: @Composable () -> Unit) {
    val words = rememberErrorWords()
    CompositionLocalProvider(LocalErrorWords provides words, LocalErrorText provides words::errorText, content = content)
}
