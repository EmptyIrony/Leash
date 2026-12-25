import Foundation
import SwiftUI

/// Sending what is in the outbox (Core/Chat/Outbox.swift has the rules and the storage). A message leaves the composer at
/// once and stays here until the bridge has it for good; when the connection goes in between, it is sent again under the
/// same id, which the bridge runs only once.
extension AppModel {
    /// The conversation can take a message now: a working link, and the transcript as the bridge has it.
    func canGoOut(_ s: ChatStore) -> Bool {
        isReady(s.agent) && s.attached && s.inSync && !s.attaching && s.lockedBy == nil
    }

    /// A message can be written and sent: also without a connection, it then goes out later.
    func canWrite(_ s: ChatStore) -> Bool {
        guard s.lockedBy == nil else { return false }
        return isConnected ? isReady(s.agent) && s.attached : isConfigured
    }

    /// The conversation as it is on screen, for a message that goes out later.
    private func basis(_ s: ChatStore) -> PromptBasis? {
        s.epoch.map { PromptBasis(epoch: $0, seq: s.lastSeq) }
    }

    // MARK: messages

    /// Mid-turn plain messages wait in the queue for the turn's end; `steer` injects the message (plus anything
    /// queued) right after the current step finishes without stopping running tools.
    func send(_ s: ChatStore, text: String, images: [Data], files: [PendingFile] = [], steer: Bool = false) {
        guard !text.isEmpty || !images.isEmpty || !files.isEmpty else { return }
        userPromptedSessions.insert(s.sessionId)
        let now = canGoOut(s)
        let item = outbox.write(text, images: images, files: files, steer: steer, in: s.sessionId, agent: s.agent, after: basis(s), sendingNow: now)
        if now, s.running {
            // the queue (or the transcript, for a steer) shows it in a moment; a bubble only when that takes long
            outbox.setQuiet(item.id, true)
            Task {
                try? await Task.sleep(for: .seconds(2))
                outbox.setQuiet(item.id, false)
                withAnimation(Motion.layout) { refreshOutgoing(s) }
            }
        }
        pump(s)
    }

    /// Brings the bubbles after the transcript in line with the outbox.
    func refreshOutgoing(_ s: ChatStore) {
        let up = canGoOut(s)
        let next = outbox.items(in: s.sessionId).compactMap { i -> OutgoingMessage? in
            let note: OutgoingMessage.Note
            switch i.state {
            case .handedOver, .discarding: return nil
            case .waiting:
                // a command is not shown while it runs, nor before the bridge was asked what became of it
                if i.kind == .shell || outbox.isQuiet(i.id) { return nil }
                note = up || outbox.isUnderWay(i.id) ? .sending : .waiting
            case .late, .movedOn, .failed: note = .notSent
            case .unsure: note = .unsure
            }
            return OutgoingMessage(id: i.id, item: outbox.bubble(i), writtenAt: i.writtenAt, note: note, opensTurn: openingTurns.contains(i.id))
        }
        if next != s.outgoing { s.outgoing = next }
    }

    /// Sends the next waiting message of a conversation, if there is one and it can go.
    func pump(_ s: ChatStore) {
        defer { refreshOutgoing(s); watchDeadline(); giveUpLink(s) }
        guard canGoOut(s) else { outbox.expire(); return }
        for i in outbox.items(in: s.sessionId) where i.state == .discarding && !outbox.isUnderWay(i.id) { unsend(i, s) }
        guard let item = outbox.next(in: s.sessionId) else { return }
        let run = outbox.begin(item.id)
        // without files it goes in this very step, so the bubble and the running turn appear together
        if item.files.allSatisfy({ $0.link != nil }) { startTurn(item, s) }
        Task { await deliver(item.id, run: run, to: s) }
    }

    /// Shows the turn the message starts right away.
    private func startTurn(_ item: OutboxItem, _ s: ChatStore) {
        guard !s.running else { return }
        openingTurns.insert(item.id)
        s.turnStartedAt = Date()
        s.turnStamp = nil
        s.running = true
        running.insert(s.sessionId)
        if outbox.isByUser(item.id) { notifier.askPermission() }
    }

