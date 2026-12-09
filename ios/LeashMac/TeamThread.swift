import SwiftUI

// A thread inspector: works side-by-side next to the Team board or expanded to full width.
// - Top header with title, quick actions (restart in fresh conversation, mark done / reopen, expand, close).
// - Visual Baton Bar showing participants in relay order, who holds the baton now, and a direct Hand Over menu.
// - In-place view switcher between the unified multi-agent Timeline and any participant's live ChatView session
//   (so you can inspect tool calls, diffs and live output without ever leaving the Team workspace).
// - Direct composer with an explicit Inline Hand-Over Mode (no hidden To: dropdown or surprise secondary popovers).

struct TeamThreadView: View {
    let threadID: String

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
    /// The AppKit timeline (MacTranscriptList), shared switch with ChatView; false: the SwiftUI ScrollView one.
    @AppStorage("macNativeTranscript") private var macNativeTranscript = true
    @State private var timelinePinned = true
    @State private var timelineTick = 0
    @FocusState private var composerFocused: Bool

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    private var team: TeamModel { .shared }

    var body: some View {
        let board = team.board
        Group {
            if let t = board.thread(threadID) {
                VStack(spacing: 0) {
                    batonAndModeBar(t, board)
                    Divider()
                    contentBody(t, board)
                }
                .toolbar {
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
                ContentUnavailableView("Thread Not Found", systemImage: "questionmark.bubble")
            }
        }
        .onAppear { team.appeared() }
        .onDisappear { team.disappeared() }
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
                                    Text(verbatim: handOverOptionLabel(m, thread: t, board: b))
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

    private func handOverOptionLabel(_ m: TeamMember, thread t: TeamThread, board b: TeamBoard) -> String {
        var tags: [String] = []
        if t.usual == m.id { tags.append(String(localized: "usual")) }
        switch b.presence(of: m.id) {
        case .working: tags.append(String(localized: "Working"))
        case .idle, .nextRun: tags.append(String(localized: "Idle"))
        case .waitingForYou: tags.append(String(localized: "Waiting"))
        case .offline: tags.append(String(localized: "Offline"))
        }
        return tags.isEmpty ? m.name : "\(m.name) · " + tags.joined(separator: " · ")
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

        let aura = AgentAura.color(for: p)
        return HStack(spacing: 5) {
            AgentIcon(agent: p, size: 15)
            Text(verbatim: b.name(p))
                .font(.caption.weight(holding ? .semibold : .regular))
                .lineLimit(1)
            if writing {
                Text("Writing note…")
                    .font(.caption2)
                    .foregroundStyle(aura)
                    .shimmer()
            } else if holding {
                Circle()
                    .fill(t.running ? Theme.running : aura)
                    .frame(width: 6, height: 6)
            } else {
                Text("Paused")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background {
            Capsule().fill(
                isViewingLive ? aura.opacity(0.22) :
                holding ? aura.opacity(0.14) :
                Theme.bgSunken.opacity(0.75)
            )
        }
        .overlay {
            Capsule().strokeBorder(
                isViewingLive ? aura :
                holding ? aura.opacity(0.55) :
                Theme.hairline,
                lineWidth: (holding || isViewingLive) ? 1.25 : 1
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
        timelineScroll(t, b)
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
    }

    @ViewBuilder private func timelineScroll(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if macNativeTranscript { nativeTimeline(t, b) } else { swiftUITimeline(t, b) }
    }

    /// One row of the timeline: an entry, or the trailing "writing the handoff note" / working line.
    private enum TimelineRow: Identifiable {
        case entry(TeamEntry)
        case writing(String)
        case working(String)

        var id: AnyHashable {
            switch self {
            case .entry(let e): return AnyHashable(e.id)
            case .writing: return AnyHashable("timeline.writing")
            case .working: return AnyHashable("timeline.working")
            }
        }
    }

    private func timelineRows(_ t: TeamThread) -> [TimelineRow] {
        var rows = t.entries.map(TimelineRow.entry)
        if case .writing(let from, _)? = t.handoff {
            rows.append(.writing(from))
        } else if t.running, let holder = t.holder {
            rows.append(.working(holder))
        }
        return rows
    }

    @ViewBuilder private func timelineRow(_ row: TimelineRow, _ t: TeamThread, _ b: TeamBoard) -> some View {
        switch row {
        case .entry(let e): entry(e, b)
        case .writing(let from): writingRow(from, b)
        case .working(let holder): workingRow(holder, t, b)
        }
    }

    private func writingRow(_ from: String, _ b: TeamBoard) -> some View {
        HStack(spacing: 8) {
            AgentIcon(agent: from, size: 16)
            Text("\(b.name(from)) is writing the handoff note…")
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .shimmer()
        }
    }

    private func workingRow(_ holder: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
        TeamWorkingRow(agent: holder, name: b.name(holder), sessionID: t.sessions[holder]) {
            if let sid = t.sessions[holder] {
                withAnimation(Motion.quick) { mode = .session(agent: holder, sessionId: sid) }
            }
        }
    }

    /// The timeline on the AppKit transcript list (MacTranscriptList), like a conversation: rows measured before they
    /// are placed, the end followed by one continuous glide while the reader is there.
    private func nativeTimeline(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let rows = timelineRows(t)
        return GeometryReader { geo in
            MacTranscriptList(
                ids: rows.map(\.id),
                content: { i in
                    AnyView(
                        timelineRow(rows[i], t, b)
                            .frame(maxWidth: Theme.readingWidth, alignment: .leading)
                            .padding(.horizontal, 18)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 14)   // the stack's spacing; the last row's is the bottom padding
                    )
                },
                pinned: $timelinePinned,
                scrollToEndTick: timelineTick,
                insets: EdgeInsets(top: geo.safeAreaInsets.top + 14, leading: 0, bottom: geo.safeAreaInsets.bottom, trailing: 0)
            )
            .ignoresSafeArea(.container, edges: .vertical)
        }
        // something you wrote takes you to the end even from further up; the rest follows only while you are there
        .onChange(of: t.entries.last?.id) { _, _ in
            if case .you? = t.entries.last?.kind { timelineTick += 1 }
        }
    }

    private func swiftUITimeline(_ t: TeamThread, _ b: TeamBoard) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(t.entries) { e in
                    entry(e, b)
                        .transition(Motion.sent)
                }
                if case .writing(let from, _)? = t.handoff {
                    writingRow(from, b).transition(Motion.reveal)
                } else if t.running, let holder = t.holder {
                    workingRow(holder, t, b).transition(Motion.reveal)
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
            let aura = AgentAura.color(for: who)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    AgentIcon(agent: who, size: 16)
                    Text(verbatim: b.name(who)).font(.callout.weight(.semibold))
                    if note {
                        Label("Handoff note", systemImage: "doc.text.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(aura)
                            .padding(.horizontal, 7).padding(.vertical, 1.5)
                            .background(aura.opacity(0.14), in: .capsule)
                    }
                    Text(e.at, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(Theme.textTertiary)
                }
                MarkdownView(text: text)
                    .textSelection(.enabled)
                    .padding(note ? 12 : 0)
                    .background {
                        if note {
                            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                                .fill(Theme.bgRaised)
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(AgentAura.gradient(for: who))
                                        .frame(width: 3)
                                        .padding(.vertical, 8)
                                        .padding(.leading, 4)
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                                        .strokeBorder(aura.opacity(0.32))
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
            handoffBridge(from: from, to: to, badge: from == nil ? String(localized: "Assigned") : String(localized: "Handed Over"), question: question, at: e.at, board: b)
        case .passed(let from, let to, let question):
            handoffBridge(from: from, to: to, badge: from == to ? String(localized: "Fresh Context") : String(localized: "Auto Relay"), question: question, at: e.at, board: b)
        case .restart(let who, let question):
            handoffBridge(from: who, to: who, badge: String(localized: "New Conversation"), question: question, at: e.at, board: b)
        case .round(let n, let text):
            HStack(spacing: 10) {
                Text("↻ Round \(n)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(n >= 3 ? Theme.attention : Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((n >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                Text(verbatim: text)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.bgSunken.opacity(0.65), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                    .strokeBorder((n >= 3 ? Theme.attention : Theme.hairline).opacity(0.5))
            }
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

    /// Dual-brand gradient bridge card visualizing a baton hand-over between two agents.
    private func handoffBridge(from: String?, to: String, badge: String, question: String, at: Date, board b: TeamBoard) -> some View {
        let leftColor = from.map { AgentAura.color(for: $0) } ?? Theme.accent
        let rightColor = AgentAura.color(for: to)
        let grad = LinearGradient(colors: [leftColor, rightColor], startPoint: .leading, endPoint: .trailing)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let from {
                    HStack(spacing: 4) {
                        AgentIcon(agent: from, size: 13)
                        Text(verbatim: b.name(from))
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(leftColor.opacity(0.14), in: .capsule)
                }
                HStack(spacing: 4) {
                    Rectangle().fill(grad).frame(height: 1.5).frame(maxWidth: 28)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(rightColor)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: to, size: 13)
                    Text(verbatim: b.name(to))
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 7).padding(.vertical, 2.5)
                .background(rightColor.opacity(0.16), in: .capsule)

                Text(verbatim: badge)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                Text(at, format: .dateTime.hour().minute())
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
            if !question.isEmpty {
                Text(verbatim: question)
                    .font(.caption)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [leftColor.opacity(0.08), rightColor.opacity(0.08)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .strokeBorder(grad.opacity(0.4), lineWidth: 1)
        }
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
                        .frame(width: 32, height: 32)
                        .background(Theme.bgSunken.opacity(0.8), in: Circle())
                }
                .customLabelMenu()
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
            .padding(.vertical, 6)
            .frame(minHeight: 32)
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
        let aura = AgentAura.color(for: agent)
        Button(action: openLive) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    AgentIcon(agent: agent, size: 16)
                    Text("\(name) is working…")
                        .font(.callout.weight(.semibold))
                        .shimmer()
                    if let started {
                        Text(started, style: .timer)
                            .font(Theme.monoSmall)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if sessionID != nil {
                        Spacer(minLength: 4)
                        Text("Inspect Live →")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(aura)
                    }
                }
                if let live {
                    HStack(spacing: 6) {
                        Text(verbatim: "❯")
                            .font(Theme.mono.weight(.bold))
                            .foregroundStyle(aura)
                        Text(verbatim: live)
                            .font(Theme.mono)
                            .foregroundStyle(Theme.codeInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentTransition(.opacity)
                            .animation(Motion.quick, value: live)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.codeBg.opacity(0.85), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            .padding(11)
            .background(Theme.bgRaised.opacity(0.88), in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(aura.opacity(0.38)) }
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
