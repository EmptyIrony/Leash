package dev.leash.personal.core.team

import dev.leash.personal.core.AppState
import dev.leash.personal.core.Clock
import dev.leash.personal.core.FileRef
import dev.leash.personal.core.platform.platformLanguageCode
import dev.leash.personal.core.protocol.ApprovalReason
import dev.leash.personal.core.protocol.BoardEntry
import dev.leash.personal.core.protocol.BoardEntryKind
import dev.leash.personal.core.protocol.BoardEvent
import dev.leash.personal.core.protocol.BoardNextKind
import dev.leash.personal.core.protocol.BoardSchedule
import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.BoardThread

/**
 * The bridge's board ([BoardSnapshot], generated in core/protocol) as the views draw it ([TeamBoard]), with every prompt an
 * agent is stopped on joined in (those are the app's, not the board's). Mirrors `ios/Leash/Core/Team/TeamModel+Parsing.swift`.
 */
object TeamModelParsing {
    fun parseLiveBoard(
        snapshot: BoardSnapshot?,
        state: AppState,
        isZh: Boolean = platformLanguageCode() == "zh",
    ): TeamBoard {
        if (snapshot == null) return TeamBoard()
        val members = snapshot.members.map { m -> TeamMember(id = m.id, name = m.label, role = "", home = m.home, isRemote = m.remote) }
        val states = linkedMapOf<String, TeamPresence>()
        for (m in snapshot.members) {
            states[m.id] = when {
                !m.ready -> TeamPresence.Offline
                m.working -> TeamPresence.Working
                else -> TeamPresence.Idle
            }
        }
        val threads = snapshot.threads.map { thread(it, isZh) }
        val done = snapshot.done.map { thread(it, isZh).copy(merged = true) }

        fun threadOf(agent: String, sid: String?): String? {
            if (sid == null) return null
            return threads.firstOrNull { it.sessions[agent] == sid }?.id
        }

        val prompts = state.pending.values.sortedBy { it.key }.map { p ->
            TeamPrompt(
                id = p.key,
                agent = p.agentId,
                thread = threadOf(p.agentId, p.sessionId),
                text = p.toolTitle ?: if (isZh) "需要你的输入" else "Needs your input",
                sinceMs = p.createdAtMs ?: Clock.now(),
                sessionId = p.sessionId,
                conversation = state.sessions.firstOrNull { it.id == p.sessionId }?.displayTitle,
                isPermission = p.isPermission,
            )
        }

        return TeamBoard(
            members = members,
            states = states,
            threads = threads,
            prompts = prompts,
            doneToday = snapshot.doneToday.toInt(),
            done = done,
            schedules = snapshot.schedules.map(::schedule),
            autoLimit = snapshot.autoLimit.toInt(),
            standing = snapshot.standing,
            updatedAtMs = snapshot.updatedAt,
        )
    }

    private fun schedule(s: BoardSchedule): TeamSchedule {
        val hm = s.time.split(":").mapNotNull { it.toIntOrNull() }
        return TeamSchedule(
            id = s.id,
            agent = s.agent,
            title = s.title,
            text = s.text,
            folder = s.cwd,
            hour = hm.firstOrNull() ?: 0,
            minute = if (hm.size > 1) hm[1] else 0,
            days = s.days?.map { it.toInt() },
            enabled = s.enabled,
            nextMs = s.next,
            lastRunMs = s.lastRunAt,
            lastThread = s.lastThreadId,
            error = s.error?.text,
            starting = s.starting,
        )
    }

