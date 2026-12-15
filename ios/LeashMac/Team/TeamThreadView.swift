import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// A thread inspector: works side-by-side next to the Team board or expanded to full width.
// - Top header with title, quick actions (restart in fresh conversation, mark done / reopen, expand, close).
// - Visual Baton Bar showing participants in relay order, who holds the baton now, and a direct Hand Over menu.
// - In-place view switcher between the unified multi-agent Timeline and any participant's live ChatView session
//   (so you can inspect tool calls, diffs and live output without ever leaving the Team workspace).
// - Direct composer with an explicit Inline Hand-Over Mode (no hidden To: dropdown or surprise secondary popovers).

struct TeamThreadView: View {
    let threadID: String

    enum ContentMode: Hashable {
        case timeline
        case session(agent: String, sessionId: String)
    }

    @State var draft = ""
    @State var mode: ContentMode = .timeline
    /// Non-nil when the composer is in explicit Hand-Over Mode.
    @State var handOverTarget: String?
    @State var handOverFolder = ""
    @State var handOverNeedsFolder = false
    @State var handOverBusy = false
    @State var handOverError: String?
    @State var problem: String?
    @State var restarting = false
    @State var confirmDone = false
    @State var position = ScrollPosition(edge: .bottom)
    /// The AppKit timeline (MacTranscriptList), shared switch with ChatView; false: the SwiftUI ScrollView one.
    @AppStorage("macNativeTranscript") var macNativeTranscript = true
    @State var timelinePinned = true
    @State var timelineTick = 0
    @FocusState var composerFocused: Bool
    /// What goes with the next message or hand-over: pictures (JPEG) and picked files (uploaded when it goes).
    @State var images: [Data] = []
    @State var files: [PendingFile] = []
    @State var uploading = false
    /// Files already stored on an agent's computer ("agent|file id"): a hand-over retried after the folder question
    /// doesn't upload them again.
    @State var uploaded: [String: JSON] = [:]
    @State var composerError: String?
    @State var pickerItems: [PhotosPickerItem] = []
    @State var showPhotoPicker = false
    @State var showFileImporter = false
    /// The pane's width: narrow windows get narrower side margins (as in a conversation).
    @State var detailWidth: CGFloat = 800
    @Namespace var glassNS

    @Environment(AppModel.self) var model
    @Environment(MacNavigation.self) var navigation
    var team: TeamModel { .shared }


    init(threadID: String) {
        self.threadID = threadID
    }

    var body: some View {
        let board = team.board
        Group {
            if let t = board.thread(threadID) {
                VStack(spacing: 0) {
                    batonAndModeBar(t, board)
                    contentBody(t, board)
                        .onChange(of: shownSession(t), initial: true) { _, sid in MacLinkMenu.sessionId = sid }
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
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
        // Return sends, Shift- or Option-Return starts a new line, ⌘V with files or a picture attaches them. Here, not
        // on the field: the field comes and goes with the mode, the monitor must not. (An embedded live conversation
        // has its own; this one's field is not focused then.)
        .composerKeys(focused: composerFocused && composerEnabled, pastes: true) { takePasted($0) }
    }

    var sideMargin: CGFloat { detailWidth < 560 ? 16 : 24 }

    /// Who gets what the composer sends: the hand-over's target, else whoever holds the thread.
    func targetID(_ t: TeamThread, _ b: TeamBoard) -> String {
        handOverTarget ?? t.holder ?? t.usual ?? b.members.first?.id ?? ""
    }

    var composerEnabled: Bool {
        guard let t = team.board.thread(threadID) else { return false }
        return !t.merged && t.handoff == nil
    }

    var currentTargetAgent: String {
        let b = team.board
        guard let t = b.thread(threadID) else { return model.agents.first?.id ?? "agy" }
        let id = targetID(t, b)
        return id.isEmpty ? (model.agents.first?.id ?? "agy") : id
    }

    /// Pictures go in as pictures when the agent receiving them takes images, otherwise as PNG files.
    var targetTakesImages: Bool {
        let b = team.board
        guard let t = b.thread(threadID) else { return model.imageInput }
        return model.agent(targetID(t, b))?.imageInput ?? model.imageInput
    }

    // MARK: - Unified Baton + Live Session Bar

    func batonAndModeBar(_ t: TeamThread, _ b: TeamBoard) -> some View {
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
                                .font(.system(size: 10, weight: .semibold))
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
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.triangle.swap").font(.system(size: 11, weight: .semibold))
                                Text("Hand Over").font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(Theme.accent)
                            .barButtonChrome(border: Theme.accent.opacity(0.3))
                        }
                        .customLabelMenu()
                        .fixedSize()
                    }

                    if let home = t.borrowedFrom, t.handoff == nil, let m = b.member(home) {
                        Button { beginHandOver(to: home, thread: t, board: b) } label: {
                            Label("Return to \(m.name)", systemImage: "arrow.uturn.backward")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.accent)
                                .barButtonChrome(border: Theme.accent.opacity(0.3))
                        }
                        .buttonStyle(.plain)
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
                            .font(.system(size: 11, weight: .semibold))
                        Text(isViewingSession ? LocalizedStringKey("Timeline") : LocalizedStringKey("Live"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(isViewingSession ? Theme.accent : Theme.textSecondary)
                    .barButtonChrome(border: isViewingSession ? Theme.accent.opacity(0.35) : Theme.macSunkenBorder, active: isViewingSession)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(Text(isViewingSession ? "Switch back to collaborative timeline" : "Watch \(b.name(agent))’s live session here"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 42)
        .background(Theme.macCanvas)
        // crisp 1 px rules under the title bar and above the timeline (no Divider: its tint varies with the material)
        .overlay(alignment: .top) { Rectangle().fill(Theme.macHairline).frame(height: 1).allowsHitTesting(false) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.macHairline).frame(height: 1).allowsHitTesting(false) }
        .animation(Motion.layout, value: t.borrowedFrom)
        .animation(Motion.quick, value: t.holder)
    }

    func handOverOptionLabel(_ m: TeamMember, thread t: TeamThread, board b: TeamBoard) -> String {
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

    func orderedParticipants(_ t: TeamThread) -> [String] {
        var list = t.participants.filter { $0 != t.holder }
        if let h = t.holder { list.append(h) }
        return list
    }

    func batonChip(agent p: String, thread t: TeamThread, board b: TeamBoard) -> some View {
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
                .font(.system(size: 12, weight: holding ? .semibold : .medium))
                .lineLimit(1)
            if writing {
                Text("Writing note…")
                    .font(.system(size: 11))
                    .foregroundStyle(aura)
                    .shimmer()
            } else if holding {
                Circle()
                    .fill(t.running ? Theme.running : aura)
                    .frame(width: 6, height: 6)
            } else {
                Text("Paused")
                    .font(.system(size: 11))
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

    func isWriting(_ t: TeamThread, _ p: String) -> Bool {
        if case .writing(let from, _)? = t.handoff { return from == p }
        return false
    }

    /// The conversation the files on screen belong to: the live one shown, else the holder's.
    func shownSession(_ t: TeamThread) -> String? {
        if case .session(_, let sid) = mode { return sid }
        return t.holder.flatMap { t.sessions[$0] }
    }
}

private extension View {
    /// A flat 26 pt control in the thread's top bar: hover fill, a subtle border.
    func barButtonChrome(border: Color, active: Bool = false) -> some View {
        padding(.horizontal, 9)
            .frame(height: 26)
            .background(active ? Theme.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .macHover(cornerRadius: 7)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(border, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