    /// The message did not start a turn after all.
    private func takeBackTurn(_ id: String, _ s: ChatStore) {
        guard openingTurns.remove(id) != nil else { return }
        s.running = false
        running.remove(s.sessionId)
        syncKeepRunning()
    }

    private func deliver(_ id: String, run: Int, to s: ChatStore) async {
        defer { withAnimation(Motion.layout) { pump(s) } }
        do {
            for (i, f) in (outbox.item(id)?.files ?? []).enumerated() where f.link == nil {
                guard let picked = outbox.pendingFile(f) else { throw BridgeError(code: -3, message: String(localized: "Couldn't read: \(f.name)")) }
                let link = try await upload(picked, to: s)
                outbox.uploaded(id, file: i, as: link)
                guard outbox.isCurrent(id, run: run) else { return }
            }
            guard let item = outbox.item(id), item.state == .waiting else { outbox.release(id); return }
            guard canGoOut(s) else { outbox.release(id); return }
            startTurn(item, s)
            refreshOutgoing(s)
            syncKeepRunning(trigger: outbox.isByUser(id) ? .userInitiated : .stateUpdate)
            outbox.attempt(id)
            let byUser = outbox.isByUser(id)
            let params = try JSON(encoding: PromptParams(sessionId: s.sessionId, id: id, after: byUser ? nil : item.after, steer: item.steer ? true : nil, agent: s.agent))
            let r = try await link.call("session/prompt", params.with("prompt", .array(promptBlocks(item))), timeout: nil)
            // a turn that ran answers with the agent's own result, which has no outcome
            guard r["outcome"] != nil else { openingTurns.remove(id); outbox.remove(id); return }
            let handled = try r.decoded(as: PromptHandling.self, what: "session/prompt result")
            settle(id, handled, s)
            // the bridge is still looking at the first one: ask again shortly
            if handled.outcome == .alreadySent, handled.state == .accepted { try? await Task.sleep(for: .seconds(2)) }
        } catch {
            guard outbox.item(id) != nil else {
                // its echo has come: what went wrong is the turn, which the bridge logs as a notice
                if !((error as? BridgeError)?.isConnectionLost ?? false) { Haptics.error() }
                return
            }
            guard outbox.isCurrent(id, run: run) else { return }   // the connection went (linkWentDown)
            await refused(id, error, s)
        }
    }

    private func promptBlocks(_ item: OutboxItem) -> [JSON] {
        var blocks: [JSON] = []
        if !item.text.isEmpty { blocks.append(["type": "text", "text": .string(item.text)]) }
        for name in item.images {
            guard let data = outbox.data(name) else { continue }
            blocks.append(["type": "image", "mimeType": "image/jpeg", "data": .string(data.base64EncodedString())])
        }
        return blocks + item.files.compactMap(\.link)
    }

    /// The bridge took the message without a turn of its own, or says what became of an earlier copy.
    private func settle(_ id: String, _ handled: PromptHandling, _ s: ChatStore) {
        guard outbox.item(id) != nil else { return }
        switch handled.outcome {
        case .queued, .queuedToSteer:
            // it was mid-turn after all: the queue row shows it, not a bubble
            openingTurns.remove(id)
            outbox.handOver(id)
        case .steered, .alreadyRunning:
            openingTurns.remove(id)
            outbox.remove(id)
        case .movedOn:
            takeBackTurn(id, s)
            outbox.setNotSent(id, .movedOn)
        case .alreadySent:
            if handled.state != .running { takeBackTurn(id, s) } else { openingTurns.remove(id) }
            outbox.release(id)
            if let state = handled.state { outbox.apply(PromptStatus(id: id, state: state)) }
        }
    }

    /// The message was not taken.
    private func refused(_ id: String, _ error: Error, _ s: ChatStore) async {
        let e = error as? BridgeError
        takeBackTurn(id, s)
        if e?.code == BridgeError.lockedElsewhere {
            // opened on the computer meanwhile: nothing was sent
            s.lockedBy = e?.holder ?? "other"
            s.attached = false
            giveBack(id, s, why: nil)
            return
        }
        if e?.code == BridgeError.changedElsewhere || e?.problem?.kind == .unknownSession, outbox.reloadOnce(id) {
            // the conversation moved on elsewhere since we loaded it (or the bridge let go of it): reload the
            // transcript, then send on top of it
            outbox.release(id)
            await attach(s)
            if s.lockedBy != nil { giveBack(id, s, why: nil) }
            return
        }
        giveBack(id, s, why: error.localizedDescription)
    }

