import Foundation
import Observation
import SwiftUI

// MARK: - Per-session transcript store

@Observable
@MainActor
final class ChatStore {
    let sessionId: String
    var agent: String = "agy"
    var cwd: String?
    var title: String?
    var entries: [ChatEntry] = []
    var running = false {
        didSet {
            if !oldValue && running {
                resetLiveTelemetry()
                promptSuggestions = []
            } else if oldValue && !running {
                finalizeTrailingThought()
            }
        }
    }
    /// A "!" shell command from any device is running on the agent's host.
    var shellRunning = false
    var lastStopReason: String?
    var configOptions: [ConfigOption] = []
    var modes: [SessionMode] = []
    var currentMode: String?
    var commands: [AgentCommand] = []
    /// Predicted next prompts from ACP `prompt_suggestions_update` (transient; cleared on new turn).
    var promptSuggestions: [String] = []
    var usage: (used: Int, size: Int)?
    /// Its context in the provider's prompt cache, when the bridge knows of one.
    var promptCache: PromptCache?
    var autoApprove = false
    var turnStartedAt: Date?
    var attached = false
    var loading = false
    /// Older compacted history segments remain on the bridge above the currently loaded entries.
    var hasMoreHistory = false
    /// A `bridge/history` page request is currently in flight.
    var loadingMoreHistory = false
    /// Monotonic cursor (`first_seq`) for fetching the next older page via `bridge/history`.
    @ObservationIgnored var oldestHistoryCursor: Int?
    /// What went wrong with what is in the composer: a send refused before any turn started (the draft is back),
    /// a file that couldn't be attached or uploaded, a change the agent refused. Shown in the composer until
    /// dismissed or the next send; a turn that fails once running is a transcript notice instead.
    var composerError: String?
    /// The conversation couldn't be loaded; shown in place of the transcript (or under it) with Try Again.
    var loadError: String?
    /// Set while another client (Claude Code terminal / desktop app) has this conversation open: "cli", "claude-desktop", …
    var lockedBy: String?
    /// Messages in the outbox the user may have back: refused while they watched, or taken out of the queue. A composer on
    /// screen takes them over (`AppModel.takeBack`); any it does not take stay in the transcript as not sent.
    var givenBack: [String] = []
    /// Messages sent mid-turn that wait on the bridge for the turn to end (agents without steering, or "interrupt and send").
    var queued: [QueuedMessage] = []
    /// The queued message just removed, offered back until the undo window ends or the queue moves on.
    var removedQueued: RemovedQueued?
    /// Its content, from the bridge's answer to the removal (nil: it had already gone out, or the removal failed).
    @ObservationIgnored var removedPrompt: Task<[JSON]?, Never>?
    func forgetRemovedQueued() {
        removedQueued = nil
        removedPrompt = nil
    }
    /// Attached to the message being written here.
    let unsent = UnsentAttachments()
    /// /btw questions asked on this phone, oldest first; kept until closed (not synced to other devices).
    var sideQuestions: [SideQuestion] = []
    func resolveSideQuestion(_ id: UUID, answer: String?, error: String?) {
        guard let i = sideQuestions.firstIndex(where: { $0.id == id }) else { return }
        sideQuestions[i].answer = answer
        sideQuestions[i].error = error
    }
    /// The user's messages the bridge has not confirmed, in order, after the transcript (AppModel keeps this up to date).
    var outgoing: [OutgoingMessage] = []
    /// A message is on its way whose turn has nothing in the transcript yet.
    var awaitsEcho: Bool { outgoing.contains(where: \.opensTurn) }
    /// The transcript holds the user message with this id.
    @ObservationIgnored var onPromptSeen: ((String) -> Void)?
    /// Attached over the connection that is up now: the conversation is as the bridge has it.
    @ObservationIgnored var inSync = false
    /// When the running turn started, exactly as the bridge says it (which turn a stop is meant for).
    @ObservationIgnored var turnStamp: Double?
    /// bumps on structural transcript changes (entries added/reset, tool status/diff updates) — NOT on text streaming chunks
    var structureVersion = 0
    @ObservationIgnored var cachedDisplayItems: [DisplayItem]?
    @ObservationIgnored var cachedDisplayKey: DisplayCacheKey?

