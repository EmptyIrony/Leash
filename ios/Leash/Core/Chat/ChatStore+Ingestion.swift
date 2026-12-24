import Foundation
import SwiftUI

extension ChatStore {
    func reset(events: [JSON]) {
        cancelThoughtIdleTranslation()
        entries = []
        toolIndex = [:]
        resetTurnPlans()
        subIndex = [:]
        promptSuggestions = []
        for e in events { apply(e["update"] ?? .null, seq: e["seq"]?.int) }
        if pendingEcho != nil { withoutAnimation { pendingEcho = nil } }
        adoptedEcho = nil; echoImagesToSkip = 0
        cachedDisplayItems = nil
        structureVersion += 1
        if running && isGemini, let cur = trailingThought, cur.hasVisibleContent {
            ThoughtTranslator.shared.translateCompletedParagraphsIfNeeded(cur)
            scheduleThoughtIdleTranslation(for: cur)
        }
    }

    /// `live`: just arrived over the socket (not a reattach catch-up), so a new user message animates in.
    func ingest(seq: Int, update: JSON, live: Bool = false) {
        guard seq > lastSeq else { return }
        lastSeq = seq
        let prevThought = live ? trailingThought : nil
        let prevLen = prevThought?.text.utf8.count ?? 0
        let beforeCount = entries.count
        let structural = apply(update, seq: seq, live: live)
        if structural || entries.count != beforeCount {
            structureVersion += 1
        }
        if live {
            updateLiveThoughtTranslation(prevThought: prevThought, prevTextLen: prevLen)
        }
    }

    /// Apply a coalesced burst of streaming text updates in a single pass.
    func ingestBatch(_ batch: [(seq: Int, update: JSON)], live: Bool) {
        var changedStructure = false
        let beforeCount = entries.count
        let batchPrevThought = live ? trailingThought : nil
        let batchPrevLen = batchPrevThought?.text.utf8.count ?? 0
        for item in batch {
            guard item.seq > lastSeq else { continue }
            lastSeq = item.seq
            let stepPrevThought = live ? trailingThought : nil
            if apply(item.update, seq: item.seq, live: live) { changedStructure = true }
            if live, let prev = stepPrevThought, prev !== trailingThought {
                finalizeCompletedThought(prev)
            }
        }
        if changedStructure || entries.count != beforeCount {
            structureVersion += 1
        }
        if live {
            updateLiveThoughtTranslation(prevThought: batchPrevThought, prevTextLen: batchPrevLen)
        }
    }

    // MARK: - Live thought translation triggers

    var trailingThought: MessageItem? {
        if case .message(let m)? = entries.last, m.role == .thought { return m }
        return nil
    }

    func cancelThoughtIdleTranslation() {
        thoughtIdleTask?.cancel()
        thoughtIdleTask = nil
        pendingIdleThought = nil
    }

    func finalizeTrailingThought() {
        cancelThoughtIdleTranslation()
        guard isGemini, let cur = trailingThought, cur.hasVisibleContent else { return }
        ThoughtTranslator.shared.translateIfNeeded(cur, live: false)
    }

    private func finalizeCompletedThought(_ item: MessageItem) {
        if pendingIdleThought === item {
            cancelThoughtIdleTranslation()
        }
        guard isGemini, item.hasVisibleContent else { return }
        ThoughtTranslator.shared.translateIfNeeded(item, live: false)
    }

    private func updateLiveThoughtTranslation(prevThought: MessageItem?, prevTextLen: Int) {
        let cur = trailingThought
        if let prev = prevThought, prev !== cur {
            finalizeCompletedThought(prev)
        }
        guard let cur, cur.hasVisibleContent else { return }
        guard cur !== prevThought || cur.text.utf8.count != prevTextLen else { return }
        guard isGemini else { return }
        ThoughtTranslator.shared.translateCompletedParagraphsIfNeeded(cur)
        if running {
            scheduleThoughtIdleTranslation(for: cur)
        } else {
            ThoughtTranslator.shared.translateIfNeeded(cur, live: false)
        }
    }

