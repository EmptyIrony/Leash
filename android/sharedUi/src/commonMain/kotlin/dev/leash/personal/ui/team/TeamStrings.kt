package dev.leash.personal.ui.team

import androidx.compose.runtime.Composable
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.core.team.formatShortTime
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.team_active_threads
import dev.leash.personal.ui.res.team_add
import dev.leash.personal.ui.res.team_add_action
import dev.leash.personal.ui.res.team_agent
import dev.leash.personal.ui.res.team_agent_offline
import dev.leash.personal.ui.res.team_allow
import dev.leash.personal.ui.res.team_approve
import dev.leash.personal.ui.res.team_ask_every_time
import dev.leash.personal.ui.res.team_assign
import dev.leash.personal.ui.res.team_assign_explain
import dev.leash.personal.ui.res.team_assign_thread
import dev.leash.personal.ui.res.team_assigned
import dev.leash.personal.ui.res.team_auto_hand_overs
import dev.leash.personal.ui.res.team_auto_relay
import dev.leash.personal.ui.res.team_awaits_approval
import dev.leash.personal.ui.res.team_back
import dev.leash.personal.ui.res.team_board
import dev.leash.personal.ui.res.team_browse
import dev.leash.personal.ui.res.team_cancel
import dev.leash.personal.ui.res.team_cancel_hand_over
import dev.leash.personal.ui.res.team_chats
import dev.leash.personal.ui.res.team_choose_files
import dev.leash.personal.ui.res.team_clear
import dev.leash.personal.ui.res.team_close_search
import dev.leash.personal.ui.res.team_connecting
import dev.leash.personal.ui.res.team_connecting_desc
import dev.leash.personal.ui.res.team_continue_action
import dev.leash.personal.ui.res.team_continue_in_new_conv
import dev.leash.personal.ui.res.team_conversation
import dev.leash.personal.ui.res.team_delete
import dev.leash.personal.ui.res.team_delete_confirm_msg
import dev.leash.personal.ui.res.team_delete_confirm_title
import dev.leash.personal.ui.res.team_delete_schedule
import dev.leash.personal.ui.res.team_delete_schedule_ellipsis
import dev.leash.personal.ui.res.team_deny
import dev.leash.personal.ui.res.team_dismiss
import dev.leash.personal.ui.res.team_done
import dev.leash.personal.ui.res.team_done_empty_desc
import dev.leash.personal.ui.res.team_done_today
import dev.leash.personal.ui.res.team_earlier_conv_item
import dev.leash.personal.ui.res.team_earlier_conversations
import dev.leash.personal.ui.res.team_edit
import dev.leash.personal.ui.res.team_edit_role
import dev.leash.personal.ui.res.team_edit_role_ellipsis
import dev.leash.personal.ui.res.team_edit_schedule
import dev.leash.personal.ui.res.team_enabled
import dev.leash.personal.ui.res.team_escalate_explain
import dev.leash.personal.ui.res.team_every_day
import dev.leash.personal.ui.res.team_finishes_when_turn_ends
import dev.leash.personal.ui.res.team_folder
import dev.leash.personal.ui.res.team_folder_on_computer
import dev.leash.personal.ui.res.team_fresh_context
import dev.leash.personal.ui.res.team_give_to
import dev.leash.personal.ui.res.team_give_to_header
import dev.leash.personal.ui.res.team_hand_back_to
import dev.leash.personal.ui.res.team_hand_over
import dev.leash.personal.ui.res.team_hand_over_ellipsis
import dev.leash.personal.ui.res.team_hand_over_explain
import dev.leash.personal.ui.res.team_hand_over_short_explain
import dev.leash.personal.ui.res.team_hand_over_to
import dev.leash.personal.ui.res.team_hand_over_to_team
import dev.leash.personal.ui.res.team_hand_title_over
import dev.leash.personal.ui.res.team_hand_to_header
import dev.leash.personal.ui.res.team_hand_to_instead
import dev.leash.personal.ui.res.team_handed_over
import dev.leash.personal.ui.res.team_handoff_note
import dev.leash.personal.ui.res.team_handoff_note_badge
import dev.leash.personal.ui.res.team_hands_when_turn_ends
import dev.leash.personal.ui.res.team_held
import dev.leash.personal.ui.res.team_held_by
import dev.leash.personal.ui.res.team_holds_no_open_thread
import dev.leash.personal.ui.res.team_idle
import dev.leash.personal.ui.res.team_image_count
import dev.leash.personal.ui.res.team_inspect
import dev.leash.personal.ui.res.team_instruction
import dev.leash.personal.ui.res.team_instruction_placeholder
import dev.leash.personal.ui.res.team_is_working
import dev.leash.personal.ui.res.team_keep
import dev.leash.personal.ui.res.team_keep_under_limit
import dev.leash.personal.ui.res.team_last
import dev.leash.personal.ui.res.team_last_run
import dev.leash.personal.ui.res.team_live
import dev.leash.personal.ui.res.team_looping
import dev.leash.personal.ui.res.team_mark_as_done
import dev.leash.personal.ui.res.team_mark_as_done_anyway
import dev.leash.personal.ui.res.team_marked_as_done
import dev.leash.personal.ui.res.team_marked_done_toast
import dev.leash.personal.ui.res.team_message
import dev.leash.personal.ui.res.team_message_placeholder
import dev.leash.personal.ui.res.team_more
import dev.leash.personal.ui.res.team_needs_you
import dev.leash.personal.ui.res.team_new_conversation
import dev.leash.personal.ui.res.team_new_schedule
import dev.leash.personal.ui.res.team_new_schedule_ellipsis
import dev.leash.personal.ui.res.team_new_schedule_for
import dev.leash.personal.ui.res.team_new_thread
import dev.leash.personal.ui.res.team_new_thread_with
import dev.leash.personal.ui.res.team_next
import dev.leash.personal.ui.res.team_next_run
import dev.leash.personal.ui.res.team_no_active_threads
import dev.leash.personal.ui.res.team_no_scheduled_runs
import dev.leash.personal.ui.res.team_no_schedules_desc
import dev.leash.personal.ui.res.team_no_schedules_yet
import dev.leash.personal.ui.res.team_no_search_results
import dev.leash.personal.ui.res.team_no_standalone_convs
import dev.leash.personal.ui.res.team_no_standalone_convs_desc
import dev.leash.personal.ui.res.team_nothing_done_yet
import dev.leash.personal.ui.res.team_nothing_here_desc
import dev.leash.personal.ui.res.team_nothing_here_yet
import dev.leash.personal.ui.res.team_offline
import dev.leash.personal.ui.res.team_open
import dev.leash.personal.ui.res.team_open_earlier_conv
import dev.leash.personal.ui.res.team_open_in_team
import dev.leash.personal.ui.res.team_open_last_thread
import dev.leash.personal.ui.res.team_open_live_chat
import dev.leash.personal.ui.res.team_open_standalone_chat
import dev.leash.personal.ui.res.team_open_thread
import dev.leash.personal.ui.res.team_optional
import dev.leash.personal.ui.res.team_pause
import dev.leash.personal.ui.res.team_paused
import dev.leash.personal.ui.res.team_photo_library
import dev.leash.personal.ui.res.team_reason_folder
import dev.leash.personal.ui.res.team_reason_limit
import dev.leash.personal.ui.res.team_reason_limit_zero
import dev.leash.personal.ui.res.team_reason_offline
import dev.leash.personal.ui.res.team_recent_folders
import dev.leash.personal.ui.res.team_remote_folder_hint
import dev.leash.personal.ui.res.team_reopen
import dev.leash.personal.ui.res.team_repeat
import dev.leash.personal.ui.res.team_replay_sample
import dev.leash.personal.ui.res.team_restart_explain
import dev.leash.personal.ui.res.team_resume
import dev.leash.personal.ui.res.team_return_to
import dev.leash.personal.ui.res.team_role_footer
import dev.leash.personal.ui.res.team_role_placeholder
import dev.leash.personal.ui.res.team_round_badge
import dev.leash.personal.ui.res.team_round_short
import dev.leash.personal.ui.res.team_run_now
import dev.leash.personal.ui.res.team_running_count
import dev.leash.personal.ui.res.team_sample
import dev.leash.personal.ui.res.team_sample_team_board
import dev.leash.personal.ui.res.team_save
import dev.leash.personal.ui.res.team_scheduled_count
import dev.leash.personal.ui.res.team_schedules
import dev.leash.personal.ui.res.team_search
import dev.leash.personal.ui.res.team_search_threads
import dev.leash.personal.ui.res.team_send
import dev.leash.personal.ui.res.team_show_active_thread_chats
import dev.leash.personal.ui.res.team_show_all
import dev.leash.personal.ui.res.team_stalled
import dev.leash.personal.ui.res.team_standing_footer
import dev.leash.personal.ui.res.team_standing_instructions
import dev.leash.personal.ui.res.team_standing_instructions_ellipsis
import dev.leash.personal.ui.res.team_standing_placeholder
import dev.leash.personal.ui.res.team_start
import dev.leash.personal.ui.res.team_start_from_existing
import dev.leash.personal.ui.res.team_start_from_new
import dev.leash.personal.ui.res.team_start_thread_hint
import dev.leash.personal.ui.res.team_still_working_message
import dev.leash.personal.ui.res.team_still_working_title
import dev.leash.personal.ui.res.team_stop
import dev.leash.personal.ui.res.team_stop_hand_over
import dev.leash.personal.ui.res.team_stopped_and_waits
import dev.leash.personal.ui.res.team_team
import dev.leash.personal.ui.res.team_team_settings_footer
import dev.leash.personal.ui.res.team_thread_not_found
import dev.leash.personal.ui.res.team_thread_not_found_desc
import dev.leash.personal.ui.res.team_threads_count
import dev.leash.personal.ui.res.team_threads_with
import dev.leash.personal.ui.res.team_time
import dev.leash.personal.ui.res.team_timeline
import dev.leash.personal.ui.res.team_title
import dev.leash.personal.ui.res.team_unassigned
import dev.leash.personal.ui.res.team_unassigned_suggested
import dev.leash.personal.ui.res.team_undo
import dev.leash.personal.ui.res.team_up_to_in_a_row
import dev.leash.personal.ui.res.team_use_this_folder
import dev.leash.personal.ui.res.team_usual
import dev.leash.personal.ui.res.team_view_live_here
import dev.leash.personal.ui.res.team_waiting
import dev.leash.personal.ui.res.team_waiting_for
import dev.leash.personal.ui.res.team_waiting_for_you
import dev.leash.personal.ui.res.team_weekdays
import dev.leash.personal.ui.res.team_weekends
import dev.leash.personal.ui.res.team_what_each_time
import dev.leash.personal.ui.res.team_what_should_it_work_on
import dev.leash.personal.ui.res.team_what_should_work_on
import dev.leash.personal.ui.res.team_working
import dev.leash.personal.ui.res.team_working_ellipsis
import dev.leash.personal.ui.res.team_writing_note_card
import dev.leash.personal.ui.res.team_writing_note_chip
import dev.leash.personal.ui.res.team_writing_note_line
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/** The Team feature's words, en + zh-CN from composeResources strings_team.xml; read in composition like stringResource. */
object TeamStrings {
    val chats: String @Composable get() = stringResource(Res.string.team_chats)
    val team: String @Composable get() = stringResource(Res.string.team_team)
    val board: String @Composable get() = stringResource(Res.string.team_board)
    val schedules: String @Composable get() = stringResource(Res.string.team_schedules)
    val done: String @Composable get() = stringResource(Res.string.team_done)
    val sample: String @Composable get() = stringResource(Res.string.team_sample)
    val more: String @Composable get() = stringResource(Res.string.team_more)
    val back: String @Composable get() = stringResource(Res.string.team_back)
    val cancel: String @Composable get() = stringResource(Res.string.team_cancel)
    val save: String @Composable get() = stringResource(Res.string.team_save)
    val clear: String @Composable get() = stringResource(Res.string.team_clear)
    val dismiss: String @Composable get() = stringResource(Res.string.team_dismiss)
    val searchThreads: String @Composable get() = stringResource(Res.string.team_search_threads)
    val search: String @Composable get() = stringResource(Res.string.team_search)
    val closeSearch: String @Composable get() = stringResource(Res.string.team_close_search)
    val showAll: String @Composable get() = stringResource(Res.string.team_show_all)
    val undo: String @Composable get() = stringResource(Res.string.team_undo)
    val optional: String @Composable get() = stringResource(Res.string.team_optional)
    val connecting: String @Composable get() = stringResource(Res.string.team_connecting)
    val connectingDesc: String @Composable get() = stringResource(Res.string.team_connecting_desc)
    val working: String @Composable get() = stringResource(Res.string.team_working)
    val idle: String @Composable get() = stringResource(Res.string.team_idle)
    val waiting: String @Composable get() = stringResource(Res.string.team_waiting)
    val offline: String @Composable get() = stringResource(Res.string.team_offline)
    val paused: String @Composable get() = stringResource(Res.string.team_paused)
    val autoHandOvers: String @Composable get() = stringResource(Res.string.team_auto_hand_overs)
    val askEveryTime: String @Composable get() = stringResource(Res.string.team_ask_every_time)
    val standingInstructions: String @Composable get() = stringResource(Res.string.team_standing_instructions)
    val standingInstructionsEllipsis: String @Composable get() = stringResource(Res.string.team_standing_instructions_ellipsis)
    val newSchedule: String @Composable get() = stringResource(Res.string.team_new_schedule)
    val newScheduleEllipsis: String @Composable get() = stringResource(Res.string.team_new_schedule_ellipsis)
    val newThread: String @Composable get() = stringResource(Res.string.team_new_thread)
    val replaySample: String @Composable get() = stringResource(Res.string.team_replay_sample)
    val editRoleEllipsis: String @Composable get() = stringResource(Res.string.team_edit_role_ellipsis)
    val editRole: String @Composable get() = stringResource(Res.string.team_edit_role)
    val needsYou: String @Composable get() = stringResource(Res.string.team_needs_you)
    val activeThreads: String @Composable get() = stringResource(Res.string.team_active_threads)
    val noActiveThreads: String @Composable get() = stringResource(Res.string.team_no_active_threads)
    val startThreadHint: String @Composable get() = stringResource(Res.string.team_start_thread_hint)
    val nothingDoneYet: String @Composable get() = stringResource(Res.string.team_nothing_done_yet)
    val doneEmptyDesc: String @Composable get() = stringResource(Res.string.team_done_empty_desc)
    val looping: String @Composable get() = stringResource(Res.string.team_looping)
    val stalled: String @Composable get() = stringResource(Res.string.team_stalled)
    val stop: String @Composable get() = stringResource(Res.string.team_stop)
    val handOver: String @Composable get() = stringResource(Res.string.team_hand_over)
    val handOverEllipsis: String @Composable get() = stringResource(Res.string.team_hand_over_ellipsis)
    val stopHandOver: String @Composable get() = stringResource(Res.string.team_stop_hand_over)
    val continueInNewConv: String @Composable get() = stringResource(Res.string.team_continue_in_new_conv)
    val openThread: String @Composable get() = stringResource(Res.string.team_open_thread)
    val openStandaloneChat: String @Composable get() = stringResource(Res.string.team_open_standalone_chat)
    val viewLiveHere: String @Composable get() = stringResource(Res.string.team_view_live_here)
    val earlierConversations: String @Composable get() = stringResource(Res.string.team_earlier_conversations)
    val markAsDone: String @Composable get() = stringResource(Res.string.team_mark_as_done)
    val markAsDoneAnyway: String @Composable get() = stringResource(Res.string.team_mark_as_done_anyway)
    val reopen: String @Composable get() = stringResource(Res.string.team_reopen)
    val stillWorkingMessage: String @Composable get() = stringResource(Res.string.team_still_working_message)
    val writingNoteChip: String @Composable get() = stringResource(Res.string.team_writing_note_chip)
    val finishesWhenTurnEnds: String @Composable get() = stringResource(Res.string.team_finishes_when_turn_ends)
    val waitingForYou: String @Composable get() = stringResource(Res.string.team_waiting_for_you)
    val workingEllipsis: String @Composable get() = stringResource(Res.string.team_working_ellipsis)
    val allow: String @Composable get() = stringResource(Res.string.team_allow)
    val deny: String @Composable get() = stringResource(Res.string.team_deny)
    val open: String @Composable get() = stringResource(Res.string.team_open)
    val keep: String @Composable get() = stringResource(Res.string.team_keep)
    val approve: String @Composable get() = stringResource(Res.string.team_approve)
    val inspect: String @Composable get() = stringResource(Res.string.team_inspect)
    val assign: String @Composable get() = stringResource(Res.string.team_assign)
    val handoffNote: String @Composable get() = stringResource(Res.string.team_handoff_note)
    val handoffNoteBadge: String @Composable get() = stringResource(Res.string.team_handoff_note_badge)
    val unassigned: String @Composable get() = stringResource(Res.string.team_unassigned)
    val openInTeam: String @Composable get() = stringResource(Res.string.team_open_in_team)
    val handOverToTeam: String @Composable get() = stringResource(Res.string.team_hand_over_to_team)
    val showActiveThreadChats: String @Composable get() = stringResource(Res.string.team_show_active_thread_chats)
    val sampleTeamBoard: String @Composable get() = stringResource(Res.string.team_sample_team_board)
    val teamSettingsFooter: String @Composable get() = stringResource(Res.string.team_team_settings_footer)
    val markedAsDone: String @Composable get() = stringResource(Res.string.team_marked_as_done)
    val live: String @Composable get() = stringResource(Res.string.team_live)
    val timeline: String @Composable get() = stringResource(Res.string.team_timeline)
    val threadNotFound: String @Composable get() = stringResource(Res.string.team_thread_not_found)
    val threadNotFoundDesc: String @Composable get() = stringResource(Res.string.team_thread_not_found_desc)
    val nothingHereYet: String @Composable get() = stringResource(Res.string.team_nothing_here_yet)
    val nothingHereDesc: String @Composable get() = stringResource(Res.string.team_nothing_here_desc)
    val assigned: String @Composable get() = stringResource(Res.string.team_assigned)
    val handedOver: String @Composable get() = stringResource(Res.string.team_handed_over)
    val freshContext: String @Composable get() = stringResource(Res.string.team_fresh_context)
    val autoRelay: String @Composable get() = stringResource(Res.string.team_auto_relay)
    val newConversation: String @Composable get() = stringResource(Res.string.team_new_conversation)
    val add: String @Composable get() = stringResource(Res.string.team_add)
    val photoLibrary: String @Composable get() = stringResource(Res.string.team_photo_library)
    val chooseFiles: String @Composable get() = stringResource(Res.string.team_choose_files)
    val handOverTo: String @Composable get() = stringResource(Res.string.team_hand_over_to)
    val cancelHandOver: String @Composable get() = stringResource(Res.string.team_cancel_hand_over)
    val browse: String @Composable get() = stringResource(Res.string.team_browse)
    val useThisFolder: String @Composable get() = stringResource(Res.string.team_use_this_folder)
    val recentFolders: String @Composable get() = stringResource(Res.string.team_recent_folders)
    val folder: String @Composable get() = stringResource(Res.string.team_folder)
    val usual: String @Composable get() = stringResource(Res.string.team_usual)
    val send: String @Composable get() = stringResource(Res.string.team_send)
    val startFromNew: String @Composable get() = stringResource(Res.string.team_start_from_new)
    val agent: String @Composable get() = stringResource(Res.string.team_agent)
    val message: String @Composable get() = stringResource(Res.string.team_message)
    val whatShouldItWorkOn: String @Composable get() = stringResource(Res.string.team_what_should_it_work_on)
    val conversation: String @Composable get() = stringResource(Res.string.team_conversation)
    val noStandaloneConvs: String @Composable get() = stringResource(Res.string.team_no_standalone_convs)
    val title: String @Composable get() = stringResource(Res.string.team_title)
    val start: String @Composable get() = stringResource(Res.string.team_start)
    val addAction: String @Composable get() = stringResource(Res.string.team_add_action)
    val continueAction: String @Composable get() = stringResource(Res.string.team_continue_action)
    val giveToHeader: String @Composable get() = stringResource(Res.string.team_give_to_header)
    val handToHeader: String @Composable get() = stringResource(Res.string.team_hand_to_header)
    val instruction: String @Composable get() = stringResource(Res.string.team_instruction)
    val assignThread: String @Composable get() = stringResource(Res.string.team_assign_thread)
    val standingPlaceholder: String @Composable get() = stringResource(Res.string.team_standing_placeholder)
    val standingFooter: String @Composable get() = stringResource(Res.string.team_standing_footer)
    val rolePlaceholder: String @Composable get() = stringResource(Res.string.team_role_placeholder)
    val roleFooter: String @Composable get() = stringResource(Res.string.team_role_footer)
    val noSchedulesYet: String @Composable get() = stringResource(Res.string.team_no_schedules_yet)
    val noSchedulesDesc: String @Composable get() = stringResource(Res.string.team_no_schedules_desc)
    val noScheduledRuns: String @Composable get() = stringResource(Res.string.team_no_scheduled_runs)
    val runNow: String @Composable get() = stringResource(Res.string.team_run_now)
    val openLastThread: String @Composable get() = stringResource(Res.string.team_open_last_thread)
    val pause: String @Composable get() = stringResource(Res.string.team_pause)
    val resume: String @Composable get() = stringResource(Res.string.team_resume)
    val edit: String @Composable get() = stringResource(Res.string.team_edit)
    val delete: String @Composable get() = stringResource(Res.string.team_delete)
    val deleteSchedule: String @Composable get() = stringResource(Res.string.team_delete_schedule)
    val deleteScheduleEllipsis: String @Composable get() = stringResource(Res.string.team_delete_schedule_ellipsis)
    val deleteConfirmMsg: String @Composable get() = stringResource(Res.string.team_delete_confirm_msg)
    val editSchedule: String @Composable get() = stringResource(Res.string.team_edit_schedule)
    val time: String @Composable get() = stringResource(Res.string.team_time)
    val repeat: String @Composable get() = stringResource(Res.string.team_repeat)
    val enabled: String @Composable get() = stringResource(Res.string.team_enabled)
    val whatEachTime: String @Composable get() = stringResource(Res.string.team_what_each_time)
    val nextRun: String @Composable get() = stringResource(Res.string.team_next_run)
    val lastRun: String @Composable get() = stringResource(Res.string.team_last_run)
    val everyDay: String @Composable get() = stringResource(Res.string.team_every_day)
    val weekdays: String @Composable get() = stringResource(Res.string.team_weekdays)
    val weekends: String @Composable get() = stringResource(Res.string.team_weekends)
    @Composable fun runningCount(n: Int): String = stringResource(Res.string.team_running_count, n)
    @Composable fun threadsCount(n: Int): String = stringResource(Res.string.team_threads_count, n)
    @Composable fun scheduledCount(n: Int): String = stringResource(Res.string.team_scheduled_count, n)
    @Composable fun doneToday(n: Int): String = stringResource(Res.string.team_done_today, n)
    @Composable fun upToInARow(n: Int): String = stringResource(Res.string.team_up_to_in_a_row, n)
    @Composable fun newThreadWith(name: String): String = stringResource(Res.string.team_new_thread_with, name)
    @Composable fun newScheduleFor(name: String): String = stringResource(Res.string.team_new_schedule_for, name)
    @Composable fun threadsWith(name: String): String = stringResource(Res.string.team_threads_with, name)
    @Composable fun holdsNoOpenThread(name: String): String = stringResource(Res.string.team_holds_no_open_thread, name)
    @Composable fun noSearchResults(q: String): String = stringResource(Res.string.team_no_search_results, q)
    @Composable fun handBackTo(name: String): String = stringResource(Res.string.team_hand_back_to, name)
    @Composable fun returnTo(name: String): String = stringResource(Res.string.team_return_to, name)
    @Composable fun openLiveChat(name: String): String = stringResource(Res.string.team_open_live_chat, name)
    @Composable fun earlierConvItem(name: String, num: Int): String = stringResource(Res.string.team_earlier_conv_item, name, num)
    @Composable fun openEarlierConv(num: Int): String = stringResource(Res.string.team_open_earlier_conv, num)
    @Composable fun stillWorkingTitle(name: String): String = stringResource(Res.string.team_still_working_title, name)
    @Composable fun markedDoneToast(title: String): String = stringResource(Res.string.team_marked_done_toast, title)
    @Composable fun writingNoteCard(name: String): String = stringResource(Res.string.team_writing_note_card, name)
    @Composable fun writingNoteLine(name: String): String = stringResource(Res.string.team_writing_note_line, name)
    @Composable fun awaitsApproval(name: String): String = stringResource(Res.string.team_awaits_approval, name)
    @Composable fun handsWhenTurnEnds(name: String): String = stringResource(Res.string.team_hands_when_turn_ends, name)
    @Composable fun held(text: String): String = stringResource(Res.string.team_held, text)
    @Composable fun waitingFor(text: String): String = stringResource(Res.string.team_waiting_for, text)
    @Composable fun giveTo(name: String): String = stringResource(Res.string.team_give_to, name)
    @Composable fun handToInstead(name: String): String = stringResource(Res.string.team_hand_to_instead, name)
    @Composable fun reasonOffline(name: String): String = stringResource(Res.string.team_reason_offline, name)
    @Composable fun reasonFolder(name: String): String = stringResource(Res.string.team_reason_folder, name)
    @Composable fun stoppedAndWaits(name: String): String = stringResource(Res.string.team_stopped_and_waits, name)
    @Composable fun unassignedSuggested(name: String): String = stringResource(Res.string.team_unassigned_suggested, name)
    @Composable fun isWorking(name: String): String = stringResource(Res.string.team_is_working, name)
    @Composable fun heldBy(name: String): String = stringResource(Res.string.team_held_by, name)
    @Composable fun roundBadge(n: Int): String = stringResource(Res.string.team_round_badge, n)
    @Composable fun messagePlaceholder(name: String): String = stringResource(Res.string.team_message_placeholder, name)
    @Composable fun instructionPlaceholder(name: String): String = stringResource(Res.string.team_instruction_placeholder, name)
    @Composable fun handOverExplain(holder: String, target: String): String = stringResource(Res.string.team_hand_over_explain, holder, target)
    @Composable fun assignExplain(target: String): String = stringResource(Res.string.team_assign_explain, target)
    @Composable fun folderOnComputer(name: String): String = stringResource(Res.string.team_folder_on_computer, name)
    @Composable fun remoteFolderHint(name: String): String = stringResource(Res.string.team_remote_folder_hint, name)
    @Composable fun startFromExisting(n: Int): String = stringResource(Res.string.team_start_from_existing, n)
    @Composable fun agentOffline(name: String): String = stringResource(Res.string.team_agent_offline, name)
    @Composable fun noStandaloneConvsDesc(name: String): String = stringResource(Res.string.team_no_standalone_convs_desc, name)
    @Composable fun whatShouldWorkOn(name: String): String = stringResource(Res.string.team_what_should_work_on, name)
    @Composable fun handTitleOver(title: String): String = stringResource(Res.string.team_hand_title_over, title)
    @Composable fun restartExplain(to: String): String = stringResource(Res.string.team_restart_explain, to)
    @Composable fun escalateExplain(from: String, to: String): String = stringResource(Res.string.team_escalate_explain, from, to)
    @Composable fun handOverShortExplain(from: String): String = stringResource(Res.string.team_hand_over_short_explain, from)
    @Composable fun keepUnderLimit(n: Int): String = stringResource(Res.string.team_keep_under_limit, n)
    @Composable fun deleteConfirmTitle(title: String): String = stringResource(Res.string.team_delete_confirm_title, title)

