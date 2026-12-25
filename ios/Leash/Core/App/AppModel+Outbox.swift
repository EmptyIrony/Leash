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

    /// The conversation as it is on screen, for a message that goes out later. Nothing was on screen before it was loaded
    /// once: that fits no conversation, and the user decides when they have seen it.
    private func basis(_ s: ChatStore) -> PromptBasis {
        PromptBasis(epoch: s.epoch ?? "", seq: s.epoch == nil ? 0 : s.lastSeq)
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
            case .handedOver, .taken, .discarding: return nil
            case .waiting:
                // a command is not shown while it runs, nor before the bridge was asked what became of it
                if i.kind == .shell || outbox.isQuiet(i.id) { return nil }
                note = up || outbox.isUnderWay(i.id) ? .sending : .waiting
            case .failed where s.givenBack.contains(i.id): return nil   // the composer is about to have it
            case .late, .movedOn, .failed, .held: note = .notSent
            case .unsure: note = .unsure
            }
            return OutgoingMessage(id: i.id, item: outbox.bubble(i), writtenAt: i.writtenAt, note: note, opensTurn: openingTurns.contains(i.id))
        }
        if next != s.outgoing { s.outgoing = next }
    }

    /// Sends the next waiting message of a conversation, if there is one and it can go.
    func pump(_ s: ChatStore) {
        defer { refreshOutgoing(s); watchDeadline(); giveUpLink(s) }
        guard canGoOut(s) else {
            // while it is loaded again for a message (`refused`), that one is still on its way
            if !s.attaching { outbox.conversationLeft(s.sessionId) }
            expireOutbox()
            return
        }
        expireOutbox()
        for i in outbox.items(in: s.sessionId) where i.state == .discarding && !outbox.isUnsending(i.id) { unsend(i, s) }
        guard let item = outbox.next(in: s.sessionId) else { return }
        let run = outbox.begin(item.id)
        // without files it goes in this very step, so the bubble and the running turn appear together
        if !item.files.contains(where: { $0.needsUpload() }) { startTurn(item, s) }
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
        let byUser = outbox.isByUser(id)
        do {
            for (i, f) in (outbox.item(id)?.files ?? []).enumerated() where f.needsUpload() {
                guard let picked = outbox.pendingFile(f) else { throw unreadable(f.name) }
                let link = try await upload(picked, to: s)
                outbox.uploaded(id, file: i, as: link)
                guard outbox.isCurrent(id, run: run) else { return }
            }
            guard let item = outbox.item(id), item.state == .waiting else { outbox.release(id); return }
            // locked or closed while its files went up: it was meant for the conversation as it was then
            guard canGoOut(s) else { outbox.park(id); return }
            let prompt = try promptBlocks(item)
            startTurn(item, s)
            refreshOutgoing(s)
            syncKeepRunning(trigger: outbox.isByUser(id) ? .userInitiated : .stateUpdate)
            let after = outbox.isByUser(id) ? nil : item.after ?? PromptBasis(epoch: "", seq: 0)
            let params = try JSON(encoding: PromptParams(sessionId: s.sessionId, id: id, after: after, steer: item.steer ? true : nil, agent: s.agent))
            outbox.attempt(id)
            let r = try await link.call("session/prompt", params.with("prompt", .array(prompt)), timeout: nil)
            outbox.answered(id)
            // a turn that ran answers with the agent's own result, which has no outcome
            guard r["outcome"] != nil else { openingTurns.remove(id); outbox.remove(id); return }
            let handled = try r.decoded(as: PromptHandling.self, what: "session/prompt result")
            settle(id, handled, s)
            // the bridge is still looking at the first one: ask again shortly
            if handled.outcome == .alreadySent, handled.state == .accepted { try? await Task.sleep(for: .seconds(2)) }
        } catch {
            let e = error as? BridgeError
            if e?.isConnectionLost != true { outbox.answered(id) }
            guard let item = outbox.item(id), item.state != .taken else {
                // its echo has come: what went wrong is the turn, which the bridge logs as a notice
                guard e?.isConnectionLost != true else { return }
                Haptics.error()
                // an agent that stopped may not have it: the next attach says so
                if e?.problem?.kind != .agentExited { outbox.remove(id) }
                return
            }
            guard outbox.isCurrent(id, run: run) else { return }   // the connection went (linkWentDown)
            await refused(id, error, byUser: byUser, s)
        }
    }

    private func unreadable(_ name: String) -> BridgeError {
        BridgeError(code: -3, message: String(localized: "Couldn't read: \(name)"))
    }

    /// All of the message, or none of it.
    private func promptBlocks(_ item: OutboxItem) throws -> [JSON] {
        var blocks: [JSON] = []
        if !item.text.isEmpty { blocks.append(["type": "text", "text": .string(item.text)]) }
        for name in item.images {
            guard let data = outbox.data(name) else { throw unreadable(String(localized: "Photo")) }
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
            outbox.take(id)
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
    private func refused(_ id: String, _ error: Error, byUser: Bool, _ s: ChatStore) async {
        let e = error as? BridgeError
        takeBackTurn(id, s)
        if e?.code == BridgeError.lockedElsewhere {
            // opened on the computer meanwhile: nothing was sent
            s.lockedBy = e?.holder ?? "other"
            s.attached = false
            giveBack(id, s, byUser: byUser, why: nil)
            return
        }
        if e?.code == BridgeError.changedElsewhere || e?.problem?.kind == .unknownSession, outbox.reloadOnce(id) {
            // the conversation moved on elsewhere since we loaded it (or the bridge let go of it): reload the
            // transcript, then send on top of it
            outbox.release(id)
            await attach(s)
            if s.lockedBy != nil { giveBack(id, s, byUser: byUser, why: nil) }
            return
        }
        giveBack(id, s, byUser: byUser, why: error.localizedDescription)
    }

    /// It stays in the transcript as not sent. Is the user still there, the composer may take it over (`takeBack`).
    private func giveBack(_ id: String, _ s: ChatStore, byUser: Bool, why: String?) {
        guard let item = outbox.item(id), !item.state.isNotSent else { return }
        Haptics.error()
        outbox.setNotSent(id, .failed)
        if byUser, outbox.item(id) != nil {
            if let why { s.composerError = why }
            offer(id, s)
        }
        withAnimation(Motion.layout) { refreshOutgoing(s) }
    }

    /// To the composer of this conversation, if one is on screen. It takes it at once, or the message shows as not sent.
    private func offer(_ id: String, _ s: ChatStore) {
        guard isOnScreen(s.sessionId) else { return }
        s.givenBack.append(id)
        refreshOutgoing(s)
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            withdraw([id], s)
        }
    }

    /// No composer took these.
    func withdraw(_ ids: [String], _ s: ChatStore) {
        guard s.givenBack.contains(where: ids.contains) else { return }
        s.givenBack.removeAll(where: ids.contains)
        withAnimation(Motion.layout) { refreshOutgoing(s) }
    }

    /// The composer takes what it was offered, all of it in the order it was written. It is the composer's from then on:
    /// what was typed there meanwhile stays after it.
    func takeBack(_ s: ChatStore) -> (text: String, images: [Data], files: [PendingFile])? {
        guard !s.givenBack.isEmpty else { return nil }
        let ids = s.givenBack
        s.givenBack = []
        let taken = ids.compactMap { outbox.takeBack($0) }
        // one that cannot be read stays, and shows as not sent
        withAnimation(Motion.layout) { refreshOutgoing(s) }
        guard !taken.isEmpty else { return nil }
        return (taken.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n"), taken.flatMap(\.images), taken.flatMap(\.files))
    }

    /// Text the user gets back from the bridge (a message taken out of its queue, an undone one).
    func putBack(_ text: String, images: [Data] = [], _ s: ChatStore) {
        guard !text.isEmpty || !images.isEmpty else { return }
        let id = outbox.putBack(text, images: images, in: s.sessionId, agent: s.agent)
        offer(id, s)
        withAnimation(Motion.layout) { refreshOutgoing(s) }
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
        outbox.unsend(item.id, true)
        Task {
            do {
                let r = try await link.call("bridge/unsend", JSON(encoding: UnsendParams(sessionId: item.sessionId, id: item.id, agent: s.agent)))
                _ = try r.decoded(as: UnsendResult.self, what: "bridge/unsend result")
                outbox.remove(item.id)
            } catch let e as BridgeError where e.isConnectionLost || e.code == BridgeError.timeout.code {
                outbox.unsend(item.id, false)   // with the next connection
            } catch {
                outbox.remove(item.id)
            }
            pump(s)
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
        if outbox.readDisk() { for s in stores.values { refreshOutgoing(s) } }
        expireOutbox()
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

    /// Its echo is in the transcript. The bridge writes down that it gave it to the agent only after that, so the copy
    /// here stays until the turn is over.
    func promptSeen(_ id: String, _ s: ChatStore) {
        openingTurns.remove(id)
        guard let item = outbox.item(id), item.state != .taken else { return }
        outbox.take(id)
        refreshOutgoing(s)
        Task { withAnimation(Motion.layout) { pump(s) } }
    }

    /// The turn of a conversation ended, or its command did. When the agent stopped in the middle, what it has is asked
    /// at the next attach.
    func turnEnded(_ sessionId: String, stopReason: String?, kind: OutboxItem.Kind = .message) {
        guard stopReason != "error", stopReason != "agent_exited" else { return }
        outbox.turnEnded(in: sessionId, kind: kind)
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
            self.expireOutbox()
            self.watchDeadline()
        }
    }

    /// Messages that waited too long are not sent by themselves any more, in every conversation.
    private func expireOutbox() {
        let changed = outbox.expire().compactMap { stores[$0] }
        if !changed.isEmpty { withAnimation(Motion.layout) { changed.forEach(refreshOutgoing) } }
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
            } catch let e as BridgeError where e.isConnectionLost || e.code == BridgeError.timeout.code {
                // the next attach says whether it ran
                outbox.release(id)
                if !e.isConnectionLost { Task { await attach(s) } }
            } catch let e as BridgeError where e.code == BridgeError.alreadySent {
                outbox.remove(id)
            } catch {
                // refused before it ran: the command is still the user's
                if outbox.item(id)?.state == .taken { outbox.remove(id) } else { outbox.setNotSent(id, .failed) }
                s.composerError = error.localizedDescription
                Haptics.error()
            }
            outbox.answered(id)
            s.shellRunning = false
            withAnimation(Motion.layout) { refreshOutgoing(s) }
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
