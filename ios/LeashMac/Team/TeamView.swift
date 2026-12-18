import SwiftUI

// The Team Mission Control workspace:
// - Segmented tabs in the toolbar (Board / Schedules / Done) plus an explicit Auto-Relay control.
// - On the Board: a collapsible Needs You action rail (hidden when clear, cross-highlights the card below on hover),
//   followed by Agent swimlanes whose cards visualize the relay chain (participants, holder, next hop, auto-relay
//   dots), live running telemetry, and hover quick actions.
// - Clicking any thread opens the right-side Split Inspector without covering the board, so you can steer, approve,
//   or hand over and watch cards animate across lanes in real time.

struct TeamView: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(MacNavigation.self) var navigation
    @Namespace var cards

    /// A drop onto an Orbit Node waiting for confirmation popover on that node.
    @State var orbitProposal: TeamHandover?
    /// A quick-button or menu hand-over waiting for confirmation popover on that card.
    @State var cardProposal: TeamHandover?
    @State var targeted: String?
    @State var filterAgent: String?
    @State var hoveredCard: String?
    /// Live trajectory preview on the Orbit Stage when hovering a card's direct hand-over avatar button.
    @State var previewHandOver: (from: String, to: String)?
    /// Highlighted thread from hovering the Needs You rail (pulses its card below).
    @State var highlightedThread: String?
    @State var detailWidth: CGFloat = 1040
    @State var showNew = false
    @State var showStanding = false
    @State var newThreadAgent: String?
    @State var scheduleEditor: TeamScheduleEditor?
    @State var editingRoleFor: TeamMember?
    @State var needsYouCollapsed = false
    /// A thread whose holder is still at work, waiting for "Mark as Done Anyway".
    @State var confirmDone: TeamThread?
    /// An action the bridge refused, said in an alert.
    @State var problem: String?
    var team: TeamModel { .shared }

    var selectedThreadID: String? { navigation.selectedThreadID }
    var showingThread: Bool { selectedThreadID != nil && navigation.teamTab != .schedules }
    /// Horizontal swimlanes when the board is wide enough; stacked lanes only when the whole window is narrow.
    var narrowBoard: Bool { detailWidth < 680 }

    /// The thread currently driving cross-lane linkage highlights (hovered card or hovered Needs You alert).
    func focusThread(in b: TeamBoard) -> TeamThread? {
        if let id = highlightedThread ?? hoveredCard { return b.thread(id) }
        return nil
    }


    init() {}

    var body: some View {
        @Bindable var navigation = navigation
        let board = team.board
        Group {
            if showingThread, let tid = selectedThreadID {
                TeamThreadView(threadID: tid)
                    .id(tid)
                    .transition(.opacity)
            } else {
                mainPane(board)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
            }
        }
        .animation(Motion.layout, value: showingThread)
        // a thread reads like a conversation: the same solid canvas; the board keeps its backdrop
        .background {
            if showingThread { Theme.macCanvas.ignoresSafeArea() } else { SpaceBackground() }
        }
        .navigationTitle(showingThread ? threadTitle(board) : navigationTitle)
        .navigationSubtitle(showingThread ? threadSubtitle(board) : (team.boardError ?? summary(board)))
        .toolbar {
            if showingThread {
                ToolbarItem(placement: .navigation) {
                    Button { navigation.closeThread() } label: {
                        Label("Team", systemImage: "chevron.left")
                    }
                    .help(Text("Return to Team board"))
                }
            } else {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $navigation.teamTab) {
                        Text("Board").tag(TeamTab.board)
                        Text("Schedules").tag(TeamTab.schedules)
                        Text("Done").tag(TeamTab.done)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("New Thread…", systemImage: "plus.bubble") { openNewThread(agent: nil) }
                        Button("New Schedule…", systemImage: "clock") { scheduleEditor = .new(agent: nil) }
                        if !team.isSample {
                            Divider()
                            Picker("Automatic Hand-Overs", selection: Binding(get: { board.autoLimit }, set: { n in act { try await team.setAutoLimit(n) } })) {
                                Text("Ask Every Time").tag(0)
                                ForEach([3, 6, 10, 20], id: \.self) { n in Text("Up to \(n) in a Row").tag(n) }
                            }
                            Button("Standing Instructions…", systemImage: "text.badge.checkmark") { showStanding = true }
                        }
                        if team.isSample {
                            Divider()
                            Button("Replay Sample", systemImage: "arrow.clockwise") { team.replay() }
                        }
                    } label: {
                        Label(navigation.teamTab == .schedules ? "New Schedule…" : "New Thread…", systemImage: "plus")
                    } primaryAction: {
                        if navigation.teamTab == .schedules { scheduleEditor = .new(agent: nil) }
                        else { openNewThread(agent: nil) }
                    }
                    .help(Text("Start a new thread, schedule a run, or adjust automatic hand-overs and standing instructions"))
                }
            }
        }
        .sheet(isPresented: $showNew) { TeamNewThreadSheet(members: board.members, initialAgent: newThreadAgent) }
        .sheet(item: $scheduleEditor) { e in TeamScheduleSheet(editor: e, members: board.members) }
        .sheet(isPresented: $showStanding) { TeamStandingSheet(members: board.members, standing: board.standing) }
        .onChange(of: navigation.teamNew, initial: true) { _, what in
            guard let what else { return }
            navigation.teamNew = nil
            switch what {
            case .thread: openNewThread(agent: nil)
            case .schedule: scheduleEditor = .new(agent: nil)
            }
        }
        .confirmationDialog(Text("\(board.name(confirmDone?.holder)) is still working on it"), isPresented: Binding(get: { confirmDone != nil }, set: { if !$0 { confirmDone = nil } }), presenting: confirmDone) { t in
            Button("Mark as Done Anyway") { act { try await team.markDone(t.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its conversation keeps going; the thread only leaves the board. You can reopen it from Done.")
        }
        .alert("Couldn’t Do That", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: problem ?? "")
        }
        .onKeyPress(.escape) {
            guard showingThread else { return .ignored }
            navigation.closeThread()
            return .handled
        }
        .onAppear { team.appeared() }
        .onDisappear { team.disappeared() }
    }

    var navigationTitle: LocalizedStringKey {
        switch navigation.teamTab {
        case .board: "Team"
        case .schedules: "Schedules"
        case .done: "Done Today"
        }
    }

    func threadTitle(_ b: TeamBoard) -> LocalizedStringKey {
        guard let t = b.thread(selectedThreadID) else { return "Team" }
        return LocalizedStringKey(stringLiteral: t.label)
    }

    func threadSubtitle(_ b: TeamBoard) -> String {
        guard let t = b.thread(selectedThreadID) else { return "" }
        if t.merged { return String(localized: "Done") }
        guard let h = t.holder else { return String(localized: "Unassigned") }
        if t.borrowedFrom != nil { return String(localized: "\(b.name(h)) holds the baton · handed over by you") }
        return String(localized: "\(b.name(h)) holds the baton")
    }

    @ViewBuilder func mainPane(_ board: TeamBoard) -> some View {
        switch navigation.teamTab {
        case .board:
            boardPane(board)
        case .schedules:
            TeamSchedulesTabView(board: board, edit: { scheduleEditor = $0 }, openThread: { navigation.openThread($0) }, act: act)
        case .done:
            doneTabPane(board)
        }
    }

    func openNewThread(agent: String?) {
        newThreadAgent = agent
        showNew = true
    }

    // MARK: - Board Pane

    func boardPane(_ board: TeamBoard) -> some View {
        let focus = focusThread(in: board)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TeamOrbitStage(
                    board: board,
                    focusedThread: focus,
                    previewLink: previewHandOver,
                    filterAgent: $filterAgent,
                    targetedAgent: $targeted,
                    onDropThread: { tid, to in orbitProposal = TeamHandover(thread: tid, to: to) },
                    onNewThread: { openNewThread(agent: $0) },
                    onNewSchedule: { scheduleEditor = .new(agent: $0) },
                    onEditRole: { editingRoleFor = $0 },
                    onOpenSchedules: { navigation.teamTab = .schedules },
                    popoverBinding: { agent in orbitProposalBinding(for: agent) },
                    popoverContent: { m, h in
                        if let t = board.thread(h.thread) {
                            AnyView(
                                TeamHandoverPopover(thread: t, to: m, fromName: t.holder.map { board.name($0) }, fresh: h.fresh) { q, folder in
                                    try await team.handOver(h.thread, to: h.to, question: q, folder: folder, fresh: h.fresh)
                                    orbitProposal = nil
                                } cancel: { orbitProposal = nil }
                            )
                        } else {
                            AnyView(EmptyView())
                        }
                    },
                    rolePopoverBinding: { agent in
                        Binding(get: { editingRoleFor?.id == agent }, set: { if !$0 { editingRoleFor = nil } })
                    },
                    rolePopoverContent: { m in
                        AnyView(TeamMemberRolePopover(member: m) { editingRoleFor = nil })
                    }
                )

                if board.needsYouCount > 0 {
                    needsYouRail(board)
                        .transition(Motion.reveal)
                }

                missionDeck(board)
            }
            .padding(20)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .animation(Motion.layout, value: board.needsYouCount)
        .animation(Motion.layout, value: filterAgent)
    }

    func orbitProposalBinding(for agent: String) -> Binding<TeamHandover?> {
        Binding(get: { orbitProposal?.to == agent ? orbitProposal : nil },
                set: { if $0 == nil, orbitProposal?.to == agent { orbitProposal = nil } })
    }

    func cardProposalBinding(for threadID: String) -> Binding<TeamHandover?> {
        Binding(get: { cardProposal?.thread == threadID ? cardProposal : nil },
                set: { if $0 == nil, cardProposal?.thread == threadID { cardProposal = nil } })
    }

    // MARK: - Done Tab

    func doneTabPane(_ b: TeamBoard) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if b.done.isEmpty {
                    ContentUnavailableView {
                        Label(b.doneToday > 0 ? "Done Today: \(b.doneToday)" : "Nothing Done Yet Today", systemImage: "checkmark.circle")
                    } description: {
                        Text(b.doneToday > 0
                             ? "Restart the bridge to list and reopen threads completed today."
                             : "Threads marked as done today appear here and can be reopened anytime.")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else {
                    ForEach(b.done) { t in
                        let selected = selectedThreadID == t.id
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    if let ref = t.ref {
                                        Text(verbatim: ref).font(.caption).monospacedDigit().foregroundStyle(Theme.textTertiary)
                                    }
                                    Text(verbatim: t.title).font(.callout.weight(.semibold)).lineLimit(1)
                                }
                                TeamRelayChain(thread: t, board: b, compact: true)
                            }
                            Spacer(minLength: 8)
                            Button("Reopen") { act { try await team.reopen(t.id) } }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                        }
                        .padding(12)
                        .background(selected ? Theme.accent.opacity(0.10) : Theme.bgRaised,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                                .strokeBorder(selected ? Theme.accent.opacity(0.6) : Theme.hairline)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                        .onTapGesture { navigation.openThread(t.id) }
                    }
                }
            }
            .padding(20)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }

    /// Mark as done, asking first while its holder is still at work.
    func markDone(_ t: TeamThread) {
        if t.running || t.handoff != nil { confirmDone = t } else { act { try await team.markDone(t.id) } }
    }

    /// Concise subtitle for the active tab (empty on tabs where the title speaks for itself).
    func summary(_ b: TeamBoard) -> String {
        switch navigation.teamTab {
        case .schedules:
            return b.schedules.isEmpty ? "" : String(localized: "\(b.schedules.count) scheduled")
        case .done:
            return b.doneToday == 0 ? "" : String(localized: "Done today: \(b.doneToday)")
        case .board:
            var parts: [String] = []
            let working = b.open.filter(\.running).count
            if working > 0 { parts.append(String(localized: "\(working) running")) }
            parts.append(String(localized: "\(b.open.count) threads"))
            if team.isSample { parts.append(String(localized: "Sample")) }
            return parts.joined(separator: " · ")
        }
    }

    // MARK: - Needs You Action Rail

    func needsYouRail(_ b: TeamBoard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(Motion.disclose) { needsYouCollapsed.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised.fill")
                            .foregroundStyle(Theme.attention)
                        Text("Needs You")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("\(b.needsYouCount)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.attention, in: .capsule)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textSecondary)
                            .rotationEffect(.degrees(needsYouCollapsed ? -90 : 0))
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if needsYouCollapsed {
                    Text("Click to expand pending approvals & prompts")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if !needsYouCollapsed {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: narrowBoard ? 280 : 340), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                    ForEach(b.prompts) { p in
                        TeamPromptCard(prompt: p, board: b, openThread: p.thread.map { tid in { navigation.openThread(tid) } })
                            .onHover { inside in highlight(p.thread, inside: inside) }
                            .transition(.opacity)
                    }
                    ForEach(b.approvals) { t in
                        TeamApprovalCard(thread: t, board: b, openThread: { navigation.openThread(t.id) })
                            .onHover { inside in highlight(t.id, inside: inside) }
                            .transition(.opacity)
                    }
                    ForEach(b.stopped) { t in
                        stoppedCard(t, b)
                            .onHover { inside in highlight(t.id, inside: inside) }
                            .transition(.opacity)
                    }
                    ForEach(b.unassigned) { t in
                        unassignedCard(t, b)
                            .modifier(CardMotion(id: t.id, namespace: cards, enabled: !reduceMotion))
                            .onHover { inside in highlight(t.id, inside: inside) }
                            .transition(.opacity)
                    }
                }
            }
        }
        .padding(12)
        .background(Theme.attention.opacity(0.07), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.attention.opacity(0.32))
        }
    }

    func highlight(_ threadID: String?, inside: Bool) {
        guard let threadID else { return }
        withAnimation(Motion.quick) {
            if inside { highlightedThread = threadID }
            else if highlightedThread == threadID { highlightedThread = nil }
        }
    }

    /// A thread whose holder stopped while nobody drives it (it moved on its own, or a schedule started it).
    func stoppedCard(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 10) {
            if let h = t.holder { AgentIcon(agent: h, size: 22) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: t.label).font(.callout.weight(.semibold)).lineLimit(1)
                Text("\(b.name(t.holder)) stopped and waits for you")
                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Inspect") { navigation.openThread(t.id) }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
        }
        .padding(10)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline) }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .onTapGesture { navigation.openThread(t.id) }
        .contextMenu { handOverMenu(t, b) }
    }

    func unassignedCard(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "tray").font(.title3).foregroundStyle(Theme.textSecondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: t.label).font(.callout.weight(.semibold)).lineLimit(1)
                Group {
                    if let u = t.usual { Text("Unassigned · suggested \(b.name(u))") } else { Text("Unassigned") }
                }
                .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            if let u = t.usual {
                Button("Give to \(b.name(u))") { orbitProposal = TeamHandover(thread: t.id, to: u) }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline) }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .onTapGesture { navigation.openThread(t.id) }
        .draggable(t.id)
        .contextMenu { handOverMenu(t, b) }
    }
}
