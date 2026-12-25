import Foundation
import SwiftUI

// "Undo to this point" and branching a conversation off: bridge/undoPreview, bridge/undo, bridge/fork (UndoPreview,
// UndoResult, ForkResult in BridgeProtocol.swift).

extension AppModel {
    func undoPreview(_ s: ChatStore, seq: Int?, messageId: String?, userIndex: Int?) async throws -> UndoPreview {
        let params = UndoPreviewParams(sessionId: s.sessionId, seq: seq.flatMap { $0 > 0 ? $0 : nil },
                                       messageId: messageId.flatMap { $0.isEmpty ? nil : $0 }, userIndex: userIndex, agent: s.agent)
        return try await link.call("bridge/undoPreview", JSON(encoding: params), timeout: 15)
            .decoded(as: UndoPreview.self, what: "bridge/undoPreview result")
    }

    func performUndo(_ s: ChatStore, seq: Int?, messageId: String?, userIndex: Int?, revertFiles: Bool) async throws -> UndoResult {
        let params = UndoParams(sessionId: s.sessionId, seq: seq.flatMap { $0 > 0 ? $0 : nil }, messageId: messageId.flatMap { $0.isEmpty ? nil : $0 },
                                userIndex: userIndex, revertFiles: revertFiles, agent: s.agent)
        let result = try await link.callOnce("bridge/undo", JSON(encoding: params), timeout: 45)
            .decoded(as: UndoResult.self, what: "bridge/undo result")

        if let newSid = result.newSessionId {
            // Prepare the branched/new store immediately so opening it feels instant and pre-fills the composer.
            let next = store(for: newSid)
            next.agent = s.agent
            next.cwd = s.cwd
            next.title = result.mode == .fork ? s.title : nil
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
        let params = ForkParams(sessionId: s.sessionId, seq: seq.flatMap { $0 > 0 ? $0 : nil },
                                messageId: messageId.flatMap { $0.isEmpty ? nil : $0 }, agent: s.agent)
        let r = try await link.callOnce("bridge/fork", JSON(encoding: params), timeout: 30)
            .decoded(as: ForkResult.self, what: "bridge/fork result")
        let next = store(for: r.sessionId)
        next.agent = s.agent
        next.cwd = r.cwd
        next.title = s.title
        Task { await refreshSessions() }
        return r.sessionId
    }
}