    struct DisplayCacheKey: Equatable {
        let structureVersion: Int
        let running: Bool
        let outgoing: [OutgoingMessage]
        let expandedGroups: Set<UUID>
    }

    var expandedGroups: Set<UUID> = []
    var expandedSteps: Set<UUID> = []
    /// Checklists open by default while their turn is live and collapse when it finishes; per-turn toggles override each state.
    var collapsedLiveChecklists: Set<UUID> = []
    var expandedDoneChecklists: Set<UUID> = []
    /// Top ActivityRow header checklist peek while a live turn's timeline already shows inline checklist snapshots.
    var expandedLiveHeaderChecklists: Set<UUID> = []

    func isChecklistExpanded(groupID: UUID, live: Bool) -> Bool {
        live ? !collapsedLiveChecklists.contains(groupID) : expandedDoneChecklists.contains(groupID)
    }

    func toggleChecklist(groupID: UUID, live: Bool) {
        if live {
            if !collapsedLiveChecklists.insert(groupID).inserted { collapsedLiveChecklists.remove(groupID) }
        } else {
            if !expandedDoneChecklists.insert(groupID).inserted { expandedDoneChecklists.remove(groupID) }
        }
    }

    func isLiveHeaderChecklistExpanded(groupID: UUID) -> Bool {
        expandedLiveHeaderChecklists.contains(groupID)
    }

    func toggleLiveHeaderChecklist(groupID: UUID) {
        if !expandedLiveHeaderChecklists.insert(groupID).inserted { expandedLiveHeaderChecklists.remove(groupID) }
    }
    @ObservationIgnored let liveGroupID = UUID()
    @ObservationIgnored var epoch: String?
    @ObservationIgnored var attaching = false
    @ObservationIgnored var reattachNeeded = false
    /// Conversation was opened while its agent was not ready; auto-attach once ready without faking `attached`.
    @ObservationIgnored var pendingAttach = false
    @ObservationIgnored var lastSeq = 0
    /// It was left while `bridge/attach` was under way.
    @ObservationIgnored var leftWhileAttaching = false
    /// When it was last left, counted over all conversations (`AppModel.leaves`); 0: never.
    @ObservationIgnored var leftAt = 0
    /// The transcript was given up (`dropTranscript`) and has not been loaded again.
    @ObservationIgnored var transcriptDropped = false
    /// Of the subagents in a transcript given up: how long they ran was seen here and is in no replay.
    @ObservationIgnored var subagentTimes: [String: (start: Date, end: Date?)] = [:]
    @ObservationIgnored var toolIndex: [String: ToolItem] = [:]
    @ObservationIgnored var planItem: PlanItem?
    @ObservationIgnored var markdownPlanItem: PlanItem?
    @ObservationIgnored var turnPlanItems: [PlanItem] = []
    /// Every subagent of this conversation by child session id, nested ones included (observed: a pushed
    /// subagent view finds its item again after a reattach rebuilt the transcript).
    var subIndex: [String: SubagentItem] = [:]
    func subagent(_ sessionId: String) -> SubagentItem? { subIndex[sessionId] }
    /// Subagents the main agent launched that still work, in launch order (nested ones show in their parent's view).
    var runningSubagents: [SubagentItem] { entries.compactMap { if case .subagent(let s) = $0, s.isRunning { return s }; return nil } }
    /// The optimistic bubble's item after the echo adopted it, and how many of the echo's image blocks it already shows.
    @ObservationIgnored weak var adoptedEcho: MessageItem?
    @ObservationIgnored var echoImagesToSkip = 0
    /// Idle-debounce task that translates the trailing paragraph of a live Gemini thought when streaming pauses.
    @ObservationIgnored var thoughtIdleTask: Task<Void, Never>?
    @ObservationIgnored weak var pendingIdleThought: MessageItem?
    /// Pause duration before translating the still-open trailing paragraph of a live Gemini thought (overridable in tests).
    @ObservationIgnored var thoughtIdleDelay: Duration = .milliseconds(1000)
    /// Live streaming telemetry state for the running turn (unobserved so 120Hz text bursts never invalidate ChatView).
    @ObservationIgnored var liveTelemetry = LiveTurnTelemetry()

    init(sessionId: String) { self.sessionId = sessionId }

