import SwiftUI

/// Hosts a standalone ChatView on macOS with two-way Team linkage:
/// - If the conversation already belongs to a Team thread, displays a top context bar linking straight back to the
///   thread in Team (with relay trail and one-click Hand Over).
/// - If it is a standalone conversation, adds a toolbar Hand Over menu to promote it into a Team thread and hand it
///   to another agent without leaving the flow.
struct MacChatHostView: View {
    let sessionId: String
    var openSession: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @State private var escalateTarget: TeamMember?
    @State private var handOverProposal: TeamHandover?
    private var team: TeamModel { .shared }

    private var summary: SessionSummary? {
        model.sessions.first { $0.id == sessionId }
    }

    private var store: ChatStore {
        model.store(for: sessionId)
    }

    private var owningThread: TeamThread? {
        let board = team.board
        if let found = board.thread(forSession: sessionId) { return found }
        if let tid = summary?.threadId { return board.thread(tid) }
        return nil
    }

    private var otherMembers: [TeamMember] {
        let agent = summary?.agent ?? store.agent
        return team.board.members.filter { $0.id != agent }
    }

    var body: some View {
        let board = team.board
        let thread = owningThread
        ChatView(store: store, openSession: openSession)
            .onChange(of: sessionId) { escalateTarget = nil; handOverProposal = nil; MacLinkMenu.sessionId = sessionId }
            .onAppear { MacLinkMenu.sessionId = sessionId }
            .safeAreaBar(edge: .top, spacing: 0) {
                if let t = thread {
                    threadBanner(t, board)
                }
            }
            .toolbar {
                if thread == nil, (model.teamSupported || team.isSample), !otherMembers.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            ForEach(otherMembers) { m in
                                Button {
                                    escalateTarget = m
                                } label: {
                                    Label { Text("Hand Over to \(m.name)…") } icon: { AgentIcon(agent: m.id, size: 14) }
                                }
                            }
                        } label: {
                            Label("Hand Over", systemImage: "arrow.triangle.swap")
                        }
                        .help(Text("Turn this conversation into a Team thread and hand it over to another agent"))
                        .popover(item: $escalateTarget, arrowEdge: .bottom) { target in
                            MacEscalatePopover(
                                sessionId: sessionId,
                                fromAgent: summary?.agent ?? store.agent,
                                fromName: board.name(summary?.agent ?? store.agent),
                                title: store.title ?? summary?.displayTitle ?? String(localized: "Conversation"),
                                to: target
                            ) { newThreadID in
                                escalateTarget = nil
                                navigation.openThread(newThreadID)
                            } cancel: {
                                escalateTarget = nil
                            }
                        }
                    }
                }
            }
    }

    private func threadBanner(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.3.fill")
                .font(.caption2)
                .foregroundStyle(Theme.accent)
            Text(verbatim: t.label)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            TeamRelayChain(thread: t, board: b, compact: true)
                .fixedSize()
            Spacer(minLength: 8)
            if !t.merged && t.handoff == nil && !b.members.filter({ $0.id != t.holder }).isEmpty {
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button("Hand Over to \(m.name)") {
                            handOverProposal = TeamHandover(thread: t.id, to: m.id)
                        }
                    }
                } label: {
                    Text("Hand Over")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .popover(item: $handOverProposal, arrowEdge: .bottom) { h in
                    if let target = b.member(h.to) {
                        TeamHandoverPopover(thread: t, to: target, fromName: t.holder.map { b.name($0) }) { q, folder in
                            try await team.handOver(h.thread, to: h.to, question: q, folder: folder)
                            handOverProposal = nil
                            navigation.openThread(t.id)
                        } cancel: { handOverProposal = nil }
                    }
                }
            }
            Button("Open in Team") {
                navigation.openThread(t.id)
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Theme.bgRaised.opacity(0.88))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Promotes a standalone conversation into a Team thread and hands it over to another agent.
private struct MacEscalatePopover: View {
    let sessionId: String
    let fromAgent: String
    let fromName: String
    let title: String
    let to: TeamMember
    var done: (String) -> Void
    var cancel: () -> Void

    @State private var question = ""
    @State private var folder = ""
    @State private var needsFolder = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentIcon(agent: fromAgent, size: 16)
                Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                AgentIcon(agent: to.id, size: 16)
                Text("Hand “\(title)” to \(to.name)")
                    .font(.headline)
                    .lineLimit(1)
            }
            TextField("What should \(to.name) work on?", text: $question, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
            if needsFolder {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Folder on \(to.name)’s computer", text: $folder)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(go)
                    Text("\(to.name) works on another computer. Name the folder there that has this project; Leash remembers it.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(Motion.reveal)
            }
            Label {
                Text("Creates a Team thread from this conversation. \(fromName) writes a handoff note first, then \(to.name) picks up from it.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "doc.text")
            }
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Hand Over", action: go)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(busy || (needsFolder && folder.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(16)
        .frame(width: 390)
        .animation(Motion.layout, value: needsFolder)
        .onAppear { folder = to.home ?? "" }
    }

    private func go() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let tid = try await TeamModel.shared.promoteAndHandOver(
                    sessionId: sessionId,
                    fromAgent: fromAgent,
                    to: to.id,
                    question: question,
                    folder: needsFolder ? folder.trimmingCharacters(in: .whitespaces) : nil
                )
                done(tid)
            } catch let e as BridgeError where e.code == BridgeError.needsFolder {
                needsFolder = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
