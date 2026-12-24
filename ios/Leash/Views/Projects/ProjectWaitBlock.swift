import SwiftUI

/// Why a task waits, since when, and the answer: on its card, and unclipped on its page (there a request shows everything
/// it asks for, with all its options).
struct ProjectWaitBlock: View {
    enum Place { case card, page }

    let project: Project
    let task: ProjectTask
    let request: PendingRequest?
    var place: Place = .card
    /// The card's reply field is open.
    var replying = false
    /// Card: opens (or closes) the reply field. Page: puts the cursor in the dock.
    let reply: () -> Void

    @Environment(\.projectRouter) private var router
    private var projects: ProjectsModel { .shared }

    private var reason: ProjectWaitReason { task.wait?.reason ?? .decision }
    private var commands: ProjectTaskCommands { ProjectTaskCommands(project: project, task: task) }
    /// The request's own body answers through the bridge, which a sample has not.
    private var embedsRequest: PendingRequest? { place == .page && !projects.isSample ? request : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: ProjectTaskMetrics.spacing) {
            if let r = embedsRequest {
                ProjectWaitRequest(request: r, agent: task.agent, sessionId: task.sessionId)
                    .id(r.key)
                since
            } else {
                words
                since
                buttons
                    .disabled(projects.isStale || commands.isBusy || commands.isLocked)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.quick, value: request?.key)
    }

    // MARK: words

    /// The agent's or the coordinator's.
    private var quoted: String? {
        if let request { return request.toolTitle }
        return task.wait?.detail.flatMap { $0.isEmpty ? nil : $0 }
    }

    @ViewBuilder private var words: some View {
        if let quoted {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if reason == .failed {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).imageScale(.small).accessibilityHidden(true)
                }
                Text(verbatim: quoted)
                    .font(reason == .permission ? Theme.mono : ProjectTaskFont.text)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(place == .card ? 3 : nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .projectSelectable(place == .page)
            }
            .projectSunkenBox()
        } else if let note {
            note
                .font(ProjectTaskFont.text)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The app's, when nobody said why.
    private var note: Text? {
        switch reason {
        case .agentDown: Text("\(projects.agentLabel(task.agent)) is not running.")
        case .stopped: Text("Its turn was stopped before it finished.")
        case .permission, .question, .decision, .failed: nil
        }
    }

    private var since: some View {
        HStack(spacing: 8) {
            ProjectWaitingSince(since: Date(ms: task.wait?.at ?? task.statusAt))
            Spacer(minLength: 4)
            if place == .card, reason != .question {
                Button { router.openTask(project.id, task.id) } label: {
                    HStack(spacing: 2) {
                        if reason == .permission { Text("Details") } else { Text("Open Task") }
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                    .font(ProjectTaskFont.meta.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .projectHitArea()
                }
                .buttonStyle(.pressable)
            }
        }
    }

    // MARK: buttons

    @ViewBuilder private var buttons: some View {
        switch reason {
        case .permission, .question:
            if let request {
                if request.isPermission { ProjectPermissionButtons(request: request) } else { questionButtons(request) }
            } else if !projects.isStale {
                ProjectAnsweredElsewhere()
            }
        case .decision:
            // on a card the field is there already
            if place == .page { ProjectTaskButtons { } primary: { replyButton } }
        case .failed:
            ProjectTaskButtons { handOffButton } primary: { replyButton }
        case .agentDown:
            ProjectTaskButtons { handOffButton } primary: { restartButton }
        case .stopped:
            ProjectTaskButtons {
                Button { commands.finish() } label: { Text("Mark as Done").lineLimit(1).trayButtonWidth() }.buttonStyle(.glass)
            } primary: { replyButton }
        }
    }

    private func questionButtons(_ r: PendingRequest) -> some View {
        ProjectTaskButtons {
            if place == .card {
                Button { router.openTask(project.id, task.id) } label: { Text("Open Task").lineLimit(1).trayButtonWidth() }.buttonStyle(.glass)
            }
        } primary: {
            Button {
                // a link to open and confirm has no form: its page shows it
                if ElicitationSpec(r).url != nil { router.openTask(project.id, task.id) } else { ProjectTaskPresenter.shared.show(.question(r)) }
            } label: { Text("Answer").bold().lineLimit(1).trayButtonWidth() }
                .buttonStyle(.glassProminent)
        }
    }

    @ViewBuilder private var replyButton: some View {
        // the open field sends; the button only closes it then
        if replying {
            Button(action: reply) { Text("Cancel").lineLimit(1).trayButtonWidth() }.buttonStyle(.glass)
        } else {
            Button(action: reply) { Text("Reply").bold().lineLimit(1).trayButtonWidth() }.buttonStyle(.glassProminent)
        }
    }

    private var handOffButton: some View {
        Button { commands.handOff() } label: { Text("Hand to Another Agent…").lineLimit(1).trayButtonWidth() }.buttonStyle(.glass)
    }

    private var restartButton: some View {
        let starting = commands.isBusy || projects.app.agent(task.agent)?.state == "starting"
        return Button { commands.restartAgent() } label: {
            HStack(spacing: 6) {
                if starting { ActivitySpinner(size: 14, color: .white) }
                if starting { Text("Starting…").bold() } else { Text("Restart Agent").bold() }
            }
            .lineLimit(1)
            .trayButtonWidth()
        }
        .buttonStyle(.glassProminent)
        .disabled(starting)
    }
}

/// Allow (once) and Deny.
struct ProjectPermissionButtons: View {
    let request: PendingRequest
    private var projects: ProjectsModel { .shared }

    var body: some View {
        ProjectTaskButtons {
            Button { projects.answer(request, allow: false) } label: { Text("Deny").lineLimit(1).trayButtonWidth() }
                .buttonStyle(.glass)
        } primary: {
            Button { projects.answer(request, allow: true) } label: { Text("Allow").bold().lineLimit(1).trayButtonWidth() }
                .buttonStyle(.glassProminent)
        }
        .disabled(projects.isStale)
    }
}

/// "Waiting 4m".
struct ProjectWaitingSince: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Waiting \(heldText(since, now: tl.date))") }
            .font(ProjectTaskFont.meta)
            .foregroundStyle(Theme.textSecondary)
            .monospacedDigit()
            .lineLimit(1)
    }
}

/// The request is gone and the task still waits: for a moment after answering it here, longer when another device or the
/// computer answered.
private struct ProjectAnsweredElsewhere: View {
    @State private var late = false

