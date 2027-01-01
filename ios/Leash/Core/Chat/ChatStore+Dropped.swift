import Foundation

extension ChatStore {
    var hasTranscript: Bool { epoch != nil || !entries.isEmpty }

    /// Gives the transcript up, with all that refers to it. What else is known of the conversation stays (title, folder,
    /// model, mode, context, prompt cache, queue), and so does this object. Until `reset` brings the whole transcript it
    /// takes no single events: without an epoch the bridge is asked for everything, never for what came since `lastSeq`.
    func dropTranscript() {
        cancelThoughtIdleTranslation()
        for (id, s) in subIndex { if let start = s.startedAt { subagentTimes[id] = (start, s.endedAt) } }
        entries = []
        toolIndex = [:]
        resetTurnPlans()
        subIndex = [:]
        adoptedEcho = nil
        echoImagesToSkip = 0
        promptSuggestions = []
        expandedGroups = []
        expandedSteps = []
        collapsedLiveChecklists = []
        expandedDoneChecklists = []
        expandedLiveHeaderChecklists = []
        hasMoreHistory = false
        oldestHistoryCursor = nil
        epoch = nil
        lastSeq = 0
        cachedDisplayItems = nil
        cachedDisplayKey = nil
        structureVersion += 1
        transcriptDropped = true
    }

    /// A replay does not say how long a subagent ran.
    func restoreSubagentTimes() {
        for (id, t) in subagentTimes {
            guard let s = subIndex[id] else { continue }
            if s.startedAt == nil { s.startedAt = t.start; s.endedAt = t.end }
            subagentTimes[id] = nil
        }
    }
}
