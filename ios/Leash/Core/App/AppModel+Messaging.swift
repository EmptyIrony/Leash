import Foundation
import SwiftUI

extension AppModel {
    /// At most this many side questions are open at once; closing one makes room.
    static let maxSideQuestions = 3

    /// /btw: ask about the conversation without adding to it, also mid-turn. The bridge answers only this phone.
    func askSideQuestion(_ s: ChatStore, _ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, s.sideQuestions.count < Self.maxSideQuestions else { return }
        let item = SideQuestion(question: q)
        s.sideQuestions.append(item)
        Task {
            do {
                let r = try await link.call("bridge/btw", JSON(encoding: BtwParams(sessionId: s.sessionId, question: q, agent: s.agent)), timeout: 190)
                    .decoded(as: BtwAnswer.self, what: "bridge/btw result")
                let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                withAnimation(Motion.layout) {
                    s.resolveSideQuestion(item.id, answer: text.isEmpty ? nil : text, error: text.isEmpty ? String(localized: "No answer came back.") : nil)
                }
                if text.isEmpty { Haptics.error() } else { Haptics.success() }
            } catch {
                withAnimation(Motion.layout) { s.resolveSideQuestion(item.id, answer: nil, error: error.localizedDescription) }
                Haptics.error()
            }
        }
    }

    func closeSideQuestion(_ s: ChatStore, _ id: UUID) {
        s.sideQuestions.removeAll { $0.id == id }
    }

    /// Resume an interrupted turn (bridge/agent restart, max_tokens, …) without putting a user bubble on screen.
    func continueTurn(_ s: ChatStore, retried: Bool = false) {
        guard isReady(s.agent), s.attached, !s.running else { return }
        let prevStop = s.lastStopReason
        s.lastStopReason = nil
        s.turnStartedAt = Date()
        s.turnStamp = nil
        s.running = true
        running.insert(s.sessionId)
        userPromptedSessions.insert(s.sessionId)
        syncKeepRunning(trigger: .userInitiated)
        notifier.askPermission()
        Task {
            do {
                _ = try await link.call("bridge/continue", JSON(encoding: ContinueParams(sessionId: s.sessionId, agent: s.agent)), timeout: nil)
            } catch let e as BridgeError where e.code == -1 {
                // connection dropped; resync on reconnect
            } catch let e as BridgeError where e.code == BridgeError.lockedElsewhere {
                s.running = false; running.remove(s.sessionId)
                syncKeepRunning()
                s.lastStopReason = prevStop
                s.lockedBy = e.holder ?? "other"
                s.attached = false
                Haptics.error()
            } catch let e as BridgeError where e.code == BridgeError.changedElsewhere && !retried {
                s.running = false; running.remove(s.sessionId)
                await attach(s)
                if s.attached && s.lockedBy == nil && !s.running {
                    withAnimation(Motion.layout) { continueTurn(s, retried: true) }
                } else {
                    syncKeepRunning()
                }
            } catch {
                s.running = false; running.remove(s.sessionId)
                syncKeepRunning()
                s.lastStopReason = prevStop
                s.composerError = error.localizedDescription
                Haptics.error()
            }
        }
    }

