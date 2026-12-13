import Foundation
import Observation
import SwiftUI

/// The Team board's model: the bridge's board when it keeps threads, the sample (played while a Team view is on screen)
/// when it does not. Actions go to the bridge; on the sample they change only the sample.
@Observable
@MainActor
final class TeamModel {
    static let shared = TeamModel()

    var app: AppModel { .shared }
    var sample: TeamBoard

    /// The bridge has no threads (an older one, or none connected), or you asked for the sample (View > Sample Team
    /// Board, for trying the board without agents): the board is the sample.
    var isSample: Bool { forcesSample || !app.teamSupported }

    /// Temporary, until real boards are common: shows the sample even with a bridge that keeps threads.
    var forcesSample = UserDefaults.standard.bool(forKey: "teamSample") {
        didSet { UserDefaults.standard.set(forcesSample, forKey: "teamSample") }
    }

    /// User-defined role notes per agent (shown under the agent's name on the board).
    var customRoles: [String: String] = (UserDefaults.standard.dictionary(forKey: "teamMemberRoles") as? [String: String]) ?? [:] {
        didSet { UserDefaults.standard.set(customRoles, forKey: "teamMemberRoles") }
    }

    func role(for m: TeamMember) -> String {
        if let custom = customRoles[m.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
        return m.role
    }

    func setRole(_ text: String, for agentId: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { customRoles.removeValue(forKey: agentId) } else { customRoles[agentId] = trimmed }
    }

    var board: TeamBoard {
        guard !isSample else { var b = sample; b.done = b.threads.filter(\.merged); return b }
        return TeamModel.live(app.teamBoard, app: app)
    }

    @ObservationIgnored private var script: Task<Void, Never>?
    @ObservationIgnored private var viewers = 0
    /// The sample's next scripted step (it pauses while no Team view is on screen).
    @ObservationIgnored private var nextStep = 0
    /// The sample's agents on another computer whose folder you named once (asked like the bridge asks).
    @ObservationIgnored var sampleFolders: Set<String> = []
    /// What a sample hand-over that is stopped puts back.
    @ObservationIgnored var sampleUndo: [String: TeamThread] = [:]

    init() { sample = SampleTeam.board(now: Date()) }

    func appeared() {
        viewers += 1
        if viewers == 1 { play() }
    }

    func disappeared() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { script?.cancel(); script = nil }
    }

    /// The sample from the top: its starting board, then a minute of the team at work.
    func replay() {
        script?.cancel(); script = nil
        withAnimation(Motion.layout) { sample = SampleTeam.board(now: Date()) }
        nextStep = 0
        sampleFolders = []
        sampleUndo = [:]
        if viewers > 0 { play() }
    }

    private func play() {
        guard isSample, script == nil, nextStep < SampleTeam.steps.count else { return }
        script = Task { [weak self] in
            while let self, self.nextStep < SampleTeam.steps.count {
                let step = SampleTeam.steps[self.nextStep]
                try? await Task.sleep(for: .seconds(step.after))
                if Task.isCancelled { return }
                withAnimation(Motion.layout) {
                    step.apply(&self.sample, Date())
                    self.sample.updatedAt = Date()
                }
                self.nextStep += 1
            }
            self?.script = nil
        }
    }

    // MARK: Actions

    /// Gives a thread to another agent. If someone holds it, that agent first writes a handoff note (its conversation
    /// rests meanwhile); then the other one picks it up with the note and your question. folder: where the other agent
    /// works, when it is on another computer and the bridge does not know yet (it throws BridgeError.needsFolder).
    /// images (JPEG) and attachments (resource_link blocks from AppModel.upload) go to the other agent with the note.
    func handOver(_ id: String, to agent: String, question: String, folder: String? = nil, fresh: Bool = false,
                  images: [Data] = [], attachments: [JSON] = []) async throws {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSample else { try sampleHandOver(id, to: agent, question: q, folder: folder, fresh: fresh); return }
        var p: [String: JSON] = ["threadId": .string(id), "to": .string(agent), "question": .string(q)]
        if let folder, !folder.isEmpty { p["cwd"] = .string(folder) }
        if fresh { p["fresh"] = true }
        Self.addExtras(&p, images: images, attachments: attachments)
        _ = try await app.teamCall("team/handOver", p)
    }

