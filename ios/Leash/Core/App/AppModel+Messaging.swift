import Foundation
import SwiftUI

extension AppModel {
    /// Mid-turn plain messages wait in the queue for the turn's end; `steer` injects the message (plus anything
    /// queued) right after the current step finishes without stopping running tools.
    /// `attachments`: resource_link blocks of files already stored on the agent's host (see `upload`).
    func send(_ s: ChatStore, text: String, images: [Data], attachments: [JSON] = [], steer: Bool = false, retried: Bool = false) {
        var blocks: [JSON] = []
        if !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
        for img in images { blocks.append(["type": "image", "mimeType": "image/jpeg", "data": .string(img.base64EncodedString())]) }
        blocks += attachments
        // what goes back into the composer if nothing was sent (attached files return as their links)
        let restore = ([text] + attachments.compactMap(AppModel.linkText)).filter { !$0.isEmpty }.joined(separator: "\n")
        guard !blocks.isEmpty else { return }
        let wasIdle = !s.running
        // drawn in the transcript right away; the bridge's echo of it takes its place (ChatStore.appendText)
        let echo: PendingEcho? = wasIdle ? PendingEcho(item: AppModel.echoItem(text: text, images: images, attachments: attachments)) : nil
        let echoID = echo?.id
        if let echo {
            s.pendingEcho = echo
            s.turnStartedAt = Date()
        }
        s.running = true
        running.insert(s.sessionId)
        syncKeepRunning(trigger: .userInitiated)
        if wasIdle { notifier.askPermission() }
        Task {
            do {
                let params = try JSON(encoding: PromptParams(sessionId: s.sessionId, steer: steer ? true : nil, agent: s.agent))
                let r = try await link.call("session/prompt", params.with("prompt", .array(blocks)), timeout: nil)
                // the bridge was mid-turn after all and queued it: the queue row shows it, not a bubble (a turn that ran
                // answers with the agent's own result instead, which has no outcome)
                if r["outcome"] != nil {
                    let handled = try r.decoded(as: PromptHandling.self, what: "session/prompt result")
                    if handled.outcome == .queued || handled.outcome == .queuedToSteer { withAnimation(Motion.layout) { dropEcho(s, echoID) } }
                }
            } catch let e as BridgeError where e.code == -1 {
                // connection dropped; the turn keeps running on the Mac and we resync on reconnect
                // (the pending echo stays until the resync's echo replaces it, or attach finds the session idle)
            } catch let e as BridgeError where e.code == BridgeError.lockedElsewhere {
                // opened on the computer meanwhile: nothing was sent; the bubble goes back toward the composer
                withAnimation(Motion.layout) { dropEcho(s, echoID) }
                s.running = false; running.remove(s.sessionId)
                syncKeepRunning()
                s.lockedBy = e.holder ?? "other"
                s.attached = false
                s.unsentDraft = restore
                if !images.isEmpty { s.unsentImages = images }
                Haptics.error()
            } catch let e as BridgeError where e.code == BridgeError.changedElsewhere && !retried {
                // the conversation moved on elsewhere since we loaded it: reload the transcript, then send on top of it
                withAnimation(Motion.layout) { dropEcho(s, echoID) }
                s.running = false; running.remove(s.sessionId)
                await attach(s)
                if s.attached && s.lockedBy == nil {
                    withAnimation(Motion.layout) { send(s, text: text, images: images, attachments: attachments, steer: steer, retried: true) }
                } else {
                    syncKeepRunning()
                    if s.lockedBy != nil {
                        s.unsentDraft = restore
                        if !images.isEmpty { s.unsentImages = images }
                    }
                }
            } catch {
                // still waiting on its echo (or sent mid-turn without an echo): the bridge refused it before
                // accepting it, so nothing was sent or queued (after an echo, the error is the turn failing,
                // which the bridge logs as a notice)
                let refused = echoID == nil || s.pendingEcho?.id == echoID
                if let echoID, s.pendingEcho?.id == echoID {
                    withAnimation(Motion.layout) { dropEcho(s, echoID) }
                    if wasIdle { s.running = false; running.remove(s.sessionId); syncKeepRunning() }
                }
                if refused {
                    if !restore.isEmpty { s.unsentDraft = restore }
                    if !images.isEmpty { s.unsentImages = images }
                    s.composerError = error.localizedDescription
                }
                Haptics.error()
            }
        }
    }

