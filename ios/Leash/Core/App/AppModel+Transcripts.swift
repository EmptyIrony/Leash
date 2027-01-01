import Foundation

/// Transcripts a view needs for as long as it exists, also while something covers it: a conversation further down the
/// iPhone's stack is off screen (`unwatch`), but Back shows it as it was left. The model knows holds only weakly, so one
/// ends with its view.
@MainActor
final class TranscriptHold {
    fileprivate(set) var sessionIds: Set<String> = []
    /// The view is gone; what it still had under way keeps no transcript for it.
    fileprivate(set) var isOver = false

    struct Ref { weak var hold: TranscriptHold? }
}

/// Which conversations keep their transcript in memory. Every conversation opened keeps its ChatStore until the app
/// quits: views, closures and running calls hold that object, so a second one for the same conversation would miss what
/// they do and they would miss its updates. What is given up is the transcript in it (`ChatStore.dropTranscript`), which
/// is nearly all of its size; the next attach asks the bridge for it again, from the start.
extension AppModel {
    /// So many of the conversations left last keep theirs. The ones `keepsTranscript` names are not counted.
    static let keptTranscripts = 20

    /// It is shown, live, or has something of the user's that is not with the agent yet.
    func keepsTranscript(_ s: ChatStore) -> Bool {
        let id = s.sessionId
        if isOnScreen(id) || openRequest?.sessionId == id || transcriptHolds.contains(where: { $0.hold?.sessionIds.contains(id) == true }) { return true }
        if s.attached || s.attaching || s.pendingAttach || s.loadingMoreHistory { return true }
        if s.running || running.contains(id) || s.shellRunning { return true }
        if !outbox.items(in: id).isEmpty || !s.queued.isEmpty || s.removedQueued != nil || !s.givenBack.isEmpty { return true }
        if pending.values.contains(where: { $0.sessionId == id }) { return true }
        // typed here, or answered only here (/btw), and nowhere else
        return drafts[id] != nil || !s.sideQuestions.isEmpty
    }

    /// Gives up the transcripts beyond the limit, the ones left longest ago first. Not without a connection: they could
    /// not be loaded again, and nothing new is loaded meanwhile either.
    func trimTranscripts() {
        guard isConnected else { return }
        transcriptHolds.removeAll { $0.hold == nil }
        let left = stores.values.filter { $0.hasTranscript && !keepsTranscript($0) }
        guard left.count > Self.keptTranscripts else { return }
        for s in left.sorted(by: { $0.leftAt > $1.leftAt }).dropFirst(Self.keptTranscripts) {
            bufferedChunks[s.sessionId] = nil
            s.dropTranscript()
        }
    }

    /// The view with this hold shows these conversations now, and no others.
    func hold(_ hold: TranscriptHold, _ sessionIds: Set<String>) {
        hold.sessionIds = sessionIds
        if !transcriptHolds.contains(where: { $0.hold === hold }) { transcriptHolds.append(.init(hold: hold)) }
    }

    /// The view went away for good.
    func release(_ hold: TranscriptHold) {
        hold.sessionIds = []
        hold.isOver = true
    }

    /// Its place in the order the conversations were left in.
    func noteLeft(_ s: ChatStore) {
        leaves += 1
        s.leftAt = leaves
    }
}