    private fun thread(t: BoardThread, isZh: Boolean): TeamThread {
        val approval = t.approval?.let { a ->
            TeamApproval(
                from = a.from,
                to = a.to,
                note = a.note,
                question = a.question,
                reason = when (a.reason) {
                    ApprovalReason.Limit -> TeamApproval.Reason.Limit
                    ApprovalReason.Offline -> TeamApproval.Reason.Offline
                    ApprovalReason.Folder -> TeamApproval.Reason.Folder
                },
            )
        }
        val next = t.next?.let { n ->
            when (n.kind) {
                BoardNextKind.Finish -> TeamNext.Finish
                BoardNextKind.HandOver -> n.to?.let { TeamNext.HandOver(it) }
            }
        }
        val earlier = linkedMapOf<String, MutableList<String>>()
        for (r in t.retired) earlier.getOrPut(r.agent) { mutableListOf() }.add(r.sessionId)
        return TeamThread(
            id = t.id,
            ref = null,
            title = t.title,
            holder = t.holder,
            usual = t.usual,
            step = t.step,
            from = t.from,
            heldSinceMs = t.heldSince,
            borrowedFrom = t.borrowedFrom,
            handoff = t.handoff?.let { TeamHandoff.Writing(from = it.from, question = it.question) },
            participants = t.participants,
            sessions = t.sessions,
            error = t.error?.text,
            running = t.running,
            stalls = false,
            scheduled = t.schedule != null,
            approval = approval,
            next = next,
            auto = t.auto.toInt(),
            waiting = t.waiting,
            earlier = earlier,
            entries = t.entries.mapNotNull { e -> entryKind(e, isZh)?.let { TeamEntry(id = e.id, atMs = e.at, kind = it) } },
        )
    }

    private fun entryKind(e: BoardEntry, isZh: Boolean): TeamEntry.Kind? = when (e.kind) {
        BoardEntryKind.You -> TeamEntry.Kind.You(
            text = e.text ?: "",
            files = e.files.orEmpty().mapNotNull { f -> FileRef.pathFromUri(f.uri)?.let { FileRef.create(f.name, it, f.size) } },
            imageCount = e.images?.toInt() ?: 0,
        )
        BoardEntryKind.Agent -> e.agent?.let { agent ->
            val work = e.work?.let { w ->
                val took = formatWorkDuration(w.ms, isZh)
                if (w.tools > 0) {
                    if (isZh) "工作了 $took · ${w.tools} 次工具调用" else "Worked $took · ${w.tools} tool calls"
                } else {
                    if (isZh) "工作了 $took" else "Worked $took"
                }
            }
            TeamEntry.Kind.Agent(agent = agent, text = e.text ?: "", work = work, note = e.note == true)
        }
        BoardEntryKind.Handoff -> e.to?.let { to ->
            val q = e.question ?: ""
            val from = e.from
            when {
                e.auto == true && from != null -> TeamEntry.Kind.Passed(from = from, to = to, question = q)
                e.fresh == true -> TeamEntry.Kind.Restart(agent = to, question = q)
                else -> TeamEntry.Kind.Handoff(from = from, to = to, question = q)
            }
        }
        BoardEntryKind.Event -> if (e.error == true) TeamEntry.Kind.Problem(e.text ?: "") else event(e, isZh)
    }

    private fun event(e: BoardEntry, isZh: Boolean): TeamEntry.Kind {
        val detail = e.detail ?: ""
        val text = when (e.event) {
            null -> e.text ?: ""
            BoardEvent.Done -> if (isZh) "已标记完成" else "Marked as done"
            BoardEvent.Reopened -> if (isZh) "已重新打开" else "Reopened"
            BoardEvent.Stopped -> if (isZh) "已停止" else "Stopped"
            BoardEvent.Approved -> if (isZh) "你批准了交接" else "You approved the hand-over"
            BoardEvent.Declined -> if (isZh) "你选择留在这里，未交给 $detail" else "You kept it here instead of handing it to $detail"
            BoardEvent.Finished -> if (detail.isEmpty()) {
                if (isZh) "已标记完成" else "Marked it as done"
            } else {
                if (isZh) "已标记完成：$detail" else "Marked it as done: $detail"
            }
        }
        val byYou = e.event == BoardEvent.Approved || e.event == BoardEvent.Declined
        return TeamEntry.Kind.Event(agent = if (byYou) null else e.agent, text = text)
    }

    private fun formatWorkDuration(ms: Long, isZh: Boolean): String {
        val secs = maxOf(1L, ms / 1000L)
        val h = secs / 3600L
        val m = secs / 60L
        return when {
            h >= 1L -> if (isZh) "${h}小时" else "${h}h"
            m >= 1L -> if (isZh) "${m}分钟" else "${m}m"
            else -> if (isZh) "${secs}秒" else "${secs}s"
        }
    }
}
