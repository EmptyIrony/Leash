import SwiftUI

// The Team Mission Control workspace:
// - Segmented tabs in the toolbar (Board / Schedules / Done) plus an explicit Auto-Relay control.
// - On the Board: a collapsible Needs You action rail (hidden when clear, cross-highlights the card below on hover),
//   followed by Agent swimlanes whose cards visualize the relay chain (participants, holder, next hop, auto-relay
//   dots), live running telemetry, and hover quick actions.
// - Clicking any thread opens the right-side Split Inspector without covering the board, so you can steer, approve,
//   or hand over and watch cards animate across lanes in real time.

/// Pushes a thread when navigated imperatively (kept for compatibility).
struct TeamThreadRoute: Hashable { let id: String }

struct TeamView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(MacNavigation.self) private var navigation
    @Namespace private var cards

    /// A drop onto an Orbit Node waiting for confirmation popover on that node.
    @State private var orbitProposal: TeamHandover?
    /// A quick-button or menu hand-over waiting for confirmation popover on that card.
    @State private var cardProposal: TeamHandover?
    @State private var targeted: String?
    @State private var filterAgent: String?
    @State private var hoveredCard: String?
    /// Live trajectory preview on the Orbit Stage when hovering a card's direct hand-over avatar button.
    @State private var previewHandOver: (from: String, to: String)?
    /// Highlighted thread from hovering the Needs You rail (pulses its card below).
    @State private var highlightedThread: String?
    @State private var detailWidth: CGFloat = 1040
    @State private var showNew = false
    @State private var newThreadAgent: String?
    @State private var scheduleEditor: TeamScheduleEditor?
    @State private var editingRoleFor: TeamMember?
    @State private var needsYouCollapsed = false
    /// A thread whose holder is still at work, waiting for "Mark as Done Anyway".
    @State private var confirmDone: TeamThread?
    /// An action the bridge refused, said in an alert.
    @State private var problem: String?
    private var team: TeamModel { .shared }

    private var selectedThreadID: String? { navigation.selectedThreadID }
    private var showingThread: Bool { selectedThreadID != nil && navigation.teamTab != .schedules }
    /// Horizontal swimlanes when the board is wide enough; stacked lanes only when the whole window is narrow.
    private var narrowBoard: Bool { detailWidth < 680 }

    /// The thread currently driving cross-lane linkage highlights (hovered card or hovered Needs You alert).
    private func focusThread(in b: TeamBoard) -> TeamThread? {
        if let id = highlightedThread ?? hoveredCard { return b.thread(id) }
        return nil
    }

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
        .background { SpaceBackground() }
        .navigationTitle(showingThread ? threadTitle(board) : navigationTitle)
        .navigationSubtitle(showingThread ? threadSubtitle(board) : summary(board))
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
                    .help(Text("Start a new thread, schedule a run, or adjust automatic hand-overs"))
                }
            }
        }
        .sheet(isPresented: $showNew) { TeamNewThreadSheet(members: board.members, initialAgent: newThreadAgent) }
        .sheet(item: $scheduleEditor) { e in TeamScheduleSheet(editor: e, members: board.members) }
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

    private var navigationTitle: LocalizedStringKey {
        switch navigation.teamTab {
        case .board: "Team"
        case .schedules: "Schedules"
        case .done: "Done Today"
        }
    }

    private func threadTitle(_ b: TeamBoard) -> LocalizedStringKey {
        guard let t = b.thread(selectedThreadID) else { return "Team" }
        return LocalizedStringKey(stringLiteral: t.label)
    }

    private func threadSubtitle(_ b: TeamBoard) -> String {
        guard let t = b.thread(selectedThreadID) else { return "" }
        if t.merged { return String(localized: "Done") }
        guard let h = t.holder else { return String(localized: "Unassigned") }
        if t.borrowedFrom != nil { return String(localized: "\(b.name(h)) holds the baton · handed over by you") }
        return String(localized: "\(b.name(h)) holds the baton")
    }

    @ViewBuilder private func mainPane(_ board: TeamBoard) -> some View {
        switch navigation.teamTab {
        case .board:
            boardPane(board)
        case .schedules:
            TeamSchedulesTabView(board: board, edit: { scheduleEditor = $0 }, openThread: { navigation.openThread($0) }, act: act)
        case .done:
            doneTabPane(board)
        }
    }

    private func openNewThread(agent: String?) {
        newThreadAgent = agent
        showNew = true
    }

    // MARK: - Board Pane

    private func boardPane(_ board: TeamBoard) -> some View {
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

    private func orbitProposalBinding(for agent: String) -> Binding<TeamHandover?> {
        Binding(get: { orbitProposal?.to == agent ? orbitProposal : nil },
                set: { if $0 == nil, orbitProposal?.to == agent { orbitProposal = nil } })
    }

    private func cardProposalBinding(for threadID: String) -> Binding<TeamHandover?> {
        Binding(get: { cardProposal?.thread == threadID ? cardProposal : nil },
                set: { if $0 == nil, cardProposal?.thread == threadID { cardProposal = nil } })
    }

    // MARK: - Done Tab

    private func doneTabPane(_ b: TeamBoard) -> some View {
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
    private func markDone(_ t: TeamThread) {
        if t.running || t.handoff != nil { confirmDone = t } else { act { try await team.markDone(t.id) } }
    }

    /// Concise subtitle for the active tab (empty on tabs where the title speaks for itself).
    private func summary(_ b: TeamBoard) -> String {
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

    private func needsYouRail(_ b: TeamBoard) -> some View {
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
                            .transition(Motion.pop)
                    }
                    ForEach(b.approvals) { t in
                        TeamApprovalCard(thread: t, board: b, openThread: { navigation.openThread(t.id) })
                            .onHover { inside in highlight(t.id, inside: inside) }
                            .transition(Motion.pop)
                    }
                    ForEach(b.stopped) { t in
                        stoppedCard(t, b)
                            .onHover { inside in highlight(t.id, inside: inside) }
                            .transition(Motion.pop)
                    }
                    ForEach(b.unassigned) { t in
                        unassignedCard(t, b)
                            .modifier(CardMotion(id: t.id, namespace: cards, enabled: !reduceMotion))
                            .onHover { inside in highlight(t.id, inside: inside) }
                            .transition(Motion.pop)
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

    private func highlight(_ threadID: String?, inside: Bool) {
        guard let threadID else { return }
        withAnimation(Motion.quick) {
            if inside { highlightedThread = threadID }
            else if highlightedThread == threadID { highlightedThread = nil }
        }
    }

    /// A thread whose holder stopped while nobody drives it (it moved on its own, or a schedule started it).
    private func stoppedCard(_ t: TeamThread, _ b: TeamBoard) -> some View {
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

    private func unassignedCard(_ t: TeamThread, _ b: TeamBoard) -> some View {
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

    // MARK: - Active Mission Deck (replaces empty swimlanes with focused instrument cards)

    private func orderedThreads(_ b: TeamBoard) -> [TeamThread] {
        let now = Date()
        let active = b.open.filter { t in
            guard let f = filterAgent else { return true }
            return t.holder == f || t.participants.contains(f)
        }
        return active.sorted { a, c in
            let aUrgent = a.approval != nil || a.waiting || a.flag(now: now) != nil
            let cUrgent = c.approval != nil || c.waiting || c.flag(now: now) != nil
            if aUrgent != cUrgent { return aUrgent }
            if a.running != c.running { return a.running }
            if (a.handoff != nil) != (c.handoff != nil) { return a.handoff != nil }
            return a.heldSince > c.heldSince
        }
    }

    @ViewBuilder private func missionDeck(_ b: TeamBoard) -> some View {
        let items = orderedThreads(b)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(filterAgent.map { String(localized: "Threads with \(b.name($0))") } ?? String(localized: "Active Missions"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                Text("\(items.count)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.bgSunken, in: .capsule)
                Spacer()
                if filterAgent != nil {
                    Button("Show All") { withAnimation(Motion.quick) { filterAgent = nil } }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 2)

            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: filterAgent == nil ? "sparkles" : "line.3.horizontal.decrease.circle")
                        .font(.title2)
                        .foregroundStyle(Theme.textTertiary)
                    Text(filterAgent == nil ? "All agents are standing by" : "No active threads for \(b.name(filterAgent))")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 10) {
                        if filterAgent != nil {
                            Button("Show All") { withAnimation(Motion.quick) { filterAgent = nil } }
                                .buttonStyle(.glass)
                        }
                        Button("New Thread…") { openNewThread(agent: filterAgent) }
                            .buttonStyle(.glassProminent)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .background(Theme.bgSunken.opacity(0.45), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 340, maximum: 540), spacing: 14, alignment: .top)],
                    alignment: .leading,
                    spacing: 14
                ) {
                    ForEach(items) { t in
                        card(t, b)
                            .modifier(CardMotion(id: t.id, namespace: cards, enabled: !reduceMotion))
                            .transition(Motion.pop)
                    }
                }
            }
        }
    }

    // MARK: - Instrument Thread Card

    private func card(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let flag = t.flag(now: Date())
        let isHovered = hoveredCard == t.id
        let isAlertLinked = highlightedThread == t.id
        let holderAura = t.holder.map { AgentAura.color(for: $0) } ?? Theme.accent
        let accentColor: Color = {
            if t.approval != nil || t.waiting || flag != nil || isAlertLinked { return Theme.attention }
            return holderAura
        }()
        let others = b.members.filter { $0.id != t.holder }

        // a plain view, not a button: a Mac button takes the mouse-down a drag starts with
        return VStack(alignment: .leading, spacing: 0) {
            // Top branded aura bar
            Group {
                if let holder = t.holder {
                    AgentAura.gradient(for: holder)
                        .opacity(t.running || t.handoff != nil || isHovered ? 0.95 : 0.45)
                } else {
                    LinearGradient(colors: [Theme.attention, Theme.attention.opacity(0.4)], startPoint: .leading, endPoint: .trailing)
                }
            }
            .frame(height: 2.5)

            VStack(alignment: .leading, spacing: 9) {
                // Row 1: Ref + Title + Flag + Mark Done on hover
                HStack(spacing: 6) {
                    if let ref = t.ref {
                        Text(verbatim: ref)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(holderAura)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(holderAura.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    if t.scheduled {
                        Image(systemName: "clock")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .help(Text("Started by a schedule"))
                            .accessibilityLabel(Text("Started by a schedule"))
                    }
                    Text(verbatim: t.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let flag {
                        TeamFlagBadge(flag: flag)
                    }
                    if isHovered {
                        Button { markDone(t) } label: {
                            Image(systemName: "checkmark.circle")
                                .font(.callout)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(Text("Mark as Done"))
                        .transition(.opacity)
                    }
                }

                // Row 2: Branded Relay Chain
                TeamRelayChain(thread: t, board: b)

                // Row 3: Embedded Console Ticker / Live Telemetry / Step
                stepLine(t, b)

                if let error = t.error, t.handoff == nil {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                        .transition(Motion.reveal)
                }

                // Row 4: Footer — hold duration + auto dots + direct 1-click Hand Over buttons
                HStack(spacing: 8) {
                    if let home = t.borrowedFrom {
                        Button {
                            cardProposal = TeamHandover(thread: t.id, to: home)
                        } label: {
                            Label("Return to \(b.name(home))", systemImage: "arrow.uturn.backward")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(AgentAura.color(for: home))
                        }
                        .buttonStyle(.plain)
                        .disabled(t.handoff != nil)
                        Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { tl in
                        Text("held \(heldText(t.heldSince, now: tl.date))")
                            .monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if t.auto > 0 && b.autoLimit > 0 {
                        TeamAutoDots(used: t.auto, limit: b.autoLimit)
                    }
                    Spacer(minLength: 4)
                    if !others.isEmpty && t.handoff == nil {
                        HStack(spacing: 4) {
                            Text("Hand to")
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                            ForEach(others) { target in
                                Button {
                                    previewHandOver = nil
                                    cardProposal = TeamHandover(thread: t.id, to: target.id)
                                } label: {
                                    AgentIcon(agent: target.id, size: 14)
                                        .frame(width: 24, height: 22)
                                        .background(AgentAura.color(for: target.id).opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(AgentAura.color(for: target.id).opacity(0.35), lineWidth: 0.75)
                                        }
                                }
                                .buttonStyle(.pressable)
                                .help(Text("Hand over to \(target.name)"))
                                .onHover { inside in
                                    withAnimation(Motion.quick) {
                                        if inside, let from = t.holder {
                                            previewHandOver = (from: from, to: target.id)
                                        } else if previewHandOver?.to == target.id && previewHandOver?.from == t.holder {
                                            previewHandOver = nil
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .font(.caption2)
                .lineLimit(1)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(isHovered ? Theme.bgRaised : Theme.bgRaised.opacity(0.86))
                if t.running || isHovered {
                    LinearGradient(
                        colors: [accentColor.opacity(isHovered ? 0.11 : 0.06), .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(
                    isAlertLinked ? Theme.attention :
                    isHovered ? accentColor.opacity(0.55) :
                    (flag != nil || t.approval != nil) ? Theme.attention.opacity(0.45) :
                    Theme.hairline,
                    lineWidth: (isHovered || isAlertLinked) ? 1.25 : 1
                )
        }
        .shadow(color: isHovered ? accentColor.opacity(0.14) : .clear, radius: 12, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .onTapGesture { navigation.openThread(t.id) }
        .onHover { inside in
            withAnimation(Motion.quick) {
                hoveredCard = inside ? t.id : (hoveredCard == t.id ? nil : hoveredCard)
                if !inside && previewHandOver?.from == t.holder { previewHandOver = nil }
            }
        }
        .accessibilityAddTraits(.isButton)
        .draggable(t.id)
        .contextMenu { handOverMenu(t, b) }
        .popover(item: cardProposalBinding(for: t.id), arrowEdge: .bottom) { h in
            if let to = b.member(h.to) {
                TeamHandoverPopover(thread: t, to: to, fromName: t.holder.map { b.name($0) }, fresh: h.fresh) { q, folder in
                    try await team.handOver(h.thread, to: h.to, question: q, folder: folder, fresh: h.fresh)
                    cardProposal = nil
                } cancel: { cardProposal = nil }
            }
        }
        .accessibilityAction(named: Text("Hand Over")) {
            if let to = b.members.first(where: { $0.id != t.holder })?.id { cardProposal = TeamHandover(thread: t.id, to: to) }
        }
    }

    /// Embedded console ticker for active/handoff work, or crisp status inset for waiting threads.
    @ViewBuilder private func stepLine(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let aura = t.holder.map { AgentAura.color(for: $0) } ?? Theme.accent
        Group {
            if case .writing(let from, _)? = t.handoff {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.fill")
                        .font(.caption2)
                        .foregroundStyle(AgentAura.color(for: from))
                    Text("Writing handoff note (\(b.name(from)))…")
                        .font(Theme.mono)
                        .foregroundStyle(Theme.textPrimary)
                        .shimmer()
                    Spacer(minLength: 4)
                    Button("Stop") { act { try await team.cancelHandOver(t.id) } }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.danger)
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                .background(Theme.codeBg.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(AgentAura.color(for: from).opacity(0.35)) }
            } else if let a = t.approval {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                    Text("Hand-over to \(b.name(a.to)) awaits approval")
                        .foregroundStyle(Theme.attention)
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.attention.opacity(0.09), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            } else if t.running, let holder = t.holder {
                TeamCardLiveLine(sessionID: t.sessions[holder], agent: holder, fallback: t.step.isEmpty ? String(localized: "Working…") : t.step)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Theme.codeBg.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(aura.opacity(0.28)) }
            } else if case .handOver(let to)? = t.next {
                Label("Hands to \(b.name(to)) when this turn ends", systemImage: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(AgentAura.color(for: to))
            } else if t.next == .finish {
                Label("Finishes when this turn ends", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            } else if t.step.isEmpty {
                Text("Waiting for you")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text(verbatim: t.step)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    /// Hand Back first when it is borrowed, then every other agent (the usual one marked), then the thread itself.
    @ViewBuilder private func handOverMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if t.handoff != nil {
            Button("Stop Hand-Over", systemImage: "stop.circle") { act { try await team.cancelHandOver(t.id) } }
        }
        if let home = t.borrowedFrom, t.handoff == nil {
            Button("Hand Back to \(b.name(home))", systemImage: "arrow.uturn.backward") { cardProposal = TeamHandover(thread: t.id, to: home) }
        }
        if let holder = t.holder, t.handoff == nil, t.sessions[holder] != nil || team.isSample {
            Button("Continue in New Conversation", systemImage: "plus.bubble") { cardProposal = TeamHandover(thread: t.id, to: holder, fresh: true) }
        }
        Menu("Hand Over To") {
            ForEach(b.members.filter { $0.id != t.holder }) { m in
                Button { cardProposal = TeamHandover(thread: t.id, to: m.id) } label: {
                    if t.usual == m.id { Text("\(m.name) (usual)") } else { Text(verbatim: m.name) }
                }
            }
        }
        .disabled(t.handoff != nil)
        Divider()
        Button("Open Thread", systemImage: "text.bubble") { navigation.openThread(t.id) }
        if let holder = t.holder, let sid = t.sessions[holder] {
            Button("Open \(b.name(holder))’s Standalone Chat", systemImage: "bubble.left") { navigation.selection = sid }
        }
        Button("Mark as Done", systemImage: "checkmark.circle") { markDone(t) }
    }

    /// Runs an action on the bridge; a refusal is said in an alert.
    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}

// MARK: - Relay Chain, Live Telemetry & Auto Dots

/// Visualizes how a thread travels between agents: past participants → current holder (with live dot) ⇢ next hop.
struct TeamRelayChain: View {
    let thread: TeamThread
    let board: TeamBoard
    var compact = false

    /// Ordered trail ending at the current holder (if any).
    private var trail: [String] {
        var list = thread.participants.filter { $0 != thread.holder }
        if let h = thread.holder { list.append(h) }
        return list
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(trail.enumerated()), id: \.offset) { idx, agent in
                let isHolder = agent == thread.holder
                if idx > 0 {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: agent, size: isHolder ? 13 : 11)
                    if isHolder && !compact {
                        Text(verbatim: board.name(agent))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if thread.running && thread.handoff == nil {
                            Circle().fill(Theme.running).frame(width: 5, height: 5)
                        } else if thread.waiting || thread.approval != nil {
                            Circle().fill(Theme.attention).frame(width: 5, height: 5)
                        }
                    }
                }
                .padding(.horizontal, isHolder ? 7 : 3)
                .padding(.vertical, 2.5)
                .background {
                    if isHolder {
                        Capsule().fill(AgentAura.color(for: agent).opacity(0.16))
                    } else {
                        Capsule().fill(Theme.bgSunken.opacity(0.75))
                    }
                }
                .overlay {
                    if isHolder {
                        Capsule().strokeBorder(AgentAura.color(for: agent).opacity(0.45), lineWidth: 0.75)
                    }
                }
                .opacity(isHolder ? 1 : 0.68)
                .help(Text(isHolder ? "\(board.name(agent)) (holding)" : "\(board.name(agent)) (participated)"))
            }

            if let a = thread.approval {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.attention)
                HStack(spacing: 3) {
                    AgentIcon(agent: a.to, size: 11)
                    Image(systemName: "hand.raised.fill").font(.system(size: 8)).foregroundStyle(Theme.attention)
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Theme.attention.opacity(0.14), in: .capsule)
                .help(Text("Awaiting approval to hand over to \(board.name(a.to))"))
            } else if case .handOver(let to)? = thread.next {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                AgentIcon(agent: to, size: 11)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay {
                        Capsule().strokeBorder(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                    .help(Text("Will hand over to \(board.name(to)) when this turn ends"))
            } else if thread.next == .finish {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.success)
                    .help(Text("Will finish when this turn ends"))
            }

            Spacer(minLength: 4)

            if thread.round > 1 {
                Text("↻ R\(thread.round)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(thread.round >= 3 ? Theme.attention : Theme.textSecondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background((thread.round >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                    .help(Text("Review round \(thread.round)"))
            }
        }
    }
}

/// Tiny dot gauge showing automatic hand-overs used out of the board's limit (e.g., ●●○○○○ 2/6).
struct TeamAutoDots: View {
    let used: Int
    let limit: Int

    var body: some View {
        let slots = min(limit, 8)
        let warn = used >= max(1, limit - 1)
        HStack(spacing: 2.5) {
            ForEach(0..<slots, id: \.self) { i in
                Circle()
                    .fill(i < used ? (warn ? Theme.attention : Theme.accent) : Theme.textTertiary.opacity(0.3))
                    .frame(width: 4.5, height: 4.5)
            }
            Text("\(used)/\(limit)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(warn ? Theme.attention : Theme.textTertiary)
        }
        .help(Text("\(used) of \(limit) automatic hand-overs in a row before asking for approval"))
    }
}

/// Live telemetry line on a running board card: follows the active conversation's live step and timer.
struct TeamCardLiveLine: View {
    let sessionID: String?
    let agent: String
    let fallback: String

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(Self.liveLine)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt

        let aura = AgentAura.color(for: agent)
        HStack(spacing: 6) {
            Text(verbatim: "❯")
                .font(Theme.mono.weight(.bold))
                .foregroundStyle(aura)
            Text(verbatim: live ?? fallback)
                .font(Theme.mono)
                .foregroundStyle(Theme.codeInk)
                .lineLimit(1)
                .truncationMode(.middle)
                .shimmer()
            Spacer(minLength: 4)
            if let started {
                Text(started, style: .timer)
                    .font(Theme.monoSmall)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
            } else {
                ActivitySpinner(size: 10, color: aura)
            }
        }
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

/// Inline popover to set a local custom role label for an agent (e.g., "Backend & API", "Design & SFX").
private struct TeamMemberRolePopover: View {
    let member: TeamMember
    var dismiss: () -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                AgentIcon(agent: member.id, size: 16)
                Text("Role for \(member.name)").font(.headline)
            }
            TextField("e.g. Backend, Review, UI & SFX", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                if !TeamModel.shared.customRoles[member.id, default: ""].isEmpty {
                    Button("Clear") {
                        TeamModel.shared.setRole("", for: member.id)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { text = TeamModel.shared.role(for: member) }
    }

    private func save() {
        TeamModel.shared.setRole(text, for: member.id)
        dismiss()
    }
}

/// "12m", "1h": minutes at least, one unit.
func heldText(_ since: Date, now: Date) -> String {
    let s = max(60, Int64(now.timeIntervalSince(since)))
    return Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 1))
}

/// A thread keeps its identity across lanes, so moving it slides it there (a cross-fade with Reduce Motion).
private struct CardMotion: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.matchedGeometryEffect(id: id, in: namespace) } else { content }
    }
}

/// An agent's state as a symbol and a word.
struct TeamPresenceLabel: View {
    let presence: TeamPresence

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).contentTransition(.symbolEffect(.replace))
            text.lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint)
        .animation(Motion.quick, value: presence)
    }

    private var symbol: String {
        switch presence {
        case .working: "circle.fill"
        case .idle: "moon"
        case .waitingForYou: "hand.raised.fill"
        case .nextRun: "clock"
        case .offline: "bolt.horizontal.circle"
        }
    }

    private var tint: Color {
        switch presence {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        case .offline: Theme.textTertiary
        default: Theme.textSecondary
        }
    }

    private var text: Text {
        switch presence {
        case .working: Text("Working")
        case .idle: Text("Idle")
        case .waitingForYou: Text("Waiting")
        case .nextRun(let d): Text("Next \(d.formatted(date: .omitted, time: .shortened))")
        case .offline: Text("Offline")
        }
    }
}

struct TeamFlagBadge: View {
    let flag: TeamFlag
    var body: some View {
        Group {
            switch flag {
            case .looping: Text("Looping")
            case .stalled: Text("Stalled")
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(Theme.attention)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(Theme.attention.opacity(0.12), in: .capsule)
    }
}

/// A hand-over an agent asked for that waits for you: let it go ahead, give it to another agent instead, or keep it
/// with the agent that asked (which then waits for you). Its handoff note can be read before you decide.
struct TeamApprovalCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var openThread: (() -> Void)? = nil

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
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(2)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text("\(board.name(a.from)) → \(board.name(a.to)) · \(thread.label)")
                                    .font(.callout.weight(.semibold))
                                    .lineLimit(2)
                            }
                        }
                        reason(a)
                            .font(.caption)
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
                    Menu {
                        ForEach(board.members.filter { $0.id != a.to }) { m in
                            Button("Hand to \(m.name) Instead") { approve(m.id) }
                        }
                    } label: {
                        Text("Approve")
                    } primaryAction: {
                        approve(a.to)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(busy)
                    .popover(isPresented: Binding(get: { folderFor != nil }, set: { if !$0 { folderFor = nil } }), arrowEdge: .bottom) {
                        if let agent = folderFor { folderPrompt(agent) }
                    }
                }
                if !a.question.isEmpty {
                    Text(verbatim: a.question)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                }
                DisclosureGroup("Handoff Note", isExpanded: $showNote) {
                    MarkdownView(text: a.note)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.caption)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .transition(Motion.reveal)
                }
            }
            .padding(10)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.attention.opacity(0.5)) }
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
                .font(.caption)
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
    @Environment(MacNavigation.self) private var navigation

    var body: some View {
        HStack(spacing: 10) {
            AgentIcon(agent: prompt.agent, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: board.name(prompt.agent) + " " + prompt.text).font(.callout.weight(.semibold)).lineLimit(2)
                HStack(spacing: 4) {
                    if let t = board.thread(prompt.thread) { Text(verbatim: t.label + " ·") }
                    else if let c = prompt.conversation { Text(verbatim: c + " ·") }
                    TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Waiting \(heldText(prompt.since, now: tl.date))") }
                }
                .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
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
        .padding(10)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.attention.opacity(0.5)) }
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

/// Starts a thread: a new conversation of one agent's, or one you already have.
struct TeamNewThreadSheet: View {
    let members: [TeamMember]
    var initialAgent: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation

    @State private var agent = ""
    @State private var existing: String?
    @State private var folder = ""
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?

    /// That agent's conversations not in a thread yet, newest first.
    private var conversations: [SessionSummary] {
        model.sessions.filter { $0.agent == agent && $0.thread == nil }.prefix(30).map { $0 }
    }

    private var ready: Bool {
        !agent.isEmpty && !busy && (existing != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Agent", selection: $agent) {
                    ForEach(members) { m in
                        Label { Text(verbatim: m.name) } icon: { AgentIcon(agent: m.id, size: 14) }.tag(m.id)
                    }
                }
                Picker("Start From", selection: $existing) {
                    Text("A New Conversation").tag(String?.none)
                    if !conversations.isEmpty {
                        Divider()
                        ForEach(conversations) { s in Text(verbatim: s.displayTitle).tag(Optional(s.id)) }
                    }
                }
                if existing == nil {
                    TextField("Folder", text: $folder)
                }
                if existing == nil {
                    // its own section, full width and leading: a grouped form right-aligns a field beside its label
                    Section("Message") {
                        TextField("Message", text: $text, prompt: Text("What should it work on?"), axis: .vertical)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .lineLimit(4...10)
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Thread")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") { start() }
                        .disabled(!ready)
                }
            }
        }
        .frame(minWidth: 440, minHeight: 320)
        .onAppear { if agent.isEmpty { pick(initialAgent ?? members.first?.id ?? "") } }
        .onChange(of: agent) { _, a in pick(a) }
    }

    /// The agent's most recent folder, or its home.
    private func pick(_ a: String) {
        agent = a
        existing = nil
        folder = model.sessions.first { $0.agent == a && !$0.cwd.isEmpty }?.cwd ?? members.first { $0.id == a }?.home ?? ""
    }

    private func start() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let tid = try await TeamModel.shared.start(agent: agent, folder: existing == nil ? folder : nil, text: existing == nil ? text : "", sessionId: existing)
                dismiss()
                if let tid { navigation.openThread(tid) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Sidebar

/// The sidebar's Team Command Center row. Active Threads live in their own Section in SessionListView so List owns
/// each Section directly (preventing macOS NSOutlineView multi-section overlap glitches).
struct TeamSidebarSection: View {
    private var team: TeamModel { .shared }

    var body: some View {
        let board = team.board
        let runningCount = board.open.filter(\.running).count

        Section {
            HStack(spacing: 8) {
                Label {
                    HStack(spacing: 6) {
                        Text("Team")
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        if team.isSample {
                            Text("Sample")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Theme.bgSunken, in: .capsule)
                        }
                    }
                } icon: {
                    Image(systemName: "person.3")
                }
                Spacer(minLength: 4)
                if runningCount > 0 && board.needsYouCount == 0 {
                    HStack(spacing: 4) {
                        ActivitySpinner(size: 11, color: Theme.running)
                        Text("\(runningCount)")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .badge(board.needsYouCount)
            .tag(MacNavigation.teamTag)
        }
    }
}

struct SidebarThreadRow: View {
    let thread: TeamThread
    let board: TeamBoard
    @Environment(\.backgroundProminence) private var prominence
    private var onAccent: Bool { prominence == .increased }

    var body: some View {
        HStack(spacing: 7) {
            if let h = thread.holder {
                AgentIcon(agent: h, size: 14)
            } else {
                Image(systemName: "tray")
                    .font(.caption)
                    .foregroundStyle(onAccent ? .white.opacity(0.85) : Theme.textSecondary)
                    .frame(width: 14)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: thread.label)
                    .font(.callout.weight(.medium))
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
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            statusDot
                .frame(width: 14, height: 14)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var statusDot: some View {
        if thread.approval != nil || thread.waiting || board.prompts.contains(where: { $0.thread == thread.id }) {
            Circle()
                .fill(onAccent ? .white : Theme.attention)
                .frame(width: 7, height: 7)
        } else if thread.running || thread.handoff != nil {
            ActivitySpinner(size: 12, color: onAccent ? .white.opacity(0.85) : Theme.running)
        }
    }
}