    /// Prepends an older page of events (from `bridge/history`) ahead of the current transcript while
    /// keeping existing entry identities intact so scroll anchoring stays locked to the reader's row.
    func prependHistory(events: [JSON]) {
        guard !events.isEmpty else { return }
        let temp = ChatStore(sessionId: sessionId)
        temp.agent = agent
        temp.configOptions = configOptions
        for e in events { temp.apply(e["update"] ?? .null, seq: e["seq"]?.int) }
        if let e = temp.loadError { loadError = e }
        guard !temp.entries.isEmpty else { return }

        var toInsert: [ChatEntry] = []
        toInsert.reserveCapacity(temp.entries.count)
        for entry in temp.entries {
            switch entry {
            case .tool(let t):
                if toolIndex[t.toolCallId] != nil { continue }
                toolIndex[t.toolCallId] = t
                toInsert.append(entry)
            case .subagent(let older):
                if let existing = subIndex[older.sessionId] {
                    if existing.title == nil { existing.title = older.title }
                    if existing.agentType == nil { existing.agentType = older.agentType }
                    if existing.model == nil { existing.model = older.model }
                    if !older.entries.isEmpty {
                        let merged = older.entries.filter { e in
                            if case .tool(let t) = e { return existing.toolIndex[t.toolCallId] == nil }
                            if case .subagent(let s) = e { return subIndex[s.sessionId] == nil }
                            return true
                        }
                        for (tid, t) in older.toolIndex where existing.toolIndex[tid] == nil {
                            existing.toolIndex[tid] = t
                        }
                        existing.entries.insert(contentsOf: merged, at: 0)
                    }
                    continue
                }
                subIndex[older.sessionId] = older
                toInsert.append(entry)
            default:
                toInsert.append(entry)
            }
        }
        for (cid, s) in temp.subIndex where subIndex[cid] == nil {
            subIndex[cid] = s
        }
        restoreSubagentTimes()
        guard !toInsert.isEmpty else { return }
        entries.insert(contentsOf: toInsert, at: 0)
        cachedDisplayItems = nil
        structureVersion += 1
    }

    /// 0-based visible user-turn index matching bridge-rs `undo::extract_turns` (fallback if `firstSeq` is unavailable).
    func userTurnIndex(for target: MessageItem) -> Int? {
        var idx = 0
        var previous: MessageItem?   // the entry before, when it is a counted user message
        for entry in entries {
            guard case .message(let m) = entry, m.role == .user else { previous = nil; continue }
            let trimmed = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if UserSegment.isContinuation(m.text) || trimmed.hasPrefix("<bash-input>") { previous = nil; continue }
            // messages sent one right after the other are one turn to the bridge
            if let previous, previous.messageId == m.messageId { idx -= 1 }
            if m === target { return idx }
            idx += 1
            previous = m
        }
        return nil
    }

    /// Fold the flat transcript into: user message → activity group → final answer → stats.
    /// Memoized on structural state so high-frequency text streaming & typing never re-fold the full history.
    func displayItems() -> [DisplayItem] {
        let key = DisplayCacheKey(
            structureVersion: structureVersion,
            running: running,
            outgoing: outgoing,
            expandedGroups: expandedGroups
        )
        if let cached = cachedDisplayItems, cachedDisplayKey == key {
            return cached
        }
        let built = buildDisplayItems()
        cachedDisplayItems = built
        cachedDisplayKey = key
        return built
    }