    func scheduleThoughtIdleTranslation(for item: MessageItem) {
        guard isGemini, running, item.hasVisibleContent else { return }
        thoughtIdleTask?.cancel()
        pendingIdleThought = item
        let delay = thoughtIdleDelay
        thoughtIdleTask = Task { [weak self, weak item] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let item else { return }
            guard self.pendingIdleThought === item else { return }
            self.pendingIdleThought = nil
            self.thoughtIdleTask = nil
            guard self.isGemini, item.hasVisibleContent else { return }
            ThoughtTranslator.shared.translateIfNeeded(item, live: false)
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    var modelOption: ConfigOption? { configOptions.first { $0.category == "model" || $0.id == "model" } }
    var effortOption: ConfigOption? { configOptions.first { $0.category == "thought_level" || $0.id == "thought_level" } }
    var modeOption: ConfigOption? { configOptions.first { $0.category == "mode" || $0.id == "mode" } }

    /// True when the active model on this conversation is Gemini (used to gate on-device thought translation).
    var isGemini: Bool {
        Self.isGeminiModel(agent: agent, modelValue: modelOption?.current.string, modelName: modelOption?.currentName)
    }

    /// True when a specific turn's model (falling back to the active model) is Gemini.
    func isGeminiTurn(_ group: ActivityGroup) -> Bool {
        if let m = group.stats?.model ?? group.turnModel, !m.isEmpty {
            return Self.isGeminiModel(agent: agent, modelValue: m, modelName: m)
        }
        return isGemini
    }

    static func isGeminiModel(agent: String, modelValue: String?, modelName: String?) -> Bool {
        let a = agent.lowercased()
        if a == "claude" || a == "codex" { return false }
        let combined = [modelValue, modelName].compactMap { $0?.lowercased() }.joined(separator: " ")
        if combined.contains("claude") || combined.contains("gpt") || combined.contains("codex")
            || combined.contains("oss") || combined.contains("opus") || combined.contains("sonnet")
            || combined.contains("haiku") || combined.contains("fable") {
            return false
        }
        if a == "agy" || a.contains("gemini") { return true }
        return combined.contains("gemini")
    }

    /// Optimistically reflect a choice before the agent confirms it.
    func setLocalConfigValue(_ id: String, _ value: JSON) {
        configOptions = configOptions.map { o in o.id == id ? o.with(current: value) : o }
    }

    func setConfigOptions(_ j: JSON?) {
        guard let arr = j?.array else { return }
        configOptions = arr.compactMap(ConfigOption.init)
        #if os(macOS)
        MacModelCatalog.shared.learn(from: self)
        #endif
    }

    /// available_commands_update's list (also in bridge/attach's result, which outlives the event log's trim).
    func setCommands(_ j: JSON?) {
        guard let arr = j?.array else { return }
        var seen = Set<String>()   // a name listed twice (project and user command) keeps its first
        commands = arr.compactMap { c in
            guard let raw = c["name"]?.string else { return nil }
            let n = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
            guard !n.isEmpty, seen.insert(n).inserted else { return nil }
            return AgentCommand(name: n, description: c["description"]?.string ?? "", hint: c["input"]?["hint"]?.string)
        }
    }

    func setModes(_ j: JSON?) {
        guard let j, !j.isNull else { return }
        modes = (j["availableModes"]?.array ?? []).compactMap { m in
            guard let id = m["id"]?.string else { return nil }
            return SessionMode(id: id, name: m["name"]?.string ?? id)
        }
        currentMode = j["currentModeId"]?.string
        #if os(macOS)
        MacModelCatalog.shared.learn(from: self)
        #endif
    }

    /// Adds one more block of the same message to `last`; false when the block starts a row of its own.
    nonisolated static func merge(_ block: JSON, type: String?, into last: MessageItem, synthetic: Bool) -> Bool {
        if type == "text", let t = block["text"]?.string {
            // Synthetic user blocks are separate prompt parts: join with a newline.
            if synthetic && last.role == .user && !last.text.isEmpty { last.text += "\n" + t } else { last.text += t }
            return true
        }
        if type == "image", let image = ImageSource(block: block) {
            last.images.append(image); return true
        }
        if type == "resource_link" || type == "resource", let f = FileRef(block: block) {
            if !last.files.contains(f) { last.files.append(f) }
            return true
        }
        return false
    }

    /// `echo`: a user message the bridge recorded (not a "!" shell entry) — it replaces `pendingEcho`;
    /// `live`: a new row created by it animates in (Motion.sent on the row).
    /// Returns true when the transcript's visible structure changed (a new row or a blank thought gaining content).
    @discardableResult
    private func appendText(role: MessageItem.Role, block: JSON, messageId: String?, seq: Int?, synthetic: Bool, echo: Bool = false, live: Bool = false) -> Bool {
        let type = block["type"]?.string
        // The echo's first block adopts the optimistic bubble (same MessageItem, so the same row identity: a rise
        // still in flight just finishes). The echo usually lands within that rise, since the bridge records it on receipt.
        if echo, let pending = pendingEcho {
            adopt(pending.item, block: block, type: type, messageId: messageId, seq: seq, synthetic: synthetic)
            return true
        }
        if case .message(let last)? = entries.last, last.role == role, last.messageId == messageId {
            // later image blocks of an adopted echo are already on screen
            if type == "image", last === adoptedEcho, echoImagesToSkip > 0 { echoImagesToSkip -= 1; return false }
            let tracksVisibility = role == .thought || role == .agent
            let wasVisible = tracksVisibility ? last.hasVisibleContent : true
            if Self.merge(block, type: type, into: last, synthetic: synthetic) {
                if last.firstSeq == nil, let seq { last.firstSeq = seq }
                return tracksVisibility && !wasVisible && last.hasVisibleContent
            }
        }
        guard let item = Self.newMessage(role: role, block: block, messageId: messageId) else { return false }
        item.firstSeq = seq
        item.synthetic = synthetic
        if echo && live {
            #if os(macOS)
            entries.append(.message(item))
            #else
            // a message nobody here was waiting for (sent at turn end from the queue, or from another device)
            withAnimation(Motion.layout) { entries.append(.message(item)) }
            #endif
        } else {
            entries.append(.message(item))
        }
        return true
    }

    /// A row for a block that starts a message; nil for a block type a message can't show.
    nonisolated static func newMessage(role: MessageItem.Role, block: JSON, messageId: String?) -> MessageItem? {
        let type = block["type"]?.string
        let item = MessageItem(role: role, text: "", messageId: messageId)
        if type == "text" { item.text = block["text"]?.string ?? "" }
        else if type == "image", let image = ImageSource(block: block) { item.images.append(image) }
        else if type == "resource_link" || type == "resource", let f = FileRef(block: block) { item.files.append(f) }
        else if type == "resource" { item.text = block["resource"]?["text"]?.string ?? "" }   // embedded text without a file uri
        else { return nil }
        return item
    }

    /// The optimistic bubble's item becomes the transcript row; the echo's text replaces its text (identical unless
    /// messages held on the bridge went out ahead of it), images it already shows are skipped (the bubble keeps its own
    /// bytes, so the echo's references to them are never fetched), files dedupe.
    private func adopt(_ item: MessageItem, block: JSON, type: String?, messageId: String?, seq: Int?, synthetic: Bool) {
        item.messageId = messageId
        item.firstSeq = seq
        item.synthetic = synthetic
        echoImagesToSkip = item.images.count
        if type == "text", let t = block["text"]?.string { item.text = t }
        else if type == "image", echoImagesToSkip > 0 { echoImagesToSkip -= 1 }
        else if type == "resource" && FileRef(block: block) == nil { item.text = block["resource"]?["text"]?.string ?? item.text }
        else { _ = Self.merge(block, type: type, into: item, synthetic: synthetic) }
        adoptedEcho = item
        #if os(macOS)
        // AppKit's MacTranscriptList glides smoothly to the new live row on display link; avoid a fighting SwiftUI spring.
        withoutAnimation {
            pendingEcho = nil
            entries.append(.message(item))
        }
        #else
        // the bubble itself doesn't change; only the turn's live row, now below it, fades in
        withAnimation(Motion.layout) {
            pendingEcho = nil
            entries.append(.message(item))
        }
        #endif
    }

    @discardableResult
    func apply(_ u: JSON, seq: Int? = nil, live: Bool = false) -> Bool {
        // the bridge's own part of the update, read once: a malformed one is not shown as something else (Android does the same)
        let leash: LeashMeta?
        do { leash = try LeashMeta.of(u) } catch { loadError = error.localizedDescription; return false }
        if let leash, let child = leash.subagent { applyChild(child, u, leash: leash, live: live); return true }
        let synthetic = leash?.synthetic == true
        switch u["sessionUpdate"]?.string {
        case "subagent_update":
            announce(u, in: nil, live: live)
            return true
        case "user_message_chunk":
            // The bridge records its own echo of every prompt as synthetic (hub.mjs #echo); only "!" shell entries
            // (synthetic + shell) are not the user's message.
            let shell = leash?.shell == true
            if !shell { resetTurnPlans() }
            appendText(role: .user, block: u["content"] ?? .null, messageId: u["messageId"]?.string, seq: seq, synthetic: synthetic, echo: !shell, live: live)
            if let note = leash?.project, case .message(let sent)? = entries.last, sent.role == .user { sent.project = note }
            return false
        case "agent_message_chunk":
            if live { recordLiveChunk(u["content"]) }
            return appendText(role: .agent, block: u["content"] ?? .null, messageId: u["messageId"]?.string, seq: seq, synthetic: false)
        case "agent_thought_chunk":
            if live { recordLiveChunk(u["content"]) }
            return appendText(role: .thought, block: u["content"] ?? .null, messageId: u["messageId"]?.string, seq: seq, synthetic: false)
        case "tool_call":
            guard let id = u["toolCallId"]?.string else { return false }
            if let existing = toolIndex[id] { existing.apply(u, leash: leash); return true }
            let t = ToolItem(toolCallId: id)
            t.apply(u, leash: leash)
            toolIndex[id] = t
            entries.append(.tool(t))
            return true
        case "tool_call_update":
            guard let id = u["toolCallId"]?.string else { return false }
            if let t = toolIndex[id] { t.apply(u, leash: leash) } else {
                let t = ToolItem(toolCallId: id); t.apply(u, leash: leash); toolIndex[id] = t; entries.append(.tool(t))
            }
            return true
        case "plan":
            return applyPlanEntries(u["entries"]?.array ?? [])
        case "plan_update":
            let plan = u["plan"]
            if plan?["type"]?.string == "markdown" {
                let p = markdownPlanItem ?? planItem ?? newPlan()
                markdownPlanItem = p
                p.markdown = plan?["content"]?.string; p.path = plan?["path"]?.string
                return true
            }
            return applyPlanEntries(plan?["entries"]?.array ?? [])
        case "plan_removed":
            if !turnPlanItems.isEmpty {
                let removed = turnPlanItems
                entries.removeAll { if case .plan(let x) = $0 { return removed.contains { $0 === x } }; return false }
                resetTurnPlans()
            }
            return true
        case "config_option_update":
            setConfigOptions(u["configOptions"])
            return false
        case "current_mode_update":
            currentMode = u["currentModeId"]?.string
            return false
        case "session_info_update":
            if let t = u["title"]?.string { title = t }
            return false
        case "available_commands_update":
            setCommands(u["availableCommands"])
            return false
        case "prompt_suggestions_update":
            setPromptSuggestions(u["suggestions"])
            return false
        case "usage_update":
            if let used = u["used"]?.int, let size = u["size"]?.int { usage = (used, size) }
            recordUsageUpdate(u)
            return false
        case "leash_turn_stats":
            resetTurnPlans()
            entries.append(.stats(TurnStats(u)))
            return true
        case "leash_auto_approved":
            if let id = u["toolCallId"]?.string, let t = toolIndex[id] { t.autoApproved = true }
            return true
        case "notice":
            appendNotice(u)
            return true
        default:
            return false
        }
    }

    /// subagent_update on the root (`parent` nil) or on a child: announces a subagent where it was launched, or updates it.
    private func announce(_ u: JSON, in parent: SubagentItem?, live: Bool) {
        guard let cid = u["sessionId"]?.string else { return }
        let s: SubagentItem
        if let known = subIndex[cid] { s = known } else {
            s = SubagentItem(sessionId: cid)
            subIndex[cid] = s
            if let parent { parent.entries.append(.subagent(s)) } else { entries.append(.subagent(s)) }
        }
        let wasRunning = s.isRunning
        s.applyAnnouncement(u, live: live)
        if live, wasRunning, !s.isRunning, isGeminiSubagent(s),
           case .message(let m)? = s.entries.last, m.role == .thought, m.hasVisibleContent {
            ThoughtTranslator.shared.translateIfNeeded(m, live: false)
        }
    }

    private func isGeminiSubagent(_ s: SubagentItem) -> Bool {
        if let m = s.model, !m.isEmpty {
            return Self.isGeminiModel(agent: agent, modelValue: m, modelName: m)
        }
        return isGemini
    }

    /// An update from a subagent's own session goes into its transcript, never the root's state.
    private func applyChild(_ cid: String, _ u: JSON, leash: LeashMeta, live: Bool) {
        let s: SubagentItem
        if let known = subIndex[cid] { s = known } else {
            // a trimmed log can start after the announcement: the first update places it here
            s = SubagentItem(sessionId: cid)
            subIndex[cid] = s
            entries.append(.subagent(s))
        }
        let prevThought: MessageItem? = {
            guard live, case .message(let m)? = s.entries.last, m.role == .thought else { return nil }
            return m
        }()
        let prevLen = prevThought?.text.utf8.count ?? 0
        defer {
            if live, isGeminiSubagent(s) {
                let curThought: MessageItem? = {
                    if case .message(let m)? = s.entries.last, m.role == .thought { return m }
                    return nil
                }()
                if let prev = prevThought, prev !== curThought, prev.hasVisibleContent {
                    ThoughtTranslator.shared.translateIfNeeded(prev, live: false)
                }
                if let cur = curThought, cur.hasVisibleContent,
                   cur !== prevThought || cur.text.utf8.count != prevLen {
                    ThoughtTranslator.shared.translateCompletedParagraphsIfNeeded(cur)
                }
            }
        }
        switch u["sessionUpdate"]?.string {
        case "agent_message_chunk": s.appendText(role: .agent, block: u["content"] ?? .null, messageId: u["messageId"]?.string)
        case "agent_thought_chunk": s.appendText(role: .thought, block: u["content"] ?? .null, messageId: u["messageId"]?.string)
        case "user_message_chunk":
            s.planItem = nil
            s.appendText(role: .user, block: u["content"] ?? .null, messageId: u["messageId"]?.string)
        case "session_message":
            s.planItem = nil
            s.applySessionMessage(u)
        case "session_message_chunk": s.applySessionMessageChunk(u)
        case "tool_call", "tool_call_update":
            guard let id = u["toolCallId"]?.string else { return }
            if let t = s.toolIndex[id] { t.apply(u, leash: leash); return }
            let t = ToolItem(toolCallId: id)
            t.apply(u, leash: leash)
            s.toolIndex[id] = t
            s.entries.append(.tool(t))
        case "leash_auto_approved":
            if let id = u["toolCallId"]?.string, let t = s.toolIndex[id] { t.autoApproved = true }
        case "subagent_update":
            announce(u, in: s, live: live)
        case "config_option_update":
            if let m = (u["configOptions"]?.array ?? []).compactMap(ConfigOption.init).first(where: { $0.category == "model" || $0.id == "model" }) { s.model = m.currentName }
        case "plan":
            let p = s.planItem ?? { let p = PlanItem(); s.planItem = p; s.entries.append(.plan(p)); return p }()
            p.entries = (u["entries"]?.array ?? []).map { PlanEntry(content: $0["content"]?.string ?? "", status: $0["status"]?.string ?? "pending", priority: $0["priority"]?.string ?? "medium") }
        case "notice":
            s.entries.append(.notice(NoticeItem(update: u)))
        default:
            break
        }
    }

    private func resetTurnPlans() {
        planItem = nil
        markdownPlanItem = nil
        turnPlanItems = []
    }

    private func applyPlanEntries(_ raw: [JSON]) -> Bool {
        let parsed = raw.map { PlanEntry(content: $0["content"]?.string ?? "", status: $0["status"]?.string ?? "pending", priority: $0["priority"]?.string ?? "medium") }
        guard !parsed.isEmpty else {
            guard !turnPlanItems.isEmpty else { return false }
            for p in turnPlanItems { p.entries = [] }
            return true
        }
        let nextSteps = parsed.enumerated().map { ChecklistStep(index: $0.offset, title: $0.element.content, status: ChecklistStep.normalize($0.element.status)) }
        if let cur = planItem {
            let curSteps = cur.entries.enumerated().map { ChecklistStep(index: $0.offset, title: $0.element.content, status: ChecklistStep.normalize($0.element.status)) }
            if curSteps == nextSteps { return false }
            if case .plan(let lastPlan)? = entries.last, lastPlan === cur { cur.entries = parsed; return true }
        }
        let fresh = newPlan()
        fresh.entries = parsed
        return true
    }

    private func newPlan() -> PlanItem {
        let p = PlanItem()
        planItem = p
        turnPlanItems.append(p)
        entries.append(.plan(p))
        return p
    }
}