    /// The queue's "Send Next" (mid-turn, after current step) / "Send Now" (when idle after Stop).
    func sendQueued(_ s: ChatStore) {
        guard !s.queued.isEmpty, isReady(s.agent), s.attached else { return }
        s.forgetRemovedQueued()   // what goes out now is the queue as it stands
        let wasIdle = !s.running
        if wasIdle { s.turnStartedAt = Date(); s.turnStamp = nil }
        s.running = true
        running.insert(s.sessionId)
        userPromptedSessions.insert(s.sessionId)
        syncKeepRunning(trigger: .userInitiated)
        if wasIdle { notifier.askPermission() }
        Task {
            do {
                let params = try JSON(encoding: PromptParams(sessionId: s.sessionId, id: UUID().uuidString, after: nil, steer: true, agent: s.agent))
                _ = try await link.call("session/prompt", params.with("prompt", .array([])), timeout: nil)
            } catch let e as BridgeError where e.code == -1 {
                // connection dropped; the bridge still sends it and we resync on reconnect
            } catch let e as BridgeError where e.code == BridgeError.lockedElsewhere {
                // opened on the computer meanwhile: nothing was sent, the queue stays on the bridge
                if wasIdle { s.running = false; running.remove(s.sessionId); syncKeepRunning() }
                s.lockedBy = e.holder ?? "other"
                s.attached = false
                Haptics.error()
            } catch {
                // refused before any turn started (changed elsewhere, agent down, …): no turn op will clear it
                if wasIdle { s.running = false; running.remove(s.sessionId); syncKeepRunning() }
                // still queued: nothing went out. Once the bridge has taken the queue, the error is the turn failing,
                // which it logs as a notice in the transcript
                if !s.queued.isEmpty { s.composerError = error.localizedDescription }
                Haptics.error()
            }
        }
    }

    /// Take a queued message back from the bridge into the composer, to edit it.
    func unqueue(_ s: ChatStore, _ q: QueuedMessage) {
        s.queued.removeAll { $0.id == q.id }
        // when the answer gets lost, the copy here comes back once the bridge says that it let go of the message
        if let id = q.promptId { outbox.wantBack(id) }
        Task {
            do {
                let blocks = try await unqueuePrompt(s, q)
                if let id = q.promptId { outbox.remove(id) }
                putBack(blocks, s)
            } catch let e as BridgeError where e.isConnectionLost || e.code == BridgeError.timeout.code {
                s.composerError = e.localizedDescription
            } catch {
                if let id = q.promptId { outbox.wantBack(id, false) }
                // otherwise it went out with the turn that just ended
                if (error as? BridgeError)?.code != BridgeError.alreadySent { s.composerError = error.localizedDescription }
            }
        }
    }