    /// The user is still there: text, pictures and files go back into the composer. A message that went out by itself stays
    /// in the transcript as not sent.
    private func giveBack(_ id: String, _ s: ChatStore, why: String?) {
        guard let item = outbox.item(id), !item.state.isNotSent else { return }
        Haptics.error()
        guard outbox.isByUser(id) else { withAnimation(Motion.layout) { outbox.setNotSent(id, .failed); refreshOutgoing(s) }; return }
        let images = item.images.compactMap { outbox.data($0) }
        let files = outbox.pendingFiles(item)
        withAnimation(Motion.layout) { outbox.remove(id); refreshOutgoing(s) }
        if !item.text.isEmpty { s.unsentDraft = item.text }
        if !images.isEmpty { s.unsentImages = images }
        if !files.isEmpty { s.unsentFiles = files }
        if let why { s.composerError = why }
    }

    // MARK: the user's choice

    func sendUnsent(_ s: ChatStore, _ id: String) {
        guard let item = outbox.item(id) else { return }
        if item.kind == .shell {
            guard canGoOut(s), !s.running, !s.shellRunning else { return }
            outbox.remove(id)
            withAnimation(Motion.layout) { runShell(s, command: item.text, id: item.state == .unsure ? UUID().uuidString : id) }
            return
        }
        outbox.sendAgain(id, after: basis(s), sendingNow: canGoOut(s))
        withAnimation(Motion.layout) { pump(s) }
        Haptics.impact(.light)
    }

    /// A shell command runs only on a working link, between turns.
    func canSendUnsent(_ s: ChatStore, _ id: String) -> Bool {
        outbox.item(id)?.kind != .shell || (canGoOut(s) && !s.running && !s.shellRunning)
    }

    func discardUnsent(_ s: ChatStore, _ id: String) {
        outbox.discard(id)
        withAnimation(Motion.layout) { pump(s) }
        Haptics.selection()
    }

    /// Tells the bridge that a message it may have is not wanted. One that is with the agent already stays.
    private func unsend(_ item: OutboxItem, _ s: ChatStore) {
        _ = outbox.begin(item.id)
        Task {
            do {
                let r = try await link.call("bridge/unsend", JSON(encoding: UnsendParams(sessionId: item.sessionId, id: item.id, agent: s.agent)))
                _ = try r.decoded(as: UnsendResult.self, what: "bridge/unsend result")
                outbox.remove(item.id)
            } catch let e as BridgeError where e.isConnectionLost || e.code == BridgeError.timeout.code {
                outbox.release(item.id)   // with the next connection
            } catch {
                outbox.remove(item.id)
            }
            giveUpLink(s)
        }
    }

    // MARK: the link

    /// The connection is gone: what was under way waits for the next one.
    func linkWentDown() {
        for s in stores.values { s.inSync = false }
        for id in openingTurns {
            if let item = outbox.item(id), let s = stores[item.sessionId] { takeBackTurn(id, s) }
        }
        openingTurns = []
        outbox.linkDown()
        borrowed = []
        withAnimation(Motion.layout) { for s in stores.values { refreshOutgoing(s) } }
        watchDeadline()
    }

    /// Connected: conversations with something to send, or with something the bridge has to be asked about, are attached
    /// too, though nobody looks at them.
    func attachForOutbox() {
        outbox.expire()
        for (sid, agent) in outbox.sessionsNeedingLink {
            let s = store(for: sid)
            guard !s.attached, !s.pendingAttach, !s.attaching else { continue }
            if knownAgent(of: sid) == nil { s.agent = agent }
            if !isOnScreen(sid) { borrowed.insert(sid) }
            Task { await attach(s) }
        }
        watchDeadline()
    }

    /// After an attach: what the bridge says became of the messages it was asked about, then on with the next one.
    func attached(_ s: ChatStore, outbox statuses: [PromptStatus]) {
        for status in statuses { outbox.apply(status) }
        for q in s.queued { if let id = q.promptId { handedOver(id) } }
        withAnimation(Motion.layout) { pump(s) }
        repeatStop(s)
    }

