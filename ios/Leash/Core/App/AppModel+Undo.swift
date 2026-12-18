import Foundation
import SwiftUI

/// Bridge preview for "Undo to this point": conversation rollback mode + optional git workspace diff.
struct UndoPreview: Equatable {
    let supported: Bool
    let mode: String
    let promptText: String
    let turnIndex: Int
    let turnsRemoved: Int
    let canRevertFiles: Bool
    let changedFileCount: Int
    let changedFiles: [String]
    let headChanged: Bool
    let fileRevertUnavailableReason: String?
    let reason: String?

    init(_ j: JSON) {
        self.supported = j["supported"]?.bool == true
        self.mode = j["mode"]?.string ?? ""
        self.promptText = j["promptText"]?.string ?? ""
        self.turnIndex = j["turnIndex"]?.int ?? 0
        self.turnsRemoved = j["turnsRemoved"]?.int ?? 0
        self.canRevertFiles = j["canRevertFiles"]?.bool == true
        self.changedFileCount = j["changedFileCount"]?.int ?? 0
        self.changedFiles = (j["changedFiles"]?.array ?? []).compactMap(\.string)
        self.headChanged = j["headChanged"]?.bool == true
        self.fileRevertUnavailableReason = j["fileRevertUnavailableReason"]?.string
        self.reason = j["reason"]?.string
    }
}

/// Bridge result after executing "Undo to this point".
struct UndoResult: Equatable {
    let mode: String
    let sessionId: String
    let newSessionId: String?
    let promptText: String
    let filesReverted: Bool
    let revertedFileCount: Int

    init(_ j: JSON) {
        self.mode = j["mode"]?.string ?? ""
        self.sessionId = j["sessionId"]?.string ?? ""
        self.newSessionId = j["newSessionId"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        self.promptText = j["promptText"]?.string ?? ""
        self.filesReverted = j["filesReverted"]?.bool == true
        self.revertedFileCount = j["revertedFileCount"]?.int ?? 0
    }
}

extension AppModel {
    func undoPreview(_ s: ChatStore, seq: Int?, messageId: String?, userIndex: Int?) async throws -> UndoPreview {
        var params: [String: JSON] = [
            "sessionId": .string(s.sessionId),
            "agent": .string(s.agent),
        ]
        if let seq, seq > 0 { params["seq"] = .number(Double(seq)) }
        if let messageId, !messageId.isEmpty { params["messageId"] = .string(messageId) }
        if let userIndex { params["userIndex"] = .number(Double(userIndex)) }
        let r = try await link.call("bridge/undoPreview", .object(params), timeout: 15)
        return UndoPreview(r)
    }

    func performUndo(_ s: ChatStore, seq: Int?, messageId: String?, userIndex: Int?, revertFiles: Bool) async throws -> UndoResult {
        var params: [String: JSON] = [
            "sessionId": .string(s.sessionId),
            "agent": .string(s.agent),
            "revertFiles": .bool(revertFiles),
        ]
        if let seq, seq > 0 { params["seq"] = .number(Double(seq)) }
        if let messageId, !messageId.isEmpty { params["messageId"] = .string(messageId) }
        if let userIndex { params["userIndex"] = .number(Double(userIndex)) }
        let r = try await link.call("bridge/undo", .object(params), timeout: 45)
        let result = UndoResult(r)

        if let newSid = result.newSessionId {
            // Prepare the branched/new store immediately so opening it feels instant and pre-fills the composer.
            let next = store(for: newSid)
            next.agent = s.agent
            next.cwd = s.cwd
            next.title = result.mode == "fork" ? s.title : nil
            if !result.promptText.isEmpty {
                setDraft(result.promptText, for: newSid)
            }
            Task { await refreshSessions() }
        } else {
            // In-place rewind: resync the truncated transcript and restore the undone prompt into the composer.
            await attach(s)
            if !result.promptText.isEmpty {
                s.unsentDraft = result.promptText
            }
        }
        return result
    }

    func forkSession(_ s: ChatStore, seq: Int? = nil, messageId: String? = nil) async throws -> String {
        var params: [String: JSON] = [
            "sessionId": .string(s.sessionId),
            "agent": .string(s.agent),
        ]
        if let seq, seq > 0 { params["seq"] = .number(Double(seq)) }
        if let messageId, !messageId.isEmpty { params["messageId"] = .string(messageId) }
        let r = try await link.call("bridge/fork", .object(params), timeout: 30)
        guard let newSid = r["sessionId"]?.string, !newSid.isEmpty else {
            throw BridgeError(code: -32603, message: "bridge/fork returned no sessionId")
        }
        let next = store(for: newSid)
        next.agent = s.agent
        next.cwd = r["cwd"]?.string ?? s.cwd
        next.title = s.title
        Task { await refreshSessions() }
        return newSid
    }
}