    var body: some View {
        Group {
            if late {
                Label("Answered elsewhere", systemImage: "checkmark").foregroundStyle(Theme.textSecondary)
            } else {
                ActivitySpinner(size: 14)
            }
        }
        .font(ProjectTaskFont.detail)
        .frame(minHeight: ProjectTaskMetrics.target)
        .task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation(Motion.quick) { late = true } }
        }
    }
}

/// Everything a request asks for, answered in place: the docked trays' own bodies, without their glass.
private struct ProjectWaitRequest: View {
    let request: PendingRequest
    let agent: String
    let sessionId: String?
    @Environment(\.projectRouter) private var router

    private var tool: ToolItem {
        let call = request.params["toolCall"] ?? .null
        let t = ToolItem(toolCallId: call["toolCallId"]?.string ?? "?")
        t.apply(call)
        return t
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let a = request.subagent { SubagentAttribution(agent: a, rootSessionId: nil) }
            if request.isPermission {
                let t = tool
                Text(verbatim: t.title)
                    .font(TrayStyle.titleFont)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ApprovalRequestBody(request: request, tool: t, openFile: { router.openFile($0, agent, sessionId) })
            } else {
                question
            }
        }
        .environment(\.embedAgent, agent)
        .environment(\.transcriptSession, sessionId)
    }

    @ViewBuilder private var question: some View {
        #if os(macOS)
        MacQuestionRequestBody(request: request, index: 1, total: 1)
        #else
        QuestionRequestBody(request: request)
        #endif
    }
}

extension View {
    @ViewBuilder func projectSelectable(_ on: Bool) -> some View {
        if on { textSelection(.enabled) } else { textSelection(.disabled) }
    }
}
