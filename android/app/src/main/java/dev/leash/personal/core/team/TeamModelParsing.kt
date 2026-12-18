package dev.leash.personal.core.team

import dev.leash.personal.core.AppState
import dev.leash.personal.core.Clock
import dev.leash.personal.core.FileRef
import dev.leash.personal.core.array
import dev.leash.personal.core.bool
import dev.leash.personal.core.double
import dev.leash.personal.core.get
import dev.leash.personal.core.int
import dev.leash.personal.core.obj
import dev.leash.personal.core.string
import java.util.Locale
import kotlinx.serialization.json.JsonElement

/**
 * Parses `AppState.teamBoard` (`JsonElement?`) from the bridge into a [TeamBoard].
 * Mirrors `ios/Leash/Core/Team/TeamModel+Parsing.swift`.
 */
object TeamModelParsing {
    fun parseLiveBoard(
        json: JsonElement?,
        state: AppState,
        isZh: Boolean = Locale.getDefault().language == "zh",
    ): TeamBoard {
        if (json == null) return TeamBoard()
        val members = mutableListOf<TeamMember>()
        val states = linkedMapOf<String, TeamPresence>()
        for (m in json["members"].array.orEmpty()) {
            val id = m["id"].string ?: continue
            val remote = m["machine"].string?.startsWith("remote:") == true
            members += TeamMember(
                id = id,
                name = m["label"].string ?: id,
                role = "",
                home = m["home"].string,
                isRemote = remote,
            )
            states[id] = when {
                m["state"].string != "ready" -> TeamPresence.Offline
                m["working"].bool == true -> TeamPresence.Working
                else -> TeamPresence.Idle
            }
        }
        val threads = json["threads"].array.orEmpty().mapNotNull { parseThread(it, isZh) }
        val done = json["done"].array.orEmpty().mapNotNull { parseThread(it, isZh)?.copy(merged = true) }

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
        val schedules = json["schedules"].array.orEmpty().mapNotNull(::parseSchedule)
        val standing = json["standing"].obj.orEmpty().mapNotNull { (k, v) -> v.string?.let { k to it } }.toMap()

        return TeamBoard(
            members = members,
            states = states,
            threads = threads,
            prompts = prompts,
            doneToday = json["doneToday"].int ?: 0,
            done = done,
            schedules = schedules,
            autoLimit = json["autoLimit"].int ?: 6,
            standing = standing,
            updatedAtMs = millis(json["updatedAt"]) ?: 0L,
        )
    }

    private fun parseSchedule(s: JsonElement): TeamSchedule? {
        val id = s["id"].string ?: return null
        val agent = s["agent"].string ?: return null
        val hm = (s["time"].string ?: "").split(":").mapNotNull { it.toIntOrNull() }
        return TeamSchedule(
            id = id,
            agent = agent,
            title = s["title"].string ?: "",
            text = s["text"].string ?: "",
            folder = s["cwd"].string ?: "",
            hour = hm.firstOrNull() ?: 0,
            minute = if (hm.size > 1) hm[1] else 0,
            days = s["days"].array?.mapNotNull { it.int },
            enabled = s["enabled"].bool != false,
            nextMs = millis(s["next"]),
            lastRunMs = millis(s["lastRunAt"]),
            lastThread = s["lastThreadId"].string,
            error = s["error"]["text"].string,
            starting = s["starting"].bool == true,
        )
    }

