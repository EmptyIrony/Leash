import SwiftUI

// A thread inspector: works side-by-side next to the Team board or expanded to full width.
// - Top header with title, quick actions (restart in fresh conversation, mark done / reopen, expand, close).
// - Visual Baton Bar showing participants in relay order, who holds the baton now, and a direct Hand Over menu.
// - In-place view switcher between the unified multi-agent Timeline and any participant's live ChatView session
//   (so you can inspect tool calls, diffs and live output without ever leaving the Team workspace).
// - Direct composer with an explicit Inline Hand-Over Mode (no hidden To: dropdown or surprise secondary popovers).

struct TeamThreadView: View {
    let threadID: String
    /// True when hosted inside TeamView's split inspector (renders its own compact header instead of overriding window toolbar).
    var isSplitInspector = false

    private enum ContentMode: Hashable {
        case timeline
        case session(agent: String, sessionId: String)
    }

    @State private var draft = ""
    @State private var mode: ContentMode = .timeline
    /// Non-nil when the composer is in explicit Hand-Over Mode.
    @State private var handOverTarget: String?
    @State private var handOverFolder = ""
    @State private var handOverNeedsFolder = false
    @State private var handOverBusy = false
    @State private var handOverError: String?
    @State private var problem: String?
    @State private var restarting = false
    @State private var confirmDone = false
    @State private var position = ScrollPosition(edge: .bottom)
    @FocusState private var composerFocused: Bool

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    private var team: TeamModel { .shared }