    /// The content of a message taken out of the bridge's queue is the user's again. Attached files are already on the
    /// host: they come back as "[@name](file://…)" links (what Claude Code itself sends).
    private func putBack(_ blocks: [JSON], _ s: ChatStore) {
        let links = blocks.compactMap(AppModel.linkText)
        let text = (blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string } + links).joined(separator: "\n")
        let images = blocks.filter { $0["type"]?.string == "image" }.compactMap { $0["data"]?.string }.compactMap { Data(base64Encoded: $0) }
        putBack(text, images: images, s)
    }

    /// How long a removed queued message can be put back. With VoiceOver or Switch Control on, reaching Undo takes
    /// more than a glance and a tap, so the window is longer.
    static var queueUndoWindow: Duration {
        Platform.assistiveNavigation ? .seconds(20) : .seconds(4)
    }

    /// Drop a queued message at once; until the undo window ends it can be put back where it was (`undoRemoveQueued`).
    func removeQueued(_ s: ChatStore, _ q: QueuedMessage) {
        let index = s.queued.firstIndex { $0.id == q.id } ?? s.queued.count
        s.queued.removeAll { $0.id == q.id }
        let removed = RemovedQueued(message: q, index: index)
        s.removedQueued = removed
        s.removedPrompt = Task<[JSON]?, Never> {
            do {
                return try await unqueuePrompt(s, q)
            } catch let e as BridgeError where e.code == BridgeError.alreadySent {
                // it went out with the turn that just ended: nothing to put back
            } catch {
                s.composerError = error.localizedDescription
            }
            if s.removedQueued == removed { s.forgetRemovedQueued() }
            return nil
        }
        Task {
            try? await Task.sleep(for: Self.queueUndoWindow)
            guard s.removedQueued == removed else { return }
            // for good now (one removed earlier is dropped by the bridge's answer at the next attach)
            if let id = q.promptId, let taken = s.removedPrompt, await taken.value != nil { outbox.remove(id) }
            if s.removedQueued == removed { s.forgetRemovedQueued() }
        }
    }

    /// Undo of `removeQueued`: the bridge puts the message back at its old place under its old id, so the row
    /// returns where it was. Undo can come before the removal's answer; it waits for the content.
    func undoRemoveQueued(_ s: ChatStore) {
        guard let removed = s.removedQueued, let taken = s.removedPrompt else { return }
        s.forgetRemovedQueued()
        let q = removed.message
        if !s.queued.contains(where: { $0.id == q.id }) { s.queued.insert(q, at: min(removed.index, s.queued.count)) }
        Task {
            guard let blocks = await taken.value, !blocks.isEmpty else {
                // it had already gone out, or the answer got lost: then the next attach says whether it is out
                s.queued.removeAll { $0.id == q.id }
                if let id = q.promptId { outbox.wantBack(id) }
                return
            }
            do {
                let params = try JSON(encoding: RequeueParams(sessionId: s.sessionId, id: q.id, index: removed.index, agent: s.agent))
                let r = try await link.call("bridge/requeue", params.with("prompt", .array(blocks)))
                _ = try r.decoded(as: RequeueResult.self, what: "bridge/requeue result")
            } catch {
                s.queued.removeAll { $0.id == q.id }
                s.composerError = error.localizedDescription
                Haptics.error()
                // the bridge does not have it any more, unless only its answer got lost
                let e = error as? BridgeError
                if e?.isConnectionLost == true || e?.code == BridgeError.timeout.code, let id = q.promptId, outbox.item(id) != nil {
                    outbox.wantBack(id)
                } else {
                    if let id = q.promptId { outbox.remove(id) }
                    putBack(blocks, s)
                }
            }
        }
    }

    /// `bridge/unqueue`: the queued message's prompt blocks, loose ACP JSON beside the typed `UnqueueResult`.
    private func unqueuePrompt(_ s: ChatStore, _ q: QueuedMessage) async throws -> [JSON] {
        let r = try await link.call("bridge/unqueue", JSON(encoding: UnqueueParams(sessionId: s.sessionId, id: q.id, agent: s.agent)))
        _ = try r.without(["prompt"]).decoded(as: UnqueueResult.self, what: "bridge/unqueue result")
        return r["prompt"]?.array ?? []
    }

    func setConfig(_ s: ChatStore, option: ConfigOption, value: JSON) {
        let prev = option.current
        s.setLocalConfigValue(option.id, value)
        Task { await finishSetConfig(s, option: option, value: value, prev: prev) }
    }

    /// Awaits applying a config option (model / effort / mode) so callers can wait for the agent's answer.
    func setConfigAsync(_ s: ChatStore, option: ConfigOption, value: JSON) async {
        let prev = option.current
        s.setLocalConfigValue(option.id, value)
        await finishSetConfig(s, option: option, value: value, prev: prev)
    }

    private func finishSetConfig(_ s: ChatStore, option: ConfigOption, value: JSON, prev: JSON) async {
        var params: [String: JSON] = ["sessionId": .string(s.sessionId), "configId": .string(option.id), "value": value, "agent": .string(s.agent)]
        if option.type == "boolean" { params["type"] = "boolean" }
        do {
            let r = try await link.call("session/set_config_option", .object(params))
            s.setConfigOptions(r["configOptions"])
        } catch {
            if s.configOptions.first(where: { $0.id == option.id })?.current == value {
                s.setLocalConfigValue(option.id, prev)
            }
            s.composerError = error.localizedDescription
        }
    }

    /// Pick one of the agent's own modes, or (Antigravity only) "turbo": agy's auto mode plus bridge-side
    /// auto-approval of every permission prompt.
    func choose(mode: String, for s: ChatStore) {
        let turbo = mode == "turbo" && hasTurbo(s.agent)
        let prevTurbo = s.autoApprove
        if turbo != prevTurbo { s.autoApprove = turbo }
        if turbo || ModeNames.approvesAll(mode) { Haptics.impact(.heavy) } else { Haptics.selection() }
        Task { await finishChooseMode(mode, for: s, turbo: turbo, prevTurbo: prevTurbo) }
    }

    /// Awaits applying a permission mode on a newly created session before sending the initial prompt.
    func chooseModeAsync(_ mode: String, for s: ChatStore) async {
        let turbo = mode == "turbo" && hasTurbo(s.agent)
        let prevTurbo = s.autoApprove
        if turbo != prevTurbo { s.autoApprove = turbo }
        await finishChooseMode(mode, for: s, turbo: turbo, prevTurbo: prevTurbo)
    }

    private func finishChooseMode(_ mode: String, for s: ChatStore, turbo: Bool, prevTurbo: Bool) async {
        if turbo != prevTurbo {
            let p = AutoApproveParams(sessionId: s.sessionId, enabled: turbo, agent: s.agent)
            do {
                let r = try await link.call("bridge/setAutoApprove", JSON(encoding: p))
                let actual = try r.decoded(as: AutoApproveResult.self, what: "bridge/setAutoApprove result").autoApprove
                s.autoApprove = actual
                if actual != turbo { return }
            } catch {
                if s.autoApprove == turbo { s.autoApprove = prevTurbo }
                s.composerError = error.localizedDescription
                return
            }
        }
        let target = turbo ? "auto" : mode
        if let opt = s.modeOption {
            if opt.current.string != target, opt.choices.contains(where: { $0.value == target }) {
                await setConfigAsync(s, option: opt, value: .string(target))
            }
        } else if s.currentMode != target, s.modes.contains(where: { $0.id == target }) {
            await setModeAsync(s, mode: target)
        }
    }

    func setMode(_ s: ChatStore, mode: String) {
        Task { await setModeAsync(s, mode: mode) }
    }

    private func setModeAsync(_ s: ChatStore, mode: String) async {
        do {
            _ = try await link.call("session/set_mode", ["sessionId": .string(s.sessionId), "modeId": .string(mode), "agent": .string(s.agent)])
            s.currentMode = mode
        } catch { s.composerError = error.localizedDescription }
    }

    func setOrchestrator(_ enabled: Bool, agent agentId: String = "agy") {
        let prev = agent(agentId)?.orchestrator
        if let i = agents.firstIndex(where: { $0.id == agentId }) { agents[i].orchestrator = enabled }
        Task {
            do {
                let r = try await link.call("bridge/setOrchestrator", JSON(encoding: OrchestratorParams(agent: agentId, enabled: enabled)))
                let actual = try r.decoded(as: OrchestratorResult.self, what: "bridge/setOrchestrator result").orchestrator
                if let i = agents.firstIndex(where: { $0.id == agentId }) { agents[i].orchestrator = actual }
            } catch {
                if let prev, let i = agents.firstIndex(where: { $0.id == agentId }) { agents[i].orchestrator = prev }
            }
        }
    }

    func answerPermission(_ p: PendingRequest, optionId: String?, kind: String = "") {
        let outcome: JSON
        if let optionId { outcome = ["outcome": "selected", "optionId": .string(optionId)] } else { outcome = ["outcome": "cancelled"] }
        do { try link.reply(key: p.key, result: ["outcome": outcome]); pending.removeValue(forKey: p.key); refreshPendingCounts() }
        catch { Haptics.error(); return }
        switch kind {
        case "allow_once": Haptics.impact(.medium)
        case "allow_always": Haptics.impact(.heavy)
        case "reject_once", "reject_always": Haptics.impact(.soft)
        default: Haptics.impact(.light)
        }
    }

    func answerElicitation(_ p: PendingRequest, action: String, content: [String: JSON]? = nil) {
        var r: [String: JSON] = ["action": .string(action)]
        if let content { r["content"] = .object(content) }
        do { try link.reply(key: p.key, result: .object(r)); pending.removeValue(forKey: p.key); refreshPendingCounts() }
        catch { Haptics.error(); return }
        Haptics.impact(action == "accept" ? .medium : .soft)
    }

    // MARK: files
    func browse(_ path: String?, agent: String = "agy", sessionId: String? = nil) async throws -> BrowseResult {
        try await link.call("bridge/browse", JSON(encoding: BrowseParams(path: path, sessionId: sessionId, agent: agent)))
            .decoded(as: BrowseResult.self, what: "bridge/browse result")
    }

    func sendWorkspaceAnnounce(_ frame: WorkspaceAnnounceFrame) {
        guard let encoded = try? JSON(encoding: frame) else { return }
        try? link.send(encoded.with("op", "workspace_announce"))
    }

    func sendWorkspaceResponse(_ frame: WorkspaceResponseFrame) {
        guard let encoded = try? JSON(encoding: frame) else { return }
        try? link.send(encoded.with("op", "workspace_response"))
    }

    func workspacePeer(_ peerId: String) -> WorkspacePeerSummary? {
        workspacePeers.first { $0.peerId == peerId }
    }

    /// `sessionId` only for a file in that conversation's own folder on a desktop (see `fileSession`).
    func readFile(_ path: String, agent: String = "agy", sessionId: String? = nil) async throws -> (text: String?, truncated: Bool, binary: Bool) {
        let params = ReadFileParams(path: path, sessionId: sessionId, maxBytes: nil, mode: nil, agent: agent)
        let r = try await link.call("bridge/readFile", JSON(encoding: params), timeout: 60).decoded(as: FileText.self, what: "bridge/readFile result")
        return (r.text, r.truncated, r.binary)
    }

    func restartAgent(_ id: String = "agy") {
        Task { _ = try? await link.call("bridge/restartAgent", JSON(encoding: AgentParams(agent: id))) }
    }

    func updateAgent(_ id: String = "agy") {
        guard let i = agents.firstIndex(where: { $0.id == id }), !agents[i].isUpdating else { return }
        let now = { Date().timeIntervalSince1970 * 1000 }
        agents[i].update = AgentUpdate(state: .updating, failure: nil, detail: nil, version: nil, previousVersion: nil, at: now())
        Task {
            do {
                let r = try await link.call("bridge/updateAgent", JSON(encoding: AgentParams(agent: id)))
                let u = try r.decoded(as: AgentUpdateResult.self, what: "bridge/updateAgent result").update
                if let idx = agents.firstIndex(where: { $0.id == id }) { agents[idx].update = u }
            } catch {
                if let idx = agents.firstIndex(where: { $0.id == id }) {
                    agents[idx].update = AgentUpdate(state: .failed, failure: .error, detail: error.localizedDescription,
                                                     version: nil, previousVersion: nil, at: now())
                }
            }
        }
    }

    func recentFolders(agent: String) -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for s in sessions where s.agent == agent && !s.isLocalWorkspace && !s.cwd.isEmpty && !s.isTaskWorktree && !seen.contains(s.cwd) {
            seen.insert(s.cwd); out.append(s.cwd)
            if out.count == 12 { break }
        }
        return out
    }

    func recentLocalFolders(peerId: String) -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for s in sessions where s.workspace?.peerId == peerId && !s.cwd.isEmpty && !s.isTaskWorktree && !seen.contains(s.cwd) {
            seen.insert(s.cwd); out.append(s.cwd)
            if out.count == 12 { break }
        }
        return out
    }

    func home(for agent: String) -> String? { self.agent(agent)?.home ?? bridgeHome }

    /// For a folder on the bridge's computer. A conversation's own folder can be on another one: see `folderShown`.
    func shortPath(_ p: String, agent: String = "agy") -> String { WorkspacePath.withTilde(p, home: home(for: agent)) }

    func shortLocalPath(_ p: String, home: String?) -> String { WorkspacePath.withTilde(p, home: home) }
}