    private fun parseThread(t: JsonElement, isZh: Boolean): TeamThread? {
        val id = t["id"].string ?: return null
        val handoff = t["handoff"]?.let { h ->
            h["from"].string?.let { from -> TeamHandoff.Writing(from = from, question = h["question"].string ?: "") }
        }
        val approval = t["approval"]?.let { a ->
            val from = a["from"].string
            val to = a["to"].string
            if (from != null && to != null) {
                val reason = when (a["reason"].string) {
                    "offline" -> TeamApproval.Reason.Offline
                    "folder" -> TeamApproval.Reason.Folder
                    else -> TeamApproval.Reason.Limit
                }
                TeamApproval(
                    from = from,
                    to = to,
                    note = a["note"].string ?: "",
                    question = a["question"].string ?: "",
                    reason = reason,
                )
            } else null
        }
        val next = t["next"]?.takeIf { it.obj != null }?.let { n ->
            when {
                n["finish"].bool == true -> TeamNext.Finish
                n["to"].string != null -> TeamNext.HandOver(n["to"].string!!)
                else -> null
            }
        }
        val earlier = linkedMapOf<String, MutableList<String>>()
        for (r in t["retired"].array.orEmpty()) {
            val a = r["agent"].string
            val s = r["sessionId"].string
            if (a != null && s != null) earlier.getOrPut(a) { mutableListOf() }.add(s)
        }
        val entries = t["entries"].array.orEmpty().mapNotNull { e ->
            val eid = e["id"].string ?: return@mapNotNull null
            val kind = parseEntryKind(e, isZh) ?: return@mapNotNull null
            TeamEntry(id = eid, atMs = millis(e["at"]) ?: 0L, kind = kind)
        }
        return TeamThread(
            id = id,
            ref = null,
            title = t["title"].string ?: "",
            holder = t["holder"].string,
            usual = t["usual"].string,
            step = t["step"].string ?: "",
            from = t["from"].string,
            heldSinceMs = millis(t["heldSince"]) ?: 0L,
            borrowedFrom = t["borrowedFrom"].string,
            handoff = handoff,
            participants = t["participants"].array.orEmpty().mapNotNull { it.string },
            sessions = t["sessions"].obj.orEmpty().mapNotNull { (k, v) -> v.string?.let { k to it } }.toMap(),
            error = t["error"]["text"].string,
            running = t["running"].bool == true,
            stalls = false,
            scheduled = t["schedule"]["id"].string != null,
            approval = approval,
            next = next,
            auto = t["auto"].int ?: 0,
            waiting = t["waiting"].bool == true,
            earlier = earlier,
            entries = entries,
        )
    }

    private fun parseEntryKind(e: JsonElement, isZh: Boolean): TeamEntry.Kind? = when (e["kind"].string) {
        "you" -> {
            val files = e["files"].array.orEmpty().mapNotNull { FileRef.fromBlock(it) }
            TeamEntry.Kind.You(
                text = e["text"].string ?: "",
                files = files,
                imageCount = e["images"].int ?: 0,
            )
        }
        "agent" -> {
            val agent = e["agent"].string ?: return null
            val work = e["work"]?.let { w ->
                w["ms"].double?.let { ms ->
                    val took = formatWorkDuration(ms, isZh)
                    val tools = w["tools"].int ?: 0
                    if (tools > 0) {
                        if (isZh) "工作了 $took · $tools 次工具调用" else "Worked $took · $tools tool calls"
                    } else {
                        if (isZh) "工作了 $took" else "Worked $took"
                    }
                }
            }
            TeamEntry.Kind.Agent(
                agent = agent,
                text = e["text"].string ?: "",
                work = work,
                note = e["note"].bool == true,
            )
        }
        "handoff" -> {
            val to = e["to"].string ?: return null
            val q = e["question"].string ?: ""
            val from = e["from"].string
            when {
                e["auto"].bool == true && from != null -> TeamEntry.Kind.Passed(from = from, to = to, question = q)
                e["fresh"].bool == true -> TeamEntry.Kind.Restart(agent = to, question = q)
                else -> TeamEntry.Kind.Handoff(from = from, to = to, question = q)
            }
        }
        "event" -> {
            val text = e["text"].string ?: ""
            if (e["error"].bool == true) {
                TeamEntry.Kind.Problem(text)
            } else {
                val agent = e["agent"].string
                val detail = e["detail"].string ?: ""
                val resolved = when (text) {
                    "done" -> if (isZh) "已标记完成" else "Marked as done"
                    "reopened" -> if (isZh) "已重新打开" else "Reopened"
                    "stopped" -> if (isZh) "已停止" else "Stopped"
                    "approved" -> if (isZh) "你批准了交接" else "You approved the hand-over"
                    "declined" -> if (isZh) "你选择留在这里，未交给 $detail" else "You kept it here instead of handing it to $detail"
                    "finished" -> if (detail.isEmpty()) {
                        if (isZh) "已标记完成" else "Marked it as done"
                    } else {
                        if (isZh) "已标记完成：$detail" else "Marked it as done: $detail"
                    }
                    else -> text
                }
                TeamEntry.Kind.Event(agent = if (text == "approved" || text == "declined") null else agent, text = resolved)
            }
        }
        else -> null
    }

    private fun millis(v: JsonElement?): Long? = v?.double?.toLong()

    private fun formatWorkDuration(ms: Double, isZh: Boolean): String {
        val secs = maxOf(1L, (ms / 1000.0).toLong())
        val h = secs / 3600L
        val m = secs / 60L
        return when {
            h >= 1L -> if (isZh) "${h}小时" else "${h}h"
            m >= 1L -> if (isZh) "${m}分钟" else "${m}m"
            else -> if (isZh) "${secs}秒" else "${secs}s"
        }
    }
}
