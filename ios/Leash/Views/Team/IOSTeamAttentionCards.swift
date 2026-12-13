#if os(iOS)
import SwiftUI

// MARK: - Needs You cards

/// A permission prompt (Allow / Deny in place) or a question an agent is stopped on (opened where it is asked).
struct IOSTeamPromptCard: View {
    let prompt: TeamPrompt
    let board: TeamBoard
    /// Opens its thread, or its conversation when it is not in one.
    var open: () -> Void
    var docked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack(alignment: .top, spacing: 10) {
                    AgentIcon(agent: prompt.agent, size: 18)
                        .frame(width: 32, height: 32)
                        .background(Theme.bgSunken, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: board.name(prompt.agent))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        HStack(spacing: 4) {
                            if let t = board.thread(prompt.thread) { Text(verbatim: t.label + " ·") }
                            else if let c = prompt.conversation { Text(verbatim: c + " ·") }
                            TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Waiting \(heldText(prompt.since, now: tl.date))") }
                        }
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 0.98))

            Text(verbatim: prompt.text)
                .font(.subheadline)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(3)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))

            // side by side when they fit, stacked (prominent first) at large text sizes, as PendingCard
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(prominentFirst: false) }
                VStack(spacing: 8) { buttons(prominentFirst: true) }
            }
            .controlSize(.large)
        }
        .padding(14)
        .modifier(IOSTeamAttentionSurface(docked: docked))
    }

    @ViewBuilder private func buttons(prominentFirst: Bool) -> some View {
        if prompt.isPermission {
            if prominentFirst { allow }
            Button { Haptics.impact(.soft); TeamModel.shared.answer(prompt.id, allow: false) } label: {
                Text("Deny").lineLimit(1).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            if !prominentFirst { allow }
        } else {
            Button(action: open) { Text("Open").bold().lineLimit(1).frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
        }
    }

    private var allow: some View {
        Button { Haptics.impact(.medium); TeamModel.shared.answer(prompt.id, allow: true) } label: {
            Text("Allow").bold().lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
    }
}

/// Something waiting for you: a raised card with an attention edge on the board; docked in a thread, a glass tray.
struct IOSTeamAttentionSurface: ViewModifier {
    var docked: Bool
    func body(content: Content) -> some View {
        if docked {
            content.iosTeamDockedTray(border: Theme.attention.opacity(0.45))
        } else {
            content.iosTeamCard(attention: true)
        }
    }
}

/// A remote-folder prompt hoisted out of a List row (IOSTeamHomeView) so List recycling never dismisses its sheet.
struct IOSTeamApprovalFolderRequest: Identifiable, Hashable {
    let threadID: String
    let member: TeamMember
    let overrideTarget: String?
    var id: String { threadID + "|" + member.id }
}

/// A hand-over an agent asked for that waits for you: Approve (to the agent it named), Keep (the agent that asked
/// keeps it and waits for you), or hand it to someone else. The handoff note can be read first. An agent on another
/// computer whose folder is not known yet asks for it in a sheet.
struct IOSTeamApprovalCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var openThread: (() -> Void)? = nil
    var docked = false
    /// When presented inside a List row, the parent hosts the remote-folder sheet so row recycling cannot drop it.
    var requestRemoteFolder: ((IOSTeamApprovalFolderRequest) -> Void)? = nil

    @State private var busy = false
    @State private var error: String?
    @State private var showNote = false
    @State private var folderFor: TeamMember?
    private var team: TeamModel { .shared }

    var body: some View {
        if let a = thread.approval {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    HStack(spacing: 4) {
                        AgentIcon(agent: a.from, size: 18)
                        Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(Theme.attention)
                        AgentIcon(agent: a.to, size: 18)
                    }
                    .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Group {
                            if let openThread {
                                Button(action: openThread) {
                                    Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                }
                                .buttonStyle(.pressable(scale: 0.98))
                            } else {
                                Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).lineLimit(2)
                            }
                        }
                        reason(a)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                if !a.question.isEmpty {
                    Text(verbatim: a.question)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(3)
                }
                if !a.note.isEmpty {
                    DisclosureGroup(isExpanded: $showNote) {
                        ScrollView {
                            MarkdownView(text: a.note)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(maxHeight: 240)
                        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                        .messageMenu(a.note, markdown: true)
                        .transition(Motion.reveal)
                    } label: {
                        Text("Handoff Note").font(.footnote.weight(.medium)).foregroundStyle(Theme.textSecondary)
                    }
                    .tint(Theme.textSecondary)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .transition(Motion.reveal)
                }
                // side by side when they fit, stacked (prominent first) at large text sizes, as PendingCard
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        keepButton
                        approveButton(a)
                        otherMenu(a)
                    }
                    VStack(spacing: 8) {
                        approveButton(a)
                        HStack(spacing: 8) {
                            keepButton
                            otherMenu(a)
                        }
                    }
                }
                .controlSize(.large)
                .disabled(busy)
            }
            .padding(14)
            .modifier(IOSTeamAttentionSurface(docked: docked))
            .animation(Motion.layout, value: error)
            .animation(Motion.disclose, value: showNote)
            .sheet(item: $folderFor) { m in
                IOSTeamRemoteFolderSheet(member: m, confirmTitle: "Approve") { folder in
                    let other = m.id == thread.approval?.to ? nil : m.id
                    try await team.approve(thread.id, to: other, folder: folder)
                }
            }
        }
    }

    private func reason(_ a: TeamApproval) -> Text {
        switch a.reason {
        case .limit: board.autoLimit == 0 ? Text("You approve every automatic hand-over") : Text("\(board.autoLimit) automatic hand-overs in a row")
        case .offline: Text("\(board.name(a.to)) is not running")
        case .folder: Text("First hand-over to \(board.name(a.to))’s computer: Approve asks for the folder there once")
        }
    }

    private var keepButton: some View {
        Button { run { try await team.decline(thread.id) } } label: {
            Text("Keep").lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
    }

    private func approveButton(_ a: TeamApproval) -> some View {
        Button { approve(a.to) } label: {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.small).tint(.white) }
                Text("Approve").bold().lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
    }

    @ViewBuilder private func otherMenu(_ a: TeamApproval) -> some View {
        let others = board.members.filter { $0.id != a.to }
        if !others.isEmpty {
            Menu {
                ForEach(others) { m in
                    Button("Hand to \(m.name) Instead") { approve(m.id) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("More")
        }
    }

    private func approve(_ agent: String) {
        let other = agent == thread.approval?.to ? nil : agent
        run {
            do {
                try await team.approve(thread.id, to: other)
                Haptics.success()
            } catch let e as BridgeError where e.code == BridgeError.needsFolder {
                if let member = board.member(agent) {
                    if let requestRemoteFolder {
                        requestRemoteFolder(IOSTeamApprovalFolderRequest(threadID: thread.id, member: member, overrideTarget: other))
                    } else {
                        folderFor = member
                    }
                }
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription; Haptics.error() }
        }
    }
}

/// A thread whose holder stopped while nobody drives it (it moved on its own, or a schedule started it).
struct IOSTeamStoppedCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let h = thread.holder {
                AgentIcon(agent: h, size: 18)
                    .frame(width: 32, height: 32)
                    .background(Theme.bgSunken, in: .circle)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Text("\(board.name(thread.holder)) stopped and waits for you")
                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("Inspect", action: open)
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .frame(minHeight: 44)
        }
        .padding(12)
        .iosTeamCard(attention: true)
        .onTapGesture(perform: open)
    }
}