    /// What the bridge will echo for this prompt (text, then images, then files), drawn before it arrives.
    private static func echoItem(text: String, images: [Data], attachments: [JSON]) -> MessageItem {
        let item = MessageItem(role: .user, text: text, messageId: nil)
        item.synthetic = true
        item.images = images.map { .local($0) }
        item.files = attachments.compactMap { FileRef(block: $0) }
        return item
    }

    /// Removes the optimistic bubble `send` put up, unless the echo already replaced it.
    private func dropEcho(_ s: ChatStore, _ id: UUID?) {
        if let id, s.pendingEcho?.id == id { s.pendingEcho = nil }
    }

    /// "!" shell mode: run `command` in the conversation's folder on the agent's host. The bridge logs it in Claude
    /// Code's transcript format and hands it to the model with the next prompt.
    func runShell(_ s: ChatStore, command: String) {
        // the iOS keyboard's smart punctuation can't be turned off per field from SwiftUI: undo it for the shell
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2014}", with: "--")
        guard !cmd.isEmpty, !s.shellRunning else { return }
        s.shellRunning = true
        Task {
            do {
                let r = try await link.call("bridge/shell", ["sessionId": .string(s.sessionId), "command": .string(cmd), "agent": .string(s.agent)], timeout: 160)
                if let code = r["exitCode"]?.int, code != 0 { Haptics.warning() }
            } catch let e as BridgeError where e.code == -1 {
                // connection dropped; the command still finishes on the host and shows up after the resync
            } catch {
                s.composerError = error.localizedDescription
                Haptics.error()
            }
            s.shellRunning = false
        }
    }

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
                let r = try await link.call("bridge/btw", ["sessionId": .string(s.sessionId), "question": .string(q), "agent": .string(s.agent)], timeout: 190)
                let text = (r["text"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        s.running = true
        running.insert(s.sessionId)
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
        if wasIdle { s.turnStartedAt = Date() }
        s.running = true
        running.insert(s.sessionId)
        syncKeepRunning(trigger: .userInitiated)
        if wasIdle { notifier.askPermission() }
        Task {
            do {
                let params = try JSON(encoding: PromptParams(sessionId: s.sessionId, steer: true, agent: s.agent))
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
        Task {
            do {
                let blocks = try await unqueuePrompt(s, q)
                // attached files are already on the host: they come back as "[@name](file://…)" links (what Claude Code itself sends)
                let links = blocks.compactMap(AppModel.linkText)
                let text = (blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string } + links).joined(separator: "\n")
                let imgs = blocks.filter { $0["type"]?.string == "image" }.compactMap { $0["data"]?.string }.compactMap { Data(base64Encoded: $0) }
                if !text.isEmpty { s.unsentDraft = s.unsentDraft.map { $0.isEmpty ? text : $0 + "\n" + text } ?? text }
                if !imgs.isEmpty { s.unsentImages = (s.unsentImages ?? []) + imgs }
            } catch let e as BridgeError where e.code == BridgeError.alreadySent {
                // it went out with the turn that just ended
            } catch {
                s.composerError = error.localizedDescription
            }
        }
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
                // it had already gone out (or the removal failed): nothing to put back
                s.queued.removeAll { $0.id == q.id }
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
            }
        }
    }

    func cancel(_ s: ChatStore) {
        Task { _ = try? await link.call("session/cancel", JSON(encoding: CancelParams(sessionId: s.sessionId, agent: s.agent))) }
    }

    /// `bridge/unqueue`: the queued message's prompt blocks, loose ACP JSON beside the typed `UnqueueResult`.
    private func unqueuePrompt(_ s: ChatStore, _ q: QueuedMessage) async throws -> [JSON] {
        let r = try await link.call("bridge/unqueue", JSON(encoding: UnqueueParams(sessionId: s.sessionId, id: q.id, agent: s.agent)))
        _ = try r.without(["prompt"]).decoded(as: UnqueueResult.self, what: "bridge/unqueue result")
        return r["prompt"]?.array ?? []
    }

    func setConfig(_ s: ChatStore, option: ConfigOption, value: JSON) {
        s.setLocalConfigValue(option.id, value)
        Task {
            var params: [String: JSON] = ["sessionId": .string(s.sessionId), "configId": .string(option.id), "value": value, "agent": .string(s.agent)]
            if option.type == "boolean" { params["type"] = "boolean" }
            do {
                let r = try await link.call("session/set_config_option", .object(params))
                s.setConfigOptions(r["configOptions"])
            } catch { s.composerError = error.localizedDescription }
        }
    }

    /// Pick one of the agent's own modes, or (Antigravity only) "turbo": agy's auto mode plus bridge-side
    /// auto-approval of every permission prompt.
    func choose(mode: String, for s: ChatStore) {
        let turbo = mode == "turbo" && hasTurbo(s.agent)
        if turbo != s.autoApprove {
            s.autoApprove = turbo
            let p = AutoApproveParams(sessionId: s.sessionId, enabled: turbo, agent: s.agent)
            Task { _ = try? await link.call("bridge/setAutoApprove", JSON(encoding: p)) }
        }
        let target = turbo ? "auto" : mode
        if let opt = s.modeOption {
            if opt.current.string != target, opt.choices.contains(where: { $0.value == target }) { setConfig(s, option: opt, value: .string(target)) }
        } else if s.currentMode != target, s.modes.contains(where: { $0.id == target }) {
            setMode(s, mode: target)
        }
        if turbo || ModeNames.approvesAll(mode) { Haptics.impact(.heavy) } else { Haptics.selection() }
    }

    func setMode(_ s: ChatStore, mode: String) {
        Task {
            do { _ = try await link.call("session/set_mode", ["sessionId": .string(s.sessionId), "modeId": .string(mode), "agent": .string(s.agent)]); s.currentMode = mode }
            catch { s.composerError = error.localizedDescription }
        }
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
    func browse(_ path: String?, agent: String = "agy") async throws -> BrowseResult {
        var params: [String: JSON] = ["agent": .string(agent)]
        if let path { params["path"] = .string(path) }
        let r = try await link.call("bridge/browse", .object(params))
        return BrowseResult(path: r["path"]?.string ?? "", parent: r["parent"]?.string, isGit: r["isGit"]?.bool ?? false,
                            dirs: (r["dirs"]?.array ?? []).compactMap { $0.string }, files: (r["files"]?.array ?? []).compactMap { $0.string })
    }

    func readFile(_ path: String, agent: String = "agy") async throws -> (text: String?, truncated: Bool, binary: Bool) {
        let r = try await link.call("bridge/readFile", ["path": .string(path), "agent": .string(agent)], timeout: 60)
        return (r["text"]?.string, r["truncated"]?.bool ?? false, r["binary"]?.bool ?? false)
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
        for s in sessions where s.agent == agent && !s.cwd.isEmpty && !seen.contains(s.cwd) { seen.insert(s.cwd); out.append(s.cwd) }
        return Array(out.prefix(12))
    }

    func home(for agent: String) -> String? { self.agent(agent)?.home ?? bridgeHome }

    func shortPath(_ p: String, agent: String = "agy") -> String {
        if let h = home(for: agent), p.hasPrefix(h) { return "~" + p.dropFirst(h.count) }
        return p
    }
}