    /// Something you say in a thread, to whoever holds it: text, pictures (JPEG) and files already uploaded to its
    /// computer (resource_link blocks from AppModel.upload).
    func send(_ text: String, images: [Data] = [], attachments: [JSON] = [], in id: String) async throws {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !images.isEmpty || !attachments.isEmpty else { return }
        guard !isSample else {
            sampleSend(t, files: attachments.compactMap { FileRef(block: $0) }, imageCount: images.count, in: id)
            return
        }
        var p: [String: JSON] = ["threadId": .string(id), "text": .string(t)]
        Self.addExtras(&p, images: images, attachments: attachments)
        _ = try await app.teamCall("team/send", p)
    }

    private static func addExtras(_ p: inout [String: JSON], images: [Data], attachments: [JSON]) {
        if !images.isEmpty {
            p["images"] = .array(images.map { .object(["mimeType": "image/jpeg", "data": .string($0.base64EncodedString())]) })
        }
        if !attachments.isEmpty { p["attachments"] = .array(attachments) }
    }

    /// A new thread: a new conversation of agent's in folder, started with text; or, with sessionId, a conversation
    /// you already have. Without a title it is named after text's first line or the conversation. Returns the new
    /// thread's id when known.
    @discardableResult
    func start(agent: String, folder: String?, title: String? = nil, text: String, sessionId: String? = nil) async throws -> String? {
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !isSample else {
            let conversation = sessionId.flatMap { s in app.sessions.first { $0.id == s }?.displayTitle }
            return sampleStart(agent: agent, text: text, conversation: name.isEmpty ? conversation : name)
        }
        var p: [String: JSON] = ["agent": .string(agent), "text": .string(text)]
        if !name.isEmpty { p["title"] = .string(name) }
        if let folder, !folder.isEmpty { p["cwd"] = .string(folder) }
        if let sessionId { p["sessionId"] = .string(sessionId) }
        let res = try await app.teamCall("team/start", p)
        return res["thread"]?["id"]?.string
    }

    /// Promotes a standalone conversation into a thread (if not already in one) and hands it over to another agent.
    func promoteAndHandOver(sessionId: String, fromAgent: String, to target: String, question: String, folder: String? = nil) async throws -> String {
        let tid: String
        if let existing = board.thread(forSession: sessionId) {
            tid = existing.id
        } else {
            guard let created = try await start(agent: fromAgent, folder: nil, text: "", sessionId: sessionId) else {
                throw BridgeError(code: -1, message: String(localized: "Couldn’t start a thread from this conversation."))
            }
            tid = created
        }
        try await handOver(tid, to: target, question: question, folder: folder)
        return tid
    }

    // MARK: Schedules

    /// Makes a schedule (draft.id empty) or changes one.
    func saveSchedule(_ draft: TeamSchedule) async throws {
        guard !isSample else { sampleSaveSchedule(draft); return }
        var p: [String: JSON] = ["agent": .string(draft.agent), "text": .string(draft.text), "title": .string(draft.title), "cwd": .string(draft.folder),
                                 "time": .string(String(format: "%02d:%02d", draft.hour, draft.minute)),
                                 "days": draft.days.map { d in JSON.array(d.map { JSON.number(Double($0)) }) } ?? JSON.null, "enabled": .bool(draft.enabled)]
        if !draft.id.isEmpty { p["id"] = .string(draft.id) }
        _ = try await app.teamCall("team/schedule", p)
    }

