import SwiftUI

/// A hand-over an agent asked for that waits for you: let it go ahead, give it to another agent instead, or keep it
/// with the agent that asked (which then waits for you). Its handoff note can be read before you decide.
struct TeamApprovalCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var openThread: (() -> Void)? = nil
    /// Docked above a thread's composer: floating glass like the other trays there.
    var docked = false

    @State private var busy = false
    @State private var error: String?
    @State private var showNote = false
    /// The agent whose folder the bridge asked for (it works on another computer).
    @State private var folderFor: String?
    @State private var folder = ""
    private var team: TeamModel { .shared }

    var body: some View {
        if let a = thread.approval {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        AgentIcon(agent: a.from, size: 18)
                        Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(Theme.attention)
                        AgentIcon(agent: a.to, size: 18)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Group {
                            if let openThread {
                                Button(action: openThread) {
                                    Text("\(board.name(a.from)) → \(board.name(a.to)) · \(thread.label)")
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(2)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text("\(board.name(a.from)) → \(board.name(a.to)) · \(thread.label)")
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(2)
                            }
                        }
                        reason(a)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    if busy { ProgressView().controlSize(.small) }
                    Button("Keep") { run { try await team.decline(thread.id) } }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(busy)
                        .help(Text("\(board.name(a.from)) keeps it and waits for you"))
                    let alternatives = board.members.filter { $0.id != a.to }
                    // Avoid `Menu(..., primaryAction:)` with `.glassProminent` here: SwiftUI bridges it to
                    // `AppKitSegmentedControlAdaptor` (`NSSegmentedControl`), whose Auto Layout content-size
                    // constraints can enter a fatal `NSDisplayCycle` feedback loop inside scrollable SwiftUI views.
                    HStack(spacing: 4) {
                        Button("Approve") { approve(a.to) }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                            .disabled(busy)
                        if !alternatives.isEmpty {
                            Menu {
                                ForEach(alternatives) { m in
                                    Button("Hand to \(m.name) Instead") { approve(m.id) }
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .frame(width: 14, height: 14)
                            }
                            .menuStyle(.button)
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .menuIndicator(.hidden)
                            .disabled(busy)
                            .help(Text("Hand to another agent instead"))
                            .accessibilityLabel(Text("Hand to another agent instead"))
                        }
                    }
                    .fixedSize()
                    .popover(isPresented: Binding(get: { folderFor != nil }, set: { if !$0 { folderFor = nil } }), arrowEdge: .bottom) {
                        if let agent = folderFor { folderPrompt(agent) }
                    }
                }
                if !a.question.isEmpty {
                    Text(verbatim: a.question)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
                DisclosureGroup("Handoff Note", isExpanded: $showNote) {
                    MarkdownView(text: a.note)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.system(size: 12))
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                        .transition(Motion.reveal)
                }
            }
            .teamAttentionCard(docked: docked)
            .animation(Motion.layout, value: error)
        }
    }

    private func reason(_ a: TeamApproval) -> Text {
        switch a.reason {
        case .limit: board.autoLimit == 0 ? Text("You approve every automatic hand-over") : Text("\(board.autoLimit) automatic hand-overs in a row")
        case .offline: Text("\(board.name(a.to)) is not running")
        case .folder: Text("First hand-over to \(board.name(a.to))’s computer: Approve asks for the folder there once")
        }
    }

    /// Asks for the folder on the other computer, like a hand-over of yours does.
    private func folderPrompt(_ agent: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Folder on \(board.name(agent))’s computer", text: $folder)
                .textFieldStyle(.roundedBorder)
                .onSubmit { approve(agent) }
            Text("\(board.name(agent)) works on another computer. Name the folder there that has this project; Leash remembers it.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { folderFor = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Approve") { approve(agent) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(busy || folder.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func approve(_ agent: String) {
        let named = folderFor == agent ? folder.trimmingCharacters(in: .whitespaces) : nil
        let other = agent == thread.approval?.to ? nil : agent
        run {
            do {
                try await team.approve(thread.id, to: other, folder: named)
                folderFor = nil
            } catch let e as BridgeError where e.code == BridgeError.needsFolder {
                if folderFor != agent { folder = board.member(agent)?.home ?? "" }
                folderFor = agent
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

/// A permission prompt an agent is stopped on, answerable in place.
struct TeamPromptCard: View {
    let prompt: TeamPrompt
    let board: TeamBoard
    var openThread: (() -> Void)? = nil
    /// Docked above a thread's composer: floating glass like the other trays there.
    var docked = false
    @Environment(MacNavigation.self) private var navigation

    var body: some View {
        HStack(spacing: 10) {
            AgentIcon(agent: prompt.agent, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: board.name(prompt.agent) + " " + prompt.text).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                HStack(spacing: 4) {
                    if let t = board.thread(prompt.thread) { Text(verbatim: t.label + " ·") }
                    else if let c = prompt.conversation { Text(verbatim: c + " ·") }
                    TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Waiting \(heldText(prompt.since, now: tl.date))") }
                }
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let openThread { openThread() }
                else if let sid = prompt.sessionId { navigation.selection = sid }
            }
            Spacer(minLength: 6)
            if prompt.isPermission {
                Button("Deny") { TeamModel.shared.answer(prompt.id, allow: false) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                Button("Allow") { TeamModel.shared.answer(prompt.id, allow: true) }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
            } else if let sid = prompt.sessionId {
                Button("Open") { navigation.selection = sid }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
            }
        }
        .teamAttentionCard(docked: docked)
    }
}

private extension View {
    /// Something waiting for you: a crisp card on the board's Needs You rail; docked in a thread, a glass tray.
    @ViewBuilder func teamAttentionCard(docked: Bool) -> some View {
        if docked {
            padding(12).macDockedCard(border: Theme.attention.opacity(0.45))
        } else {
            padding(10)
                .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.attention.opacity(0.5)) }
        }
    }
}

/// Confirms a hand-over: who gets it, what it should work on, and that the one holding it writes a note first. When
/// the agent works on another computer the bridge may not know the folder there yet: then it asks for one.
struct TeamHandoverPopover: View {
    let thread: TeamThread
    let to: TeamMember
    /// Who holds it now (nil: nobody, so it is simply given out).
    let fromName: String?
    /// What it should work on, to start with (the thread's open question otherwise).
    var initialQuestion: String? = nil
    /// A new conversation even if "to" has one; to the holder itself: start over with a clean context.
    var fresh = false
    var confirm: (String, String?) async throws -> Void
    var cancel: () -> Void

    /// The holder starting over in a new conversation of its own.
    private var restart: Bool { fresh && thread.holder == to.id }

    @State private var question = ""
    @State private var folder = ""
    @State private var needsFolder = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentIcon(agent: to.id, size: 18)
                if restart { Text("Continue \(thread.label) in a new conversation of \(to.name)") }
                else if fromName == nil { Text("Give \(thread.label) to \(to.name)") } else { Text("Hand \(thread.label) to \(to.name)") }
            }
            .font(.headline)
            TextField("What should it work on?", text: $question, axis: .vertical)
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
            if restart {
                Label {
                    Text("\(to.name) writes a handoff note first, then a new conversation of it carries on from the note. The old conversation stays as it is.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "doc.text")
                }
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            } else if let fromName {
                Label {
                    Text("\(fromName) writes a handoff note first. Its conversation pauses; nothing is lost.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "doc.text")
                }
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(Motion.reveal)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(restart ? LocalizedStringKey("Continue") : fromName == nil ? LocalizedStringKey("Start") : LocalizedStringKey("Hand Over"), action: go)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(busy || (needsFolder && folder.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(16)
        .frame(width: 380)
        .animation(Motion.layout, value: needsFolder)
        .animation(Motion.layout, value: error)
        .onAppear {
            question = initialQuestion ?? thread.ask ?? ""
            folder = to.home ?? ""
        }
    }

    private func go() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await confirm(question, needsFolder ? folder.trimmingCharacters(in: .whitespaces) : nil) }
            catch let e as BridgeError where e.code == BridgeError.needsFolder { needsFolder = true }
            catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Sidebar

/// The sidebar's Team Command Center row. Active Threads live in their own Section in SessionListView so List owns
/// each Section directly (preventing macOS NSOutlineView multi-section overlap glitches).
/// The sidebar's Team entry (the selection and hover are the sidebar row's): how many threads are working, or a
/// count pill for what waits on you.
struct TeamSidebarRow: View {
    private var team: TeamModel { .shared }

    var body: some View {
        let board = team.board
        let runningCount = board.open.filter(\.running).count

        HStack(spacing: 8) {
            Image(systemName: "person.3")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 18)
            Text("Team")
                .font(Theme.MacFont.sidebarTitle)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if team.isSample {
                Text("Sample")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.bgSunken, in: .capsule)
            }
            Spacer(minLength: 4)
            if board.needsYouCount > 0 {
                Text(board.needsYouCount, format: .number)
                    .font(Theme.MacFont.sidebarMeta.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.attention)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.attention.opacity(0.14), in: .capsule)
                    .accessibilityLabel(Text("\(board.needsYouCount) need you"))
            } else if runningCount > 0 {
                HStack(spacing: 4) {
                    ActivitySpinner(size: 11, color: Theme.running)
                    Text("\(runningCount)")
                        .font(Theme.MacFont.sidebarMeta.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .frame(minHeight: 22)
    }
}

struct SidebarThreadRow: View {
    let thread: TeamThread
    let board: TeamBoard
    var selected = false

    var body: some View {
        HStack(spacing: 7) {
            if let h = thread.holder {
                AgentIcon(agent: h, size: 14)
            } else {
                Image(systemName: "tray")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 14)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: thread.label)
                    .font(selected ? Theme.MacFont.sidebarTitle.weight(.semibold) : Theme.MacFont.sidebarTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if case .writing(let from, _)? = thread.handoff {
                        Text("Handing off from \(board.name(from))…")
                    } else if let a = thread.approval {
                        Text("Approve → \(board.name(a.to))")
                    } else if let h = thread.holder {
                        Text(verbatim: board.name(h))
                        if thread.participants.count > 1 {
                            Text("· \(thread.participants.count) agents")
                        }
                    } else {
                        Text("Unassigned")
                    }
                }
                .font(Theme.MacFont.sidebarMeta)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            statusDot
                .frame(width: 14, height: 14)
        }
    }

    @ViewBuilder private var statusDot: some View {
        if thread.approval != nil || thread.waiting || board.prompts.contains(where: { $0.thread == thread.id }) {
            Circle()
                .fill(Theme.attention)
                .frame(width: 7, height: 7)
        } else if thread.running || thread.handoff != nil {
            ActivitySpinner(size: 12, color: Theme.running)
        }
    }
}
