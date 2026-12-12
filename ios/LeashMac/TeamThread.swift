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
    /// What goes with the next message or hand-over: pictures (JPEG) and picked files (uploaded when it goes).
    @State private var images: [Data] = []
    @State private var files: [PendingFile] = []
    @State private var uploading = false
    /// Files already stored on an agent's computer ("agent|file id"): a hand-over retried after the folder question
    /// doesn't upload them again.
    @State private var uploaded: [String: JSON] = [:]
    @State private var composerError: String?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    /// The pane's width: narrow windows get narrower side margins (as in a conversation).
    @State private var detailWidth: CGFloat = 800
    @Namespace private var glassNS

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    private var team: TeamModel { .shared }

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

    private var sideMargin: CGFloat { detailWidth < 560 ? 16 : 24 }

    /// Who gets what the composer sends: the hand-over's target, else whoever holds the thread.
    private func targetID(_ t: TeamThread, _ b: TeamBoard) -> String {
        handOverTarget ?? t.holder ?? t.usual ?? b.members.first?.id ?? ""
    }

    private var composerEnabled: Bool {
        guard let t = team.board.thread(threadID) else { return false }
        return !t.merged && t.handoff == nil
    }

    /// Pictures go in as pictures when the agent receiving them takes images, otherwise as PNG files.
    private var targetTakesImages: Bool {
        let b = team.board
        guard let t = b.thread(threadID) else { return model.imageInput }
        return model.agent(targetID(t, b))?.imageInput ?? model.imageInput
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

    private func isWriting(_ t: TeamThread, _ p: String) -> Bool {
        if case .writing(let from, _)? = t.handoff { return from == p }
        return false
    }

    /// The conversation the files on screen belong to: the live one shown, else the holder's.
    private func shownSession(_ t: TeamThread) -> String? {
        if case .session(_, let sid) = mode { return sid }
        return t.holder.flatMap { t.sessions[$0] }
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
            // files in the timeline open from the holder's computer, relative paths from its conversation's folder
            .environment(\.embedAgent, t.holder ?? t.usual ?? "agy")
            .environment(\.transcriptSession, t.holder.flatMap { t.sessions[$0] })
            // floats over the timeline, laid out in the safe area so it rides just above the dock (as in ChatView)
            .overlay(alignment: .bottom) { jumpButton }
            .safeAreaBar(edge: .bottom, spacing: 0) { dock(t, b) }
    }

    /// Shown while not following the end of the timeline: an interactive glass circle over the reading column.
    private var jumpButton: some View {
        ZStack {
            if !timelinePinned {
                Button {
                    timelinePinned = true
                    timelineTick += 1
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Scroll to bottom")
                .transition(Motion.pop)
            }
        }
        .padding(.bottom, 10)
        .animation(Motion.quick, value: timelinePinned)
    }

    /// What docks over the timeline's bottom edge, in one glass container: what waits for you here, the hand-over
    /// you are setting up, and the composer.
    private func dock(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let prompts = b.prompts.filter { $0.thread == t.id }
        return GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                if t.approval != nil {
                    TeamApprovalCard(thread: t, board: b, docked: true)
                        .glassEffectID("approval", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                ForEach(prompts) { p in
                    TeamPromptCard(prompt: p, board: b, docked: true)
                        .glassEffectID("prompt." + p.id, in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if !t.merged {
                    if let to = handOverTarget, let target = b.member(to) {
                        inlineHandOverBanner(t, b, target: target)
                            .glassEffectID("handover", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    composerCard(t, b)
                }
            }
        }
        .padding(.horizontal, sideMargin)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(maxWidth: Theme.readingWidth)
        .frame(maxWidth: .infinity)
        .animation(Motion.layout, value: prompts.count)
        .animation(Motion.layout, value: t.approval)
        .animation(Motion.layout, value: handOverTarget)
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

    @ViewBuilder private func timelineRow(_ row: TimelineRow, _ t: TeamThread, _ b: TeamBoard, isFirst: Bool) -> some View {
        switch row {
        case .entry(let e): entry(e, b, isFirst: isFirst)
        case .writing(let from): writingRow(from, b)
        case .working(let holder): workingRow(holder, t, b)
        }
    }

    private func writingRow(_ from: String, _ b: TeamBoard) -> some View {
        HStack(spacing: 8) {
            AgentIcon(agent: from, size: 16)
            Text("\(b.name(from)) is writing the handoff note…")
                .font(Theme.MacFont.activityDetail)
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
                    // the same row wrapper as a conversation's (ChatView.macRow)
                    AnyView(
                        timelineRow(rows[i], t, b, isFirst: i == 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, sideMargin)
                            .frame(maxWidth: Theme.readingWidth)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 10)   // the stack's spacing; the last row's is part of the bottom inset
                    )
                },
                pinned: $timelinePinned,
                scrollToEndTick: timelineTick,
                // ⌘= / ⌘- / ⌘0 re-measure every row
                layoutVersion: MacTextScale.shared.step,
                insets: EdgeInsets(top: geo.safeAreaInsets.top + 16, leading: 0, bottom: geo.safeAreaInsets.bottom + 6, trailing: 0)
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
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(t.entries.enumerated()), id: \.element.id) { i, e in
                    entry(e, b, isFirst: i == 0)
                        .transition(Motion.sent)
                }
                if case .writing(let from, _)? = t.handoff {
                    writingRow(from, b).transition(Motion.reveal)
                } else if t.running, let holder = t.holder {
                    workingRow(holder, t, b).transition(Motion.reveal)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, sideMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: Theme.readingWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onChange(of: t.entries.count) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
        .onChange(of: t.running) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
    }

    // MARK: - Timeline Entries

    @ViewBuilder private func entry(_ e: TeamEntry, _ b: TeamBoard, isFirst: Bool) -> some View {
        switch e.kind {
        case .you(let text, let files, let imageCount):
            // the same left rail as a conversation: attachments above, the prompt card; turns set apart above
            VStack(alignment: .leading, spacing: 8) {
                if !files.isEmpty || imageCount > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        if imageCount > 0 { imageBadge(imageCount) }
                        ForEach(files) { FileChip(ref: $0) }
                    }
                }
                if !text.isEmpty { MacPromptCard(text: text) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, isFirst ? 0 : 20)
        case .agent(let who, let text, let work, let note):
            TeamAgentEntry(who: who, name: b.name(who), at: e.at, text: text, work: work, note: note)
        case .handoff(let from, let to, let question):
            handoffBridge(from: from, to: to, badge: from == nil ? String(localized: "Assigned") : String(localized: "Handed Over"), question: question, at: e.at, board: b)
        case .passed(let from, let to, let question):
            handoffBridge(from: from, to: to, badge: from == to ? String(localized: "Fresh Context") : String(localized: "Auto Relay"), question: question, at: e.at, board: b)
        case .restart(let who, let question):
            handoffBridge(from: who, to: who, badge: String(localized: "New Conversation"), question: question, at: e.at, board: b)
        case .round(let n, let text):
            HStack(spacing: 10) {
                Text("↻ Round \(n)")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(n >= 3 ? Theme.attention : Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((n >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                Text(verbatim: text)
                    .font(Theme.MacFont.activityDetail)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                    .strokeBorder(n >= 3 ? Theme.attention.opacity(0.5) : Theme.macSunkenBorder)
            }
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(Theme.MacFont.activityDetail)
                .foregroundStyle(Theme.danger)
        case .event(let who, let text):
            HStack(spacing: 6) {
                if let who { AgentIcon(agent: who, size: 13) } else { Image(systemName: "person.fill").font(.system(size: 11)) }
                Text(verbatim: text).font(Theme.MacFont.activityDetail)
                Text(e.at, format: .dateTime.hour().minute()).font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.textSecondary)
        }
    }

    /// Pictures sent with a message: the timeline keeps how many, not the pictures.
    private func imageBadge(_ n: Int) -> some View {
        Label {
            if n == 1 { Text("1 image") } else { Text("\(n) images") }
        } icon: {
            Image(systemName: "photo")
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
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
                        AgentIcon(agent: from, size: 14)
                        Text(verbatim: b.name(from))
                            .font(.system(size: 12, weight: .semibold))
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
                    AgentIcon(agent: to, size: 14)
                    Text(verbatim: b.name(to))
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 7).padding(.vertical, 2.5)
                .background(rightColor.opacity(0.16), in: .capsule)

                Text(verbatim: badge)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                Text(at, format: .dateTime.hour().minute())
                    .font(Theme.MacFont.meta)
                    .foregroundStyle(Theme.textTertiary)
            }
            if !question.isEmpty {
                Text(verbatim: question)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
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

    /// The hand-over you are setting up, docked above the composer as a glass tray: who gets it, what happens, and
    /// the folder on the other computer when the bridge needs one.
    private func inlineHandOverBanner(_ t: TeamThread, _ b: TeamBoard, target: TeamMember) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if let holder = t.holder {
                    AgentIcon(agent: holder, size: 15)
                    Text(verbatim: b.name(holder)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent)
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
                        AgentIcon(agent: target.id, size: 15)
                        Text(verbatim: target.name).font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Theme.accent.opacity(0.14), in: .capsule)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Spacer(minLength: 4)
                Button { cancelHandOverMode() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .macHover(cornerRadius: 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Cancel the hand-over"))
                .accessibilityLabel(Text("Cancel the hand-over"))
            }

            Group {
                if let holder = t.holder {
                    Text("\(b.name(holder)) writes a handoff note first, pauses its conversation, and passes the baton to \(target.name).")
                } else {
                    Text("Assigns this thread directly to \(target.name).")
                }
            }
            .font(Theme.MacFont.trayDetail)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if handOverNeedsFolder {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Folder on \(target.name)’s computer", text: $handOverFolder)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                    Text("\(target.name) works on another computer. Name the project folder there once; Leash remembers it.")
                        .font(Theme.MacFont.trayDetail)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let err = handOverError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.danger)
            }
        }
        .padding(12)
        .macDockedCard(tint: Theme.accent.opacity(0.08), border: Theme.accent.opacity(0.35))
    }

    // MARK: - Composer card (the same two-zone desktop card as a conversation's)

    private var composerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
    }

    /// One Liquid Glass card: an error line and the attachments on top, the field, and a control bar (+, Hand Over,
    /// who gets it, send / hand over).
    private func composerCard(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let isHandOver = handOverTarget != nil
        let target = targetID(t, b)
        return VStack(alignment: .leading, spacing: 0) {
            composerBanners
            composerField(t, b, target: target, isHandOver: isHandOver)
            composerBar(t, b, target: target, isHandOver: isHandOver)
        }
        .glassEffect(.regular.tint(isHandOver ? Theme.accent.opacity(0.10) : .clear), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("thread-slab", in: glassNS)
        .overlay {
            if composerFocused {
                composerShape.strokeBorder(Theme.accent.opacity(0.55), lineWidth: 1.5).allowsHitTesting(false)
            }
        }
        .animation(Motion.quick, value: composerFocused)
        .animation(Motion.quick, value: composerError)
        .animation(Motion.layout, value: images.count + files.count)
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    private var hasAttachments: Bool { !images.isEmpty || !files.isEmpty }

    @ViewBuilder private var composerBanners: some View {
        if composerError != nil || hasAttachments {
            VStack(alignment: .leading, spacing: 6) {
                if let e = composerError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                        Text(verbatim: e).foregroundStyle(Theme.textPrimary).lineLimit(3)
                        Spacer(minLength: 4)
                        Button { composerError = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                                .frame(width: 20, height: 20).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Dismiss"))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10).padding(.top, 6)
                    .transition(Motion.reveal)
                }
                if hasAttachments { attachmentStrip }
            }
            .padding(.horizontal, 6).padding(.top, 6)
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                    if let img = PlatformImage(data: d) {
                        Image(platformImage: img).resizable().scaledToFill().frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
                            .overlay(alignment: .topTrailing) {
                                Button { images.remove(at: i) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                                }
                                .buttonStyle(.plain)
                                .offset(x: 4, y: -4)
                                .disabled(uploading)
                                .accessibilityLabel("Remove photo")
                            }
                    }
                }
                ForEach(files) { f in
                    ComposerFileChip(file: f, uploading: uploading) {
                        files.removeAll { $0.id == f.id }
                        composerError = nil
                    }
                }
            }
            .padding(.top, 6).padding(.horizontal, 8)
        }
    }

    private func composerField(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        let name = b.name(target)
        return TextField(
            "Message",
            text: $draft,
            prompt: isHandOver ? Text("Instruction for \(name) (optional)") : Text("Message \(name)"),
            axis: .vertical
        )
        .lineLimit(1...10)
        .font(Theme.MacFont.composer)
        .lineSpacing(4)
        .textFieldStyle(.plain)
        .focused($composerFocused)
        .disabled(!composerEnabled)
        // Return sends, Shift- or Option-Return starts a new line (composerKeys on the body). onSubmit, not a key
        // press: an input method uses Return to confirm what is being composed, and that must not send
        .onSubmit { submit(t, target: target, isHandOver: isHandOver); composerFocused = true }
        .onKeyPress(.return, phases: .down) { press in
            if press.modifiers.contains(.command) { submit(t, target: target, isHandOver: isHandOver); return .handled }
            return .ignored
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
        // a click in the card's margin around the text also puts the cursor in the field
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { if composerEnabled { composerFocused = true } }
        }
        .opacity(composerEnabled ? 1 : 0.5)
    }

    private func composerBar(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderMissing = isHandOver && handOverNeedsFolder && handOverFolder.trimmingCharacters(in: .whitespaces).isEmpty
        let busy = handOverBusy || uploading
        let canSubmit = !target.isEmpty && t.handoff == nil && !busy && !folderMissing
            && (isHandOver || !trimmed.isEmpty || hasAttachments)

        return HStack(spacing: 4) {
            Menu {
                if targetTakesImages {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
            } label: {
                barIcon("plus")
            }
            .menuOrder(.fixed)
            .customLabelMenu()
            .disabled(!composerEnabled)
            .accessibilityLabel("Add")

            if !isHandOver {
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button { beginHandOver(to: m.id, thread: t, board: b) } label: {
                            if t.usual == m.id { Text("Hand over to \(m.name) (usual)") } else { Text("Hand over to \(m.name)") }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.swap").font(.system(size: 12, weight: .semibold))
                        Text("Hand Over")
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.textTertiary)
                    }
                    .font(Theme.MacFont.composerControl)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .macHover(cornerRadius: 7)
                    .contentShape(Rectangle())
                }
                .customLabelMenu()
                .disabled(t.handoff != nil)
                .help(Text("Hand over this thread to another agent"))
            }

            Spacer(minLength: 6)

            if !target.isEmpty {
                HStack(spacing: 5) {
                    AgentIcon(agent: target, size: 13)
                    Text(verbatim: b.name(target))
                }
                .font(Theme.MacFont.meta)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .help(Text("Who gets it"))
            }

            Button { submit(t, target: target, isHandOver: isHandOver) } label: {
                if isHandOver {
                    HStack(spacing: 4) {
                        if busy { ProgressView().controlSize(.small).tint(.white) }
                        Text("Hand Over")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(canSubmit || busy ? Color.white : Theme.textTertiary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(canSubmit || busy ? Theme.accent : Theme.macHoverBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    ZStack {
                        if busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(canSubmit ? Color.white : Theme.textTertiary)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(canSubmit ? Theme.accent : Theme.macHoverBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .animation(Motion.quick, value: canSubmit)
            .accessibilityLabel(isHandOver ? Text("Hand Over") : Text("Send"))
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 36)
        .padding(.bottom, 7)
    }

    private func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 28, height: 28)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
    }

    // MARK: - Attachments

    private func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        files += r.files
        if !r.tooLarge.isEmpty { composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))") }
        else if !r.unreadable.isEmpty { composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))") }
    }

    /// ⌘V with files or a picture on the clipboard: a picture goes in as a photo when the agent receiving it takes
    /// images, otherwise as a PNG file.
    private func takePasted(_ p: PastedAttachment) {
        switch p {
        case .files(let urls): addFiles(PendingFile.load(.success(urls)))
        case .image(let data):
            if targetTakesImages, let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            else if let png = ImageTools.png(data) { files.append(PendingFile(name: "pasted-image.png", data: png)) }
        }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            }
            pickerItems = []
        }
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

    /// Sends what is in the composer: to the holder, or (a hand-over, or someone else picked) with the hand-over.
    /// Picked files are stored on the receiving agent's computer first; the composer keeps everything, and says why,
    /// if that or the bridge fails.
    private func submit(_ t: TeamThread, target: String, isHandOver: Bool) {
        guard !target.isEmpty, t.handoff == nil, !handOverBusy, !uploading else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = images
        let picked = files
        let handing = isHandOver || target != t.holder
        guard handing || !text.isEmpty || !imgs.isEmpty || !picked.isEmpty else { return }
        let takesImages = model.agent(target)?.imageInput ?? model.imageInput
        let sendImgs: [Data]
        var toUpload = picked
        if takesImages {
            sendImgs = imgs
        } else {
            sendImgs = []
            for (idx, d) in imgs.enumerated() {
                if let png = ImageTools.png(d) {
                    toUpload.append(PendingFile(name: imgs.count == 1 ? "image.png" : "image-\(idx + 1).png", data: png))
                }
            }
        }
        let folder = handing && handOverNeedsFolder ? handOverFolder.trimmingCharacters(in: .whitespaces) : nil
        if handing { handOverBusy = true; handOverError = nil }
        uploading = !toUpload.isEmpty
        composerError = nil
        Task {
            defer { handOverBusy = false; uploading = false }
            do {
                var links: [JSON] = []
                for f in toUpload { links.append(try await uploadLink(f, agent: target, thread: t)) }
                if handing {
                    try await team.handOver(t.id, to: target, question: text, folder: folder, images: sendImgs, attachments: links)
                    cancelHandOverMode()
                } else {
                    try await team.send(text, images: sendImgs, attachments: links, in: t.id)
                    timelinePinned = true
                }
                withAnimation(Motion.layout) {
                    if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                    if images == imgs { images = [] }
                    files.removeAll { f in picked.contains { $0.id == f.id } }
                }
                uploaded = [:]
            } catch let e as BridgeError where handing && e.code == BridgeError.needsFolder {
                withAnimation(Motion.layout) { handOverNeedsFolder = true }
            } catch {
                if handing { handOverError = error.localizedDescription } else { composerError = error.localizedDescription }
            }
        }
    }

    /// A picked file stored on agent's computer (in a folder named after its conversation in the thread), as the
    /// resource_link that goes with the message. The sample board has no bridge: a stand-in link.
    private func uploadLink(_ f: PendingFile, agent: String, thread t: TeamThread) async throws -> JSON {
        guard !team.isSample else {
            return .object(["type": "resource_link", "uri": .string("file:///sample/" + f.name), "name": .string(f.name), "size": JSON(f.size)])
        }
        let key = agent + "|" + f.id.uuidString
        if let done = uploaded[key] { return done }
        let link = try await model.upload(f, agent: agent, sessionId: t.sessions[agent] ?? t.id)
        uploaded[key] = link
        return link
    }

    /// Runs an action on the bridge; a refusal is said in an alert.
    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}

/// An agent's words in the timeline: flush with the reading rail like an answer in a conversation; a handoff note
/// sits in a sunken card with the agent's colour on its edge. A Copy button shows on hover, on the footer line.
private struct TeamAgentEntry: View {
    let who: String
    let name: String
    let at: Date
    let text: String
    let work: String?
    let note: Bool

    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        let aura = AgentAura.color(for: who)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: who, size: 16)
                Text(verbatim: name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                if note {
                    Label("Handoff note", systemImage: "doc.text.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(aura)
                        .padding(.horizontal, 7).padding(.vertical, 1.5)
                        .background(aura.opacity(0.14), in: .capsule)
                }
                Text(at, format: .dateTime.hour().minute()).font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary)
            }
            MarkdownView(text: text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(note ? 14 : 0)
                .background {
                    if note {
                        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        shape.fill(Theme.macSunkenBg)
                            .overlay(alignment: .leading) {
                                Capsule().fill(AgentAura.gradient(for: who))
                                    .frame(width: 3)
                                    .padding(.vertical, 8)
                                    .padding(.leading, 4)
                            }
                            .overlay { shape.strokeBorder(aura.opacity(0.35), lineWidth: 1) }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if work == nil {
                        copyButton
                            .background(Theme.macCardBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.macCardBorder, lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.08), radius: 4, y: 1)
                            .padding(note ? 8 : 0)
                    }
                }
            if let work {
                // footer: what it did meanwhile, and Copy (inside the row's bounds, so nothing spills into the next row)
                HStack(spacing: 8) {
                    Label(work, systemImage: "wrench.and.screwdriver")
                        .labelStyle(.titleAndIcon)
                        .font(Theme.MacFont.activityDetail)
                        .foregroundStyle(Theme.textTertiary)
                    Spacer(minLength: 0)
                    copyButton
                }
                .frame(minHeight: 24)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var copyButton: some View {
        Button {
            Platform.copy(text)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 24)
                .macHover(cornerRadius: 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(hovering || copied ? 1 : 0)
        .allowsHitTesting(hovering || copied)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: copied)
        .help("Copy")
        .accessibilityLabel("Copy")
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
                        .font(.system(size: 13, weight: .semibold))
                        .shimmer()
                    if let started {
                        Text(started, style: .timer)
                            .font(.system(size: 11.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if sessionID != nil {
                        Spacer(minLength: 4)
                        Text("Inspect Live →")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(aura)
                    }
                }
                if let live {
                    HStack(spacing: 6) {
                        Text(verbatim: "❯")
                            .font(Theme.MacFont.stepMono.weight(.bold))
                            .foregroundStyle(aura)
                        Text(verbatim: live)
                            .font(Theme.MacFont.stepMono)
                            .foregroundStyle(Theme.codeInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentTransition(.opacity)
                            .animation(Motion.quick, value: live)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.codeBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(12)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(aura.opacity(0.35), lineWidth: 1) }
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