    private func buildDisplayItems() -> [DisplayItem] {
        var out: [DisplayItem] = []
        var group: ActivityGroup? = nil
        var answers: [MessageItem] = []
        /// the newest turn's changes (by index in `out`), and whether a commit ran in or after that turn
        var latestChanges: Int?
        var committedSince = false
        let openEntries = openSteps()
        let open = Set(openEntries.map(\.id))

        func demoteAnswers() {
            guard !answers.isEmpty else { return }
            for a in answers where a.hasVisibleContent {
                if group == nil { group = ActivityGroup(id: a.id.derived(1)) }   // the message keeps its own id
                group!.steps.append(.message(a))
            }
            answers = []
        }
        func flush(stats: TurnStats? = nil) {
            var changes: TurnChanges? = nil
            let visibleAnswers = answers.filter(\.hasVisibleContent)
            if var g = group {
                g.stats = stats ?? g.stats
                g.answerFollows = !visibleAnswers.isEmpty
                if g.live && !expandedGroups.contains(g.id) {
                    out.append(contentsOf: liveTimeline(g, open: open))
                } else if g.live {
                    out.append(.activity(g))
                } else {
                    out.append(contentsOf: finishedTimeline(g).map { $0.working(at: open) })
                }
                if !g.live {
                    changes = TurnChanges(g)
                    let committed = TurnChanges.ranCommit(g.steps)
                    if changes != nil { committedSince = committed } else if committed { committedSince = true }
                }
            }
            for a in visibleAnswers { out.append(.answer(a)) }
            // answer, then what changed, then the stats line
            if let c = changes { latestChanges = out.count; out.append(.changes(c)) }
            group = nil; answers = []
        }

        for e in entries {
            switch e {
            case .message(let m):
                switch m.role {
                case .user: flush(); out.append(.user(m))
                case .agent: answers.append(m)
                case .thought:
                    if m.hasVisibleContent { demoteAnswers() }
                    if group == nil { group = ActivityGroup(id: m.id.derived(1)) }
                    group!.steps.append(e)
                }
            case .tool(let t):
                if !t.isStepsTool { demoteAnswers() }
                if group == nil { group = ActivityGroup(id: t.id.derived(1)) }
                group!.steps.append(e)
            case .subagent(let s):
                demoteAnswers()
                if group == nil { group = ActivityGroup(id: s.id.derived(1)) }
                group!.steps.append(e)
            case .plan(let p):
                if group == nil { group = ActivityGroup(id: p.id.derived(1)) }
                if !p.entries.isEmpty {
                    group!.planEntries = p.entries
                    group!.steps.append(e)
                } else if p.markdown == nil {
                    group!.planEntries = []
                }
                if p.markdown != nil { out.append(.planDoc(p)) }
            case .stats(let s):
                let st = s
                flush(stats: st)
                out.append(.stats(s))
            case .notice(let n):
                flush(); out.append(.notice(n))
            }
        }
        // While a sent message waits for its echo, nothing in `entries` belongs to the new turn yet: a live
        // group now would sit above the bubble and then jump below it when the echo lands.
        if running && !awaitsEcho {
            // the trailing group (or a fresh one) is live; an answer streaming at the end stays visible
            if group == nil {
                let lastIsUser: Bool = { if case .user? = out.last { return true }; return false }()
                if lastIsUser || out.isEmpty || !answers.isEmpty { group = ActivityGroup(id: liveGroupID) }
            }
            group?.live = true
            if answers.isEmpty { group?.carry(carriedStep(open: openEntries), from: out) }
        }
        flush()
        if let i = latestChanges, !committedSince, case .changes(var c) = out[i] { c.canCommit = true; out[i] = .changes(c) }
        // what is still to be sent is drawn as the transcript's last user rows, so the echo can adopt one in place
        for o in outgoing { out.append(.user(o.item)) }
        return out
    }

    /// A finished turn collapses thoughts, tools, and subagents into expandable activity rows, while keeping
    /// every visible assistant message inline in full prose so answers are never hidden inside a collapsed step rail.
    private func finishedTimeline(_ g: ActivityGroup) -> [DisplayItem] {
        let hasInlineAgentMessage = g.steps.contains {
            if case .message(let m) = $0 { return m.role == .agent && m.hasVisibleContent }
            return false
        }
        guard hasInlineAgentMessage else { return [.activity(g)] }

        var items: [DisplayItem] = []
        var run: [ChatEntry] = []
        var lastActivityIndex: Int?

        func flushRun() {
            guard let first = run.first else { return }
            let sub = ActivityGroup(id: first.id.derived(1), steps: run)
            if sub.hasVisibleSteps {
                lastActivityIndex = items.count
                items.append(.activity(sub))
            }
            run = []
        }

        for s in g.steps {
            switch s {
            case .message(let m) where m.role == .agent:
                if m.hasVisibleContent {
                    flushRun()
                    items.append(.answer(m))
                }
            case .tool(let t) where t.isStepsTool:
                continue
            case .plan:
                continue
            default:
                run.append(s)
            }
        }
        flushRun()

        let finalChecklistEntries: [PlanEntry] = {
            let visible = g.visibleChecklist
            if !visible.isEmpty {
                return visible.map { PlanEntry(content: $0.title, status: $0.status, priority: "medium") }
            }
            return []
        }()
        if let idx = lastActivityIndex, case .activity(var lastGroup) = items[idx] {
            lastGroup.stats = g.stats
            lastGroup.planEntries = finalChecklistEntries
            lastGroup.answerFollows = g.answerFollows
            items[idx] = .activity(lastGroup)
        } else if !finalChecklistEntries.isEmpty {
            var planGroup = ActivityGroup(id: g.id, stats: g.stats, planEntries: finalChecklistEntries)
            planGroup.answerFollows = g.answerFollows
            items.insert(.activity(planGroup), at: 0)
        }
        if let model = g.stats?.model, !model.isEmpty {
            for i in items.indices where i != lastActivityIndex {
                if case .activity(var earlier) = items[i] {
                    earlier.turnModel = model
                    items[i] = .activity(earlier)
                }
            }
        }
        return items
    }