/// A thread nobody holds yet: give it to the agent its flow suggests, or pick one.
struct IOSTeamUnassignedCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var open: () -> Void
    var assign: (_ to: String?) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray")
                .font(.body)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 32, height: 32)
                .background(Theme.bgSunken, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Group {
                    if let u = thread.usual { Text("Unassigned · suggested \(board.name(u))") } else { Text("Unassigned") }
                }
                .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Group {
                if let u = thread.usual {
                    Button("Give to \(board.name(u))") { assign(u) }
                } else {
                    Button("Assign") { assign(nil) }
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            .frame(minHeight: 44)
        }
        .padding(12)
        .iosTeamCard(attention: true)
        .onTapGesture(perform: open)
    }
}
// MARK: - Standalone conversation ↔ Team

/// Above a conversation that is one agent's part of a Team thread: the thread, its relay, and Open in Team. Its own
/// view, so a streaming conversation does not re-read the board on every change.
struct IOSChatTeamStrip: View {
    let sessionId: String
    var openThread: ((String) -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = TeamModel.shared.board
        let threadId = model.sessions.first { $0.id == sessionId }?.threadId
        if let openThread, let t = b.thread(forSession: sessionId) ?? threadId.flatMap({ b.thread($0) }) {
            Button { openThread(t.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.3.fill").font(.footnote).foregroundStyle(Theme.accent)
                    Text(verbatim: t.label).font(.footnote.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    IOSTeamRelayChain(thread: t, board: b, compact: true).fixedSize()
                    Spacer(minLength: 4)
                    Text("Open in Team").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.horizontal, 16).padding(.bottom, 4)
            .transition(Motion.banner)
        }
    }
}

/// The conversation menu's "Hand Over to Team…": a standalone conversation becomes a thread handed to another agent.
struct IOSChatTeamMenuItem: View {
    let sessionId: String
    let agent: String
    let title: String
    var escalate: (IOSTeamHandoverMode) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let team = TeamModel.shared
        let b = team.board
        let inThread = b.thread(forSession: sessionId) != nil || model.sessions.first { $0.id == sessionId }?.threadId != nil
        if (model.teamSupported || team.forcesSample) && !inThread && b.members.contains(where: { $0.id != agent }) {
            Divider()
            Button { escalate(.escalate(sessionId: sessionId, fromAgent: agent, title: title, to: nil)) } label: {
                Label("Hand Over to Team…", systemImage: "arrow.triangle.swap")
            }
        }
    }
}
#endif