    func setSchedule(_ id: String, enabled: Bool) async throws {
        guard !isSample else {
            withAnimation(Motion.layout) {
                guard let i = sample.schedules.firstIndex(where: { $0.id == id }) else { return }
                sample.schedules[i].enabled = enabled
                let s = sample.schedules[i]
                sample.schedules[i].next = enabled ? TeamSchedule.firstRun(hour: s.hour, minute: s.minute, days: s.days) : nil
            }
            return
        }
        _ = try await app.teamCall("team/schedule", ["id": .string(id), "enabled": .bool(enabled)])
    }

    func removeSchedule(_ id: String) async throws {
        guard !isSample else { withAnimation(Motion.layout) { sample.schedules.removeAll { $0.id == id } }; return }
        _ = try await app.teamCall("team/unschedule", ["id": .string(id)])
    }

    /// An extra run now; the day's own run still comes.
    func runSchedule(_ id: String) async throws {
        guard !isSample else {
            guard let s = sample.schedules.first(where: { $0.id == id }) else { return }
            sampleStart(agent: s.agent, text: s.text, conversation: s.title + " · " + Date().formatted(date: .numeric, time: .omitted), scheduled: true)
            return
        }
        _ = try await app.teamCall("team/runSchedule", ["id": .string(id)])
    }

    /// Lets a hand-over an agent asked for go ahead: to the agent it named, or to another one. folder: as with handOver,
    /// for an agent on another computer (throws BridgeError.needsFolder). The automatic hand-overs count from zero again.
    func approve(_ id: String, to agent: String? = nil, folder: String? = nil) async throws {
        guard !isSample else { return }
        var p: [String: JSON] = ["threadId": .string(id)]
        if let agent { p["to"] = .string(agent) }
        if let folder, !folder.isEmpty { p["cwd"] = .string(folder) }
        _ = try await app.teamCall("team/approve", p)
    }

    /// The hand-over an agent asked for does not happen: it keeps the thread, and you drive it.
    func decline(_ id: String) async throws {
        guard !isSample else { return }
        _ = try await app.teamCall("team/decline", ["threadId": .string(id)])
    }

    /// How many hand-overs agents make on their own in a row before you approve the next (0: every one).
    func setAutoLimit(_ n: Int) async throws {
        guard !isSample else { return }
        _ = try await app.teamCall("team/settings", ["autoLimit": .number(Double(n))])
    }

    /// Standing instructions for some agents (empty text removes an agent's); the others keep theirs.
    func setStanding(_ changes: [String: String]) async throws {
        guard !isSample, !changes.isEmpty else { return }
        _ = try await app.teamCall("team/settings", ["standing": .object(changes.mapValues { .string($0) })])
    }

    func cancelHandOver(_ id: String) async throws {
        guard !isSample else { sampleCancel(id); return }
        _ = try await app.teamCall("team/cancelHandOver", ["threadId": .string(id)])
    }

    func markDone(_ id: String) async throws {
        guard !isSample else {
            withAnimation(Motion.layout) { sample.edit(id) { $0.merged = true }; sample.doneToday += 1 }
            return
        }
        _ = try await app.teamCall("team/done", ["threadId": .string(id)])
    }

    /// Back on the board (marked done by mistake).
    func reopen(_ id: String) async throws {
        guard !isSample else {
            withAnimation(Motion.layout) { sample.edit(id) { $0.merged = false }; sample.doneToday = max(0, sample.doneToday - 1) }
            return
        }
        _ = try await app.teamCall("team/reopen", ["threadId": .string(id)])
    }

    /// Allow or Deny on a permission prompt (by the agent's own allow-once / reject-once option).
    func answer(_ promptID: String, allow: Bool) {
        guard !isSample else { sampleAnswer(promptID, allow: allow); return }
        guard let p = app.pending[promptID] else { return }
        let options = p.params["options"]?.array ?? []
        let kinds = allow ? ["allow_once", "allow_always"] : ["reject_once", "reject_always"]
        let pick = kinds.lazy.compactMap { k in options.first { $0["kind"]?.string == k } }.first
        app.answerPermission(p, optionId: pick?["optionId"]?.string, kind: pick?["kind"]?.string ?? "")
    }

}