    /// A live turn reads as it happens: the header, then thoughts, interim agent messages, and refreshed plan
    /// checklists in full with each run of tools/subagents between them folded to one expandable segment line.
    /// It stays unfolded across interim summaries while the turn is running, and folds back into the finished
    /// activity header once the turn ends.
    private func liveTimeline(_ g: ActivityGroup, open: Set<UUID>) -> [DisplayItem] {
        var items: [DisplayItem] = [.activity(g)]
        var run: [ChatEntry] = []
        var lastChecklistIndex: Int?
        var lastChecklistSteps: [ChecklistStep]?
        var visibleSinceLastChecklist = false

        func flushRun(last: Bool) {
            guard let first = run.first else { return }
            let listed = !StepRowModel.build(run).isEmpty
            let busy: Bool = run.contains {
                switch $0 {
                case .tool(let t): return !t.isStepsTool && (t.status == "in_progress" || t.status == "pending" || t.status.isEmpty)
                case .subagent(let s): return s.isRunning
                default: return false
                }
            }
            let openStep = run.last { open.contains($0.id) }
            let active = ((last || busy) && !g.answerFollows) || openStep != nil
            // a run with nothing to list (only the steps tool) shows only while it is the current live one
            guard active || listed else { run = []; return }
            let seg = StepSegment(id: first.id.derived(2), steps: run)
            let liveLine: String? = if !active { nil }
                else if let openStep { ActivityGroup(id: seg.id, steps: [openStep]).liveAction }
                else if busy || !listed { ActivityGroup(id: seg.id, steps: run, planEntries: g.planEntries).liveAction }
                else { seg.summary }
            items.append(.segment(StepSegment(id: seg.id, steps: run, liveLine: liveLine)))
            visibleSinceLastChecklist = true
            run = []
        }

        for s in g.steps {
            if case .message(let m) = s {
                if m.role == .agent {
                    if m.hasVisibleContent {
                        flushRun(last: false)
                        items.append(.answer(m))
                        visibleSinceLastChecklist = true
                    }
                } else if m.role == .thought {
                    if m.hasVisibleContent {
                        flushRun(last: false)
                        items.append(.thought(m))
                        visibleSinceLastChecklist = true
                    }
                }
            } else if let steps = ActivityGroup.checklistSteps(from: s) {
                if steps == lastChecklistSteps {
                    continue
                }
                flushRun(last: false)
                if !visibleSinceLastChecklist, let prevIdx = lastChecklistIndex, case .checklist(let prev) = items[prevIdx] {
                    items[prevIdx] = .checklist(LiveChecklist(id: prev.id, steps: steps, isLatest: true))
                } else {
                    if let prevIdx = lastChecklistIndex, case .checklist(var prev) = items[prevIdx] {
                        prev.isLatest = false
                        items[prevIdx] = .checklist(prev)
                    }
                    lastChecklistIndex = items.count
                    items.append(.checklist(LiveChecklist(id: s.id.derived(8), steps: steps, isLatest: true)))
                }
                lastChecklistSteps = steps
                visibleSinceLastChecklist = false
            } else if case .tool(let t) = s, t.isStepsTool {
                continue
            } else if case .plan = s {
                continue
            } else {
                run.append(s)
            }
        }
        flushRun(last: true)
        return items
    }
}