    var body: some View {
        let board = team.board
        Group {
            if let t = board.thread(threadID) {
                VStack(spacing: 0) {
                    if isSplitInspector {
                        inspectorTitleRow(t, board)
                    }
                    batonAndModeBar(t, board)
                    Divider()
                    contentBody(t, board)
                }
                .toolbar {
                    if !isSplitInspector {
                        if t.handoff != nil {
                            ToolbarItem(placement: .primaryAction) {
                                Button { act { try await team.cancelHandOver(t.id) } } label: {
                                    Label("Stop Hand-Over", systemImage: "stop.circle")
                                }
                            }
                        }
                        if let holder = t.holder, !t.merged, let m = board.member(holder) {
                            ToolbarItem(placement: .primaryAction) {
                                Button { restarting = true } label: {
                                    Label("Continue in New Conversation", systemImage: "plus.bubble")
                                }
                                .disabled(t.handoff != nil || (t.sessions[holder] == nil && !team.isSample))
                                .help(Text("Continue in a fresh conversation of \(m.name)"))
                                .popover(isPresented: $restarting, arrowEdge: .bottom) {
                                    TeamHandoverPopover(thread: t, to: m, fromName: m.name, fresh: true) { q, _ in
                                        try await team.handOver(t.id, to: holder, question: q, fresh: true)
                                        restarting = false
                                    } cancel: { restarting = false }
                                }
                            }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            if t.merged {
                                Button { act { try await team.reopen(t.id) } } label: {
                                    Label("Reopen", systemImage: "arrow.uturn.backward.circle")
                                }
                                .help(Text("Put the thread back on the board"))
                            } else {
                                Button {
                                    if t.running || t.handoff != nil { confirmDone = true } else { act { try await team.markDone(t.id) } }
                                } label: {
                                    Label("Mark as Done", systemImage: "checkmark.circle")
                                }
                                .help(Text("Mark as Done"))
                            }
                        }
                    }
                }
                .confirmationDialog(Text("\(board.name(t.holder)) is still working on it"), isPresented: $confirmDone) {
                    Button("Mark as Done Anyway") { act { try await team.markDone(t.id) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Its conversation keeps going; the thread only leaves the board. You can reopen it from Done.")
                }
                .alert("Couldn’t Do That", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(verbatim: problem ?? "")
                }
                .onChange(of: t.holder) { _, newHolder in
                    // If user was watching the previous holder's live session and the baton moved, stay coherent
                    if case .session(let a, _) = mode, a != newHolder, let h = newHolder, let sid = t.sessions[h] {
                        mode = .session(agent: h, sessionId: sid)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    if isSplitInspector {
                        HStack {
                            Spacer()
                            Button { navigation.closeThread() } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain)
                                .padding(12)
                        }
                    }
                    Spacer()
                    ContentUnavailableView("Thread Not Found", systemImage: "questionmark.bubble")
                    Spacer()
                }
            }
        }
        .background { if !isSplitInspector { SpaceBackground() } }
        .onAppear { team.appeared() }
        .onDisappear { team.disappeared() }
    }

    // MARK: - Inspector Title Row (single compact line inside native .inspector column)

    private func inspectorTitleRow(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 8) {
            if let ref = t.ref {
                Text(verbatim: ref)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
            }
            Text(verbatim: t.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 6)
            if t.handoff != nil {
                Button("Stop") { act { try await team.cancelHandOver(t.id) } }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.danger)
            }
            Menu {
                if let holder = t.holder, !t.merged, let m = b.member(holder) {
                    Button("Continue in New Conversation", systemImage: "plus.bubble") { restarting = true }
                        .disabled(t.handoff != nil || (t.sessions[holder] == nil && !team.isSample))
                }
                if t.merged {
                    Button("Reopen", systemImage: "arrow.uturn.backward.circle") { act { try await team.reopen(t.id) } }
                } else {
                    Button("Mark as Done", systemImage: "checkmark.circle") {
                        if t.running || t.handoff != nil { confirmDone = true } else { act { try await team.markDone(t.id) } }
                    }
                }
                if case .session(_, let sid) = mode {
                    Divider()
                    Button("Open Standalone Conversation", systemImage: "arrow.up.right.square") {
                        navigation.selection = sid
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .popover(isPresented: $restarting, arrowEdge: .bottom) {
                if let holder = t.holder, let m = b.member(holder) {
                    TeamHandoverPopover(thread: t, to: m, fromName: m.name, fresh: true) { q, _ in
                        try await team.handOver(t.id, to: holder, question: q, fresh: true)
                        restarting = false
                    } cancel: { restarting = false }
                }
            }

            Button { navigation.expandThread = true } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.borderless)
            .help(Text("Expand thread"))

            Button { navigation.closeThread() } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.borderless)
            .help(Text("Close inspector (Esc)"))
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    // MARK: - Unified Baton + Live Session Bar

    private func batonAndModeBar(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let trail = orderedParticipants(t)
        let activeLiveAgent: String? = {
            if case .session(let a, _) = mode { return a }
            if let h = t.holder, t.sessions[h] != nil { return h }
            return t.participants.last { t.sessions[$0] != nil }
        }()
        let activeLiveSid: String? = activeLiveAgent.flatMap { t.sessions[$0] }
        let isViewingSession: Bool = {
            if case .session = mode { return true }
            return false
        }()

        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(trail.enumerated()), id: \.offset) { idx, p in
                        if idx > 0 {
                            Image(systemName: "arrow.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        batonChip(agent: p, thread: t, board: b)
                    }

                    if !t.merged && t.handoff == nil {
                        Menu {
                            ForEach(b.members.filter { $0.id != t.holder }) { m in
                                Button { beginHandOver(to: m.id, thread: t, board: b) } label: {
                                    if t.usual == m.id { Text("\(m.name) (usual)") } else { Text(verbatim: m.name) }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.swap").font(.caption2.weight(.semibold))
                                Text("Hand Over").font(.caption.weight(.medium))
                            }
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Theme.accent.opacity(0.11), in: .capsule)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }

                    if let home = t.borrowedFrom, t.handoff == nil, let m = b.member(home) {
                        Button { beginHandOver(to: home, thread: t, board: b) } label: {
                            Label("Return to \(m.name)", systemImage: "arrow.uturn.backward")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.accent)
                        .transition(Motion.pop)
                    }
                }
            }

            if let agent = activeLiveAgent, let sid = activeLiveSid {
                Button {
                    withAnimation(Motion.quick) {
                        if isViewingSession { mode = .timeline }
                        else { mode = .session(agent: agent, sessionId: sid) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isViewingSession ? "text.bubble" : "terminal")
                            .font(.caption2.weight(.semibold))
                        Text(isViewingSession ? LocalizedStringKey("Timeline") : LocalizedStringKey("Live"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(isViewingSession ? Theme.accent : Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((isViewingSession ? Theme.accent.opacity(0.14) : Theme.bgSunken.opacity(0.8)), in: .capsule)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(Text(isViewingSession ? "Switch back to collaborative timeline" : "Watch \(b.name(agent))’s live session here"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .animation(Motion.layout, value: t.borrowedFrom)
        .animation(Motion.quick, value: t.holder)
    }

    private func orderedParticipants(_ t: TeamThread) -> [String] {
        var list = t.participants.filter { $0 != t.holder }
        if let h = t.holder { list.append(h) }
        return list
    }

    private func batonChip(agent p: String, thread t: TeamThread, board b: TeamBoard) -> some View {
        let holding = p == t.holder
        let writing = isWriting(t, p)
        let sid = t.sessions[p]
        let isViewingLive: Bool = {
            if case .session(let a, _) = mode { return a == p }
            return false
        }()

        return HStack(spacing: 5) {
            AgentIcon(agent: p, size: 15)
            Text(verbatim: b.name(p))
                .font(.caption.weight(holding ? .semibold : .regular))
                .lineLimit(1)
            if writing {
                Text("Writing note…")
                    .font(.caption2)
                    .foregroundStyle(Theme.accent)
                    .shimmer()
            } else if holding {
                Circle()
                    .fill(t.running ? Theme.running : Theme.accent)
                    .frame(width: 6, height: 6)
            } else {
                Text("Paused")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background {
            Capsule().fill(
                isViewingLive ? Theme.accent.opacity(0.20) :
                holding ? (t.running ? Theme.running : Theme.accent).opacity(0.12) :
                Theme.bgSunken.opacity(0.75)
            )
        }
        .overlay {
            Capsule().strokeBorder(
                isViewingLive ? Theme.accent :
                holding ? (t.running ? Theme.running : Theme.accent).opacity(0.45) :
                Theme.hairline
            )
        }
        .opacity(holding || writing || isViewingLive ? 1 : 0.72)
        .contentShape(Capsule())
        .onTapGesture {
            if let sid {
                withAnimation(Motion.quick) {
                    if isViewingLive { mode = .timeline } else { mode = .session(agent: p, sessionId: sid) }
                }
            }
        }
        .help(Text(sid != nil ? "Click to view \(b.name(p))’s live session in place" : "\(b.name(p))"))
        .contextMenu {
            if let sid {
                Button("View Live Session Here", systemImage: "terminal") {
                    withAnimation(Motion.quick) { mode = .session(agent: p, sessionId: sid) }
                }
                Button("Open Standalone Conversation", systemImage: "arrow.up.right.square") {
                    navigation.selection = sid
                }
            }
            if !holding && !t.merged && t.handoff == nil {
                Button("Hand Over to \(b.name(p))", systemImage: "arrow.right.circle") {
                    beginHandOver(to: p, thread: t, board: b)
                }
            }
            let earlier = t.earlier[p] ?? []
            if !earlier.isEmpty {
                Divider()
                ForEach(Array(earlier.enumerated().reversed()), id: \.offset) { i, old in
                    Button("Open Earlier Conversation \(i + 1)") { navigation.selection = old }
                }
            }
        }
    }

    private func isWriting(_ t: TeamThread, _ p: String) -> Bool {
        if case .writing(let from, _)? = t.handoff { return from == p }
        return false
    }

    // MARK: - Content Body (Timeline vs Embedded Live Chat)

    @ViewBuilder private func contentBody(_ t: TeamThread, _ b: TeamBoard) -> some View {
        switch mode {
        case .timeline:
            timelineBody(t, b)
        case .session(_, let sid):
            ChatView(store: model.store(for: sid), openSession: { navigation.selection = $0 }, embedded: true)
                .id(sid)
        }
    }

    private func timelineBody(_ t: TeamThread, _ b: TeamBoard) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(t.entries) { e in
                    entry(e, b)
                        .transition(Motion.sent)
                }
                if case .writing(let from, _)? = t.handoff {
                    HStack(spacing: 8) {
                        AgentIcon(agent: from, size: 16)
                        Text("\(b.name(from)) is writing the handoff note…")
                            .font(.callout)
                            .foregroundStyle(Theme.textSecondary)
                            .shimmer()
                    }
                    .transition(Motion.reveal)
                } else if t.running, let holder = t.holder {
                    TeamWorkingRow(agent: holder, name: b.name(holder), sessionID: t.sessions[holder]) {
                        if let sid = t.sessions[holder] {
                            withAnimation(Motion.quick) { mode = .session(agent: holder, sessionId: sid) }
                        }
                    }
                    .transition(Motion.reveal)
                }
            }
            .frame(maxWidth: Theme.readingWidth, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if t.approval != nil {
                    TeamApprovalCard(thread: t, board: b)
                        .transition(Motion.tray)
                }
                ForEach(b.prompts.filter { $0.thread == t.id }) { p in
                    TeamPromptCard(prompt: p, board: b)
                        .transition(Motion.tray)
                }
                if !t.merged {
                    composerArea(t, b)
                }
            }
            .frame(maxWidth: Theme.readingWidth)
            .padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 4)
            .animation(Motion.layout, value: b.prompts.count)
            .animation(Motion.layout, value: t.approval)
            .animation(Motion.layout, value: handOverTarget)
        }
        .onChange(of: t.entries.count) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
        .onChange(of: t.running) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
    }

    // MARK: - Timeline Entries

    @ViewBuilder private func entry(_ e: TeamEntry, _ b: TeamBoard) -> some View {
        switch e.kind {
        case .you(let text):
            HStack {
                Spacer(minLength: 48)
                Text(verbatim: text)
                    .font(.system(size: Theme.readingSize))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
            }
        case .agent(let who, let text, let work, let note):
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    AgentIcon(agent: who, size: 16)
                    Text(verbatim: b.name(who)).font(.callout.weight(.semibold))
                    if note {
                        Label("Handoff note", systemImage: "doc.text")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.12), in: .capsule)
                    }
                    Text(e.at, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(Theme.textTertiary)
                }
                MarkdownView(text: text)
                    .textSelection(.enabled)
                    .padding(note ? 10 : 0)
                    .background {
                        if note {
                            RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                                .fill(Theme.bgRaised)
                                .overlay {
                                    RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                                        .strokeBorder(Theme.accent.opacity(0.3))
                                }
                        }
                    }
                    .padding(.leading, 22)
                if let work {
                    Label(work, systemImage: "wrench.and.screwdriver")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.leading, 22)
                }
            }
        case .handoff(let from, let to, let question):
            divider {
                if from == nil { Text("You gave it to \(b.name(to))") }
                else if question.isEmpty { Text("You handed it to \(b.name(to))") }
                else { Text("You handed it to \(b.name(to)): \(question)") }
            }
        case .passed(let from, let to, let question):
            divider {
                if from == to { Text("\(b.name(from)) moved it to a new conversation of its own") }
                else if question.isEmpty { Text("\(b.name(from)) handed it to \(b.name(to))") }
                else { Text("\(b.name(from)) handed it to \(b.name(to)): \(question)") }
            }
        case .restart(let who, let question):
            divider {
                if question.isEmpty { Text("You moved it to a new conversation of \(b.name(who))") }
                else { Text("You moved it to a new conversation of \(b.name(who)): \(question)") }
            }
        case .round(let n, let text):
            divider { Text("Round \(n) · \(text)") }
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Theme.danger)
        case .event(let who, let text):
            HStack(spacing: 6) {
                if let who { AgentIcon(agent: who, size: 12) } else { Image(systemName: "person.fill").font(.caption2) }
                Text(verbatim: text)
                Text(e.at, format: .dateTime.hour().minute()).foregroundStyle(Theme.textTertiary)
            }
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
        }
    }

    /// A full-width hairline carrying a sentence.
    private func divider<Content: View>(@ViewBuilder _ label: () -> Content) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            label()
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .layoutPriority(1)
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Composer & Inline Hand-Over Bar

    @ViewBuilder private func composerArea(_ t: TeamThread, _ b: TeamBoard) -> some View {
        VStack(spacing: 6) {
            if let to = handOverTarget, let targetMember = b.member(to) {
                inlineHandOverBanner(t, b, target: targetMember)
                    .transition(Motion.tray)
            }
            composerBar(t, b)
        }
    }

    private func inlineHandOverBanner(_ t: TeamThread, _ b: TeamBoard, target: TeamMember) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let holder = t.holder {
                    AgentIcon(agent: holder, size: 14)
                    Text(verbatim: b.name(holder)).font(.caption.weight(.medium))
                    Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                }
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button {
                            handOverTarget = m.id
                            handOverNeedsFolder = false
                            handOverFolder = m.home ?? ""
                            handOverError = nil
                        } label: {
                            Text(verbatim: m.name)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        AgentIcon(agent: target.id, size: 14)
                        Text(verbatim: target.name).font(.caption.weight(.semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.16), in: .capsule)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Spacer(minLength: 4)
                Button { cancelHandOverMode() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
            }

            if let holder = t.holder {
                Text("\(b.name(holder)) writes a handoff note first, pauses its conversation, and passes the baton to \(target.name).")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text("Assigns this thread directly to \(target.name).")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }

            if handOverNeedsFolder {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("Folder on \(target.name)’s computer", text: $handOverFolder)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Text("\(target.name) works on another computer. Name the project folder there once; Leash remembers it.")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            if let err = handOverError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.danger)
            }
        }
        .padding(10)
        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .strokeBorder(Theme.accent.opacity(0.35))
        }
    }

    private func composerBar(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let isHandOver = handOverTarget != nil
        let targetID = handOverTarget ?? t.holder ?? t.usual ?? b.members.first?.id ?? ""
        let targetName = b.name(targetID)
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderMissing = isHandOver && handOverNeedsFolder && handOverFolder.trimmingCharacters(in: .whitespaces).isEmpty
        let canSubmit = !targetID.isEmpty && t.handoff == nil && !handOverBusy && !folderMissing && (isHandOver || !trimmed.isEmpty)

        return HStack(alignment: .bottom, spacing: 8) {
            if !isHandOver {
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button { beginHandOver(to: m.id, thread: t, board: b) } label: {
                            if t.usual == m.id { Text("Hand over to \(m.name) (usual)") } else { Text("Hand over to \(m.name)") }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.triangle.swap")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(Theme.bgSunken.opacity(0.8), in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(t.handoff != nil)
                .help(Text("Hand over this thread to another agent"))
            }

            TextField(
                "Message",
                text: $draft,
                prompt: isHandOver
                    ? Text("Instruction for \(targetName) (optional)")
                    : Text("Message \(targetName)"),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.system(size: Theme.readingSize))
            .lineLimit(1...5)
            .padding(.bottom, 4)
            .focused($composerFocused)
            // Return sends, Shift- or Option-Return starts a new line. A thread's message is text only: no pasted files
            .onSubmit { submit(t, target: targetID, isHandOver: isHandOver) }
            .composerKeys(focused: composerFocused, pastes: false) { _ in }

            Button { submit(t, target: targetID, isHandOver: isHandOver) } label: {
                if handOverBusy {
                    ProgressView().controlSize(.small).frame(width: 18, height: 18)
                } else if isHandOver {
                    HStack(spacing: 4) {
                        Text("Hand Over").font(.caption.weight(.semibold))
                        Image(systemName: "arrow.right").font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 4)
                } else {
                    Image(systemName: "arrow.up").fontWeight(.semibold).frame(width: 18, height: 18)
                }
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(isHandOver ? .capsule : .circle)
            .disabled(!canSubmit)
            .accessibilityLabel(isHandOver ? Text("Hand Over") : Text("Send"))
        }
        .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
    }

    private func beginHandOver(to agent: String, thread t: TeamThread, board b: TeamBoard) {
        withAnimation(Motion.layout) {
            mode = .timeline
            handOverTarget = agent
            handOverNeedsFolder = false
            handOverError = nil
            handOverFolder = b.member(agent)?.home ?? ""
            if draft.isEmpty, let ask = t.ask { draft = ask }
        }
    }

    private func cancelHandOverMode() {
        withAnimation(Motion.layout) {
            handOverTarget = nil
            handOverNeedsFolder = false
            handOverError = nil
        }
    }

    private func submit(_ t: TeamThread, target: String, isHandOver: Bool) {
        guard !target.isEmpty, t.handoff == nil, !handOverBusy else { return }
        if isHandOver || target != t.holder {
            let q = draft
            let folder = handOverNeedsFolder ? handOverFolder.trimmingCharacters(in: .whitespaces) : nil
            handOverBusy = true
            handOverError = nil
            Task {
                defer { handOverBusy = false }
                do {
                    try await team.handOver(t.id, to: target, question: q, folder: folder)
                    draft = ""
                    cancelHandOverMode()
                } catch let e as BridgeError where e.code == BridgeError.needsFolder {
                    withAnimation(Motion.layout) { handOverNeedsFolder = true }
                } catch {
                    handOverError = error.localizedDescription
                }
            }
            return
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        Task {
            do { try await team.send(text, in: t.id) }
            catch { draft = text; problem = error.localizedDescription }
        }
    }

    /// Runs an action on the bridge; a refusal is said in an alert.
    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}

// The thread's timeline gets the holder's words only when its turn ends, so while it works this row says so: for how
// long, and what it is doing right now, read from its conversation's live steps. Clicking it switches to the in-place
// Live Session view instead of jumping away from Team.
private struct TeamWorkingRow: View {
    let agent: String
    let name: String
    let sessionID: String?
    var openLive: () -> Void

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(Self.liveLine)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt
        Button(action: openLive) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    AgentIcon(agent: agent, size: 16)
                    Text("\(name) is working…")
                        .font(.callout.weight(.semibold))
                        .shimmer()
                    if let started {
                        Text(started, style: .timer)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if sessionID != nil {
                        Spacer(minLength: 4)
                        Text("Inspect Live →")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Theme.accent)
                    }
                }
                if let live {
                    Text(verbatim: live)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 22)
                        .contentTransition(.opacity)
                        .animation(Motion.quick, value: live)
                }
            }
            .padding(10)
            .background(Theme.bgRaised.opacity(0.8), in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.running.opacity(0.3)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sessionID == nil)
        .help(Text("Watch \(name)’s live session inside this inspector"))
        .task(id: sessionID) {
            if let f = followed { model.unwatch(f); followed = nil }
            guard let sid = sessionID else { return }
            let s = model.store(for: sid)
            if !s.attached, s.entries.isEmpty, !model.sessions.contains(where: { $0.id == sid }) { s.agent = agent }
            followed = s
            model.watch(s)
            if !s.attached { await model.attach(s) }
        }
        .onDisappear {
            if let f = followed { model.unwatch(f); followed = nil }
        }
    }

    /// The current action of the turn still going, or the last thing it said along the way.
    private static func liveLine(_ s: ChatStore) -> String? {
        guard s.running else { return nil }
        for item in s.displayItems().reversed() {
            switch item {
            case .segment(let seg):
                if let line = seg.liveLine { return line }
            case .answer(let m):
                let line = m.text.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let line { return String(line).trimmingCharacters(in: .whitespaces) }
            case .user:
                return nil
            default:
                continue
            }
        }
        return nil
    }
}
