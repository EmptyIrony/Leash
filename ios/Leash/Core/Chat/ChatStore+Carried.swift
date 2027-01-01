import Foundation

// A message sent into a running turn is taken up only once the step under way has finished. Until then the agent is still
// at that step, though the message already stands below it (android core/ChatStoreCarried.kt).

/// The step the agent is still at while a message sent into its turn waits.
struct CarriedStep {
    let step: ChatEntry
    /// The user's own message is taken up once this step ends, for certain (see `surelyWaits(for:)`).
    let messageNext: Bool
    /// Taken when created so a row fading out after the step ends keeps the step's name instead of saying "Thinking…".
    let action: String

    init(step: ChatEntry, messageNext: Bool) {
        self.step = step
        self.messageNext = messageNext
        self.action = ActivityGroup(id: step.id, steps: [step]).liveAction
    }

    /// When it began; nil when this device did not see it begin.
    var startedAt: Date? {
        switch step {
        case .tool(let t): return t.startedAt
        case .subagent(let s): return s.startedAt
        default: return nil
        }
    }
}

extension ChatStore {
    /// The step carried over the message(s) at the end of the transcript, the latest begun of several; nil once the agent has gone on.
    var carriedStep: CarriedStep? { carriedStep(open: openSteps()) }

    func carriedStep(open: [ChatEntry]) -> CarriedStep? {
        guard running, endsWithUserMessage, let step = open.first else { return nil }
        let own = entries.reversed().prefix { $0.id != step.id }.contains {
            if case .message(let m) = $0 { return m.isUsersOwnWords }
            return false
        }
        var certain = false
        if case .tool(let t) = step { certain = surelyWaits(for: t) }
        return CarriedStep(step: step, messageNext: own && certain)
    }

    var endsWithUserMessage: Bool {
        if case .message(let m)? = entries.last { return m.role == .user }
        return false
    }

    /// The unfinished steps of the running turn that the agent waits for, latest first. Work it left in the background is not
    /// among them: it has thought or written since, or, where an unfinished step may be either, it has gone on to another one.
    /// Claude Code ends the call of whatever it does not wait for, so its unfinished tool calls stay open even after text.
    func openSteps() -> [ChatEntry] {
        guard running else { return [] }
        let endsEveryCall = self.endsEveryCall
        var open: [ChatEntry] = []
        var wentOn = false
        var laterTool = false
        var laterStep = false
        for e in entries.reversed() {
            switch e {
            case .message(let m):
                if m.role == .user {
                    // a turn the bridge runs begins with its own echo: anything else is an old turn, replayed without its end
                    if !m.synthetic { return [] }
                } else if m.hasVisibleContent {
                    wentOn = true
                }
            case .tool(let t) where !t.isStepsTool:
                if t.isUnfinished && (endsEveryCall || (!wentOn && (surelyWaits(for: t) || !laterStep))) { open.append(e) }
                laterTool = true
                laterStep = true
            case .subagent(let s):
                if !wentOn, s.isRunning, !laterTool { open.append(e) }
                laterStep = true
            case .stats:
                return open
            case .notice(let n):
                if n.kind == .promptFailed { return open }
            case .tool, .plan:
                break
            }
            if wentOn && open.isEmpty && !endsEveryCall { return open }
        }
        return open
    }

    /// Claude Code ends the call of whatever it does not wait for (including background commands).
    private var endsEveryCall: Bool { agent == "claude" }

    /// An unfinished call of this tool always holds the agent up. Claude Code ends the call of a command it moves to the
    /// background; the others may leave it unfinished and go on.
    private func surelyWaits(for t: ToolItem) -> Bool { endsEveryCall || t.kind != "execute" }
}

extension DisplayItem {
    /// A group above a message sent into the running turn is not done while it lists one of these open steps.
    func working(at open: Set<UUID>) -> DisplayItem {
        guard case .activity(var g) = self else { return self }
        g.working = g.steps.contains { open.contains($0.id) }
        return .activity(g)
    }
}

extension ActivityGroup {
    /// This live group has nothing in it yet: it shows the step carried over from one of the groups `above`.
    mutating func carry(_ step: CarriedStep?, from above: [DisplayItem]) {
        guard steps.isEmpty, let step else { return }
        carried = step
        for case .activity(let g) in above where g.steps.contains(where: { $0.id == step.step.id }) { carriedGroup = g.id }
    }
}

private extension MessageItem {
    /// Not a "!" command, a "continue", or a project's note to the agent.
    var isUsersOwnWords: Bool {
        role == .user && (project == nil || project?.kind == .reply)
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<bash-input>") && !UserSegment.isContinuation(text)
    }
}