    @Composable fun reasonLimit(limit: Int): String =
        if (limit == 0) stringResource(Res.string.team_reason_limit_zero) else stringResource(Res.string.team_reason_limit, limit)

    /** "↻ R3" on a thread card. */
    @Composable fun roundShort(n: Int): String = stringResource(Res.string.team_round_short, n)

    @Composable fun imageCount(n: Int): String = pluralStringResource(Res.plurals.team_image_count, n, n)

    @Composable fun nextAt(atMs: Long): String = stringResource(Res.string.team_next, formatShortTime(atMs))

    /** "Next in 2 hours": [time] is the platform's relative wording of the run. */
    @Composable fun nextRelative(time: String): String = stringResource(Res.string.team_next, time)

    /** "Last 3 hours ago". */
    @Composable fun lastRelative(time: String): String = stringResource(Res.string.team_last, time)

    /** The word for an agent's presence, resolved now so it can be used outside composition (labels built in callbacks). */
    @Composable fun presenceWords(): (TeamPresence) -> String {
        val workingWord = working
        val idleWord = idle
        val waitingWord = waiting
        val offlineWord = offline
        return { p ->
            when (p) {
                TeamPresence.Working -> workingWord
                TeamPresence.Idle, is TeamPresence.NextRun -> idleWord
                TeamPresence.WaitingForYou -> waitingWord
                TeamPresence.Offline -> offlineWord
            }
        }
    }

    @Composable fun presenceWord(p: TeamPresence): String = presenceWords()(p)
}