    /// The queue the bridge sent holds this message.
    func handedOver(_ id: String) {
        guard let item = outbox.item(id), item.state == .waiting else { return }
        openingTurns.remove(id)
        outbox.handOver(id)
    }

    /// Its echo is in the transcript: the bridge has it for good.
    func promptSeen(_ id: String, _ s: ChatStore) {
        openingTurns.remove(id)
        guard outbox.item(id) != nil else { return }
        outbox.remove(id)
        refreshOutgoing(s)
        Task { withAnimation(Motion.layout) { pump(s) } }
    }

    /// A conversation attached only for its waiting messages is let go once they are out.
    private func giveUpLink(_ s: ChatStore) {
        guard borrowed.contains(s.sessionId), !s.attaching, !outbox.isBusy(s.sessionId) else { return }
        borrowed.remove(s.sessionId)
        if !isOnScreen(s.sessionId) { detach(s) }
    }

    /// The last view of a conversation went away while a message waits: it stays attached until that is out.
    func keepsLink(_ s: ChatStore) -> Bool {
        guard s.attached, outbox.isBusy(s.sessionId) else { return false }
        borrowed.insert(s.sessionId)
        return true
    }

    /// One timer for the next message that will have waited too long.
    private func watchDeadline() {
        deadlineTask?.cancel()
        guard let at = outbox.nextDeadline else { deadlineTask = nil; return }
        deadlineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.1, at.timeIntervalSinceNow + 0.1)))
            guard !Task.isCancelled, let self else { return }
            let changed = self.outbox.expire()
            withAnimation(Motion.layout) { for sid in changed { if let s = self.stores[sid] { self.refreshOutgoing(s) } } }
            self.watchDeadline()
        }
    }

    // MARK: shell

    /// "!" shell mode: run `command` in the conversation's folder on the agent's host. The bridge logs it in Claude
    /// Code's transcript format and hands it to the model with the next prompt. It never runs by itself later: when the
    /// connection goes, the bridge is asked what became of it, and one it does not know stays as not sent.
    func runShell(_ s: ChatStore, command: String, id: String = UUID().uuidString) {
        // the iOS keyboard's smart punctuation can't be turned off per field from SwiftUI: undo it for the shell
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2014}", with: "--")
        guard !cmd.isEmpty, !s.shellRunning else { return }
        outbox.write(cmd, kind: .shell, id: id, in: s.sessionId, agent: s.agent, after: nil, sendingNow: true)
        _ = outbox.begin(id)
        outbox.attempt(id)
        s.shellRunning = true
        Task {
            do {
                let r = try await link.call("bridge/shell", JSON(encoding: ShellParams(sessionId: s.sessionId, id: id, command: cmd, agent: s.agent)), timeout: 160)
                    .decoded(as: ShellResult.self, what: "bridge/shell result")
                outbox.remove(id)
                if r.exitCode != 0 { Haptics.warning() }
            } catch let e as BridgeError where e.isConnectionLost {
                // the next attach says whether it ran
                outbox.release(id)
            } catch {
                outbox.remove(id)
                if (error as? BridgeError)?.code != BridgeError.alreadySent { s.composerError = error.localizedDescription; Haptics.error() }
            }
            s.shellRunning = false
        }
    }

    // MARK: stop

    /// Stops the turn on screen. One that comes late must not stop the next turn, so it names the turn it is for; when the
    /// connection goes, it is sent again only if that turn still runs.
    func cancel(_ s: ChatStore) {
        let turn = s.turnStamp
        Task {
            do {
                _ = try await link.call("session/cancel", JSON(encoding: CancelParams(sessionId: s.sessionId, turnStartedAt: turn, agent: s.agent)))
            } catch let e as BridgeError where e.isConnectionLost {
                stops[s.sessionId] = turn
            } catch {}
        }
    }

    private func repeatStop(_ s: ChatStore) {
        guard let turn = stops.removeValue(forKey: s.sessionId), s.running, s.turnStamp == turn else { return }
        cancel(s)
    }
}
