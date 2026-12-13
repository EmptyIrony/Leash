#if os(iOS)
import SwiftUI

// The iPhone's Team tab: Board / Schedules / Done under one stable title. The board is phone-first: a horizontal
// strip of agents (tap to filter), what needs you (answerable in place), then the open threads as full-width cards
// with native swipes (trailing: Mark as Done with Undo; leading: Hand Over) and a context menu. Sheets replace the
// Mac's popovers. Nothing here is hover-only.

enum IOSTeamSegment: Hashable { case board, schedules, done }

/// A thread just marked done from the board, while its Undo is offered.
private struct IOSTeamUndo: Equatable {
    let id: String
    let title: String
    let token = UUID()
}

struct IOSTeamHomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Binding var showSettings: Bool
    var openThread: (String) -> Void
    var openSession: (String) -> Void

    @State private var segment: IOSTeamSegment = .board
    @State private var search = ""
    @State private var filterAgent: String?
    @State private var needsYouCollapsed = false
    @State private var handOver: IOSTeamHandoverMode?
    @State private var newThread: IOSTeamNewThreadRequest?
    @State private var scheduleEditor: TeamScheduleEditor?
    @State private var showStanding = false
    @State private var roleFor: TeamMember?
    @State private var approvalFolder: IOSTeamApprovalFolderRequest?
    /// A thread whose holder is still at work, waiting for "Mark as Done Anyway".
    @State private var confirmDone: TeamThread?
    @State private var undo: IOSTeamUndo?
    /// Board actions that failed, on the card they are about.
    @State private var cardErrors: [String: String] = [:]
    @State private var menuError: String?
    private var team: TeamModel { .shared }

    private var boardReady: Bool { model.teamSupported || team.forcesSample }

    var body: some View {
        let b = team.board
        content(b)
            .safeAreaBar(edge: .top, spacing: 0) {
                if boardReady { segmentPicker }
            }
            .overlay(alignment: .bottom) { undoPill }
            .navigationTitle("Team")
            .navigationSubtitle(summary(b))
            .inlineNavigationTitle()
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search threads"))
            .toolbar { toolbar(b) }
            .refreshable { await model.refreshTeamBoard() }
            .sheet(item: $handOver) { mode in
                IOSTeamHandoverSheet(mode: mode) { tid in
                    if case .escalate = mode { openThread(tid) }
                }
            }
            .sheet(item: $newThread) { req in
                IOSTeamNewThreadSheet(members: b.members, initialAgent: req.agent) { tid in
                    // one motion, as a new conversation: the thread is pushed under the sheet, then the sheet slides away
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { openThread(tid) }
                    newThread = nil
                }
            }
            .sheet(item: $scheduleEditor) { e in IOSTeamScheduleSheet(editor: e, members: b.members) }
            .sheet(isPresented: $showStanding) { IOSTeamStandingSheet(members: b.members, standing: b.standing) }
            .sheet(item: $roleFor) { m in IOSTeamRoleSheet(member: m) }
            .sheet(item: $approvalFolder) { req in
                IOSTeamRemoteFolderSheet(member: req.member, confirmTitle: "Approve") { folder in
                    try await team.approve(req.threadID, to: req.overrideTarget, folder: folder)
                }
            }
            .confirmationDialog(Text("\(b.name(confirmDone?.holder)) is still working on it"),
                                isPresented: Binding(get: { confirmDone != nil }, set: { if !$0 { confirmDone = nil } }),
                                titleVisibility: .visible, presenting: confirmDone) { t in
                Button("Mark as Done Anyway") { finish(t, undoable: false) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its conversation keeps going; the thread only leaves the board. You can reopen it from Done.")
            }
            .onAppear { team.appeared() }
            .onDisappear { team.disappeared() }
            .onChange(of: segment) { _, _ in Haptics.selection() }
            .animation(Motion.layout, value: segment)
            .animation(Motion.layout, value: filterAgent)
            .animation(Motion.layout, value: undo)
    }

    @ViewBuilder private func content(_ b: TeamBoard) -> some View {
        if !model.teamSupported && !team.forcesSample {
            // the tabs come from the last bridge; this launch's has not said yet whether it keeps threads
            ContentUnavailableView {
                Label("Connecting…", systemImage: "person.3")
            } description: {
                Text("The Team board appears once the bridge is connected.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { SpaceBackground() }
        } else {
            segmentContent(b)
        }
    }

    @ViewBuilder private func segmentContent(_ b: TeamBoard) -> some View {
        switch segment {
        case .board:
            boardList(b)
        case .schedules:
            IOSTeamSchedulesList(board: b, search: search, edit: { scheduleEditor = $0 }, openThread: openThread)
                .scrollContentBackground(.hidden)
                .background { SpaceBackground() }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        case .done:
            doneList(b)
        }
    }

    // MARK: Chrome

    private var segmentPicker: some View {
        Picker("View", selection: $segment) {
            Text("Board").tag(IOSTeamSegment.board)
            Text("Schedules").tag(IOSTeamSegment.schedules)
            Text("Done").tag(IOSTeamSegment.done)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func summary(_ b: TeamBoard) -> String {
        switch segment {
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

    @ToolbarContentBuilder private func toolbar(_ b: TeamBoard) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showSettings = true } label: { ConnectionDot() }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if !team.isSample {
                    Picker(selection: Binding(get: { b.autoLimit }, set: { n in setAutoLimit(n) })) {
                        Text("Ask Every Time").tag(0)
                        ForEach([3, 6, 10, 20], id: \.self) { n in Text("Up to \(n) in a Row").tag(n) }
                    } label: {
                        Label("Automatic Hand-Overs", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .pickerStyle(.menu)
                    Button { showStanding = true } label: { Label("Standing Instructions…", systemImage: "text.badge.checkmark") }
                }
                Button { scheduleEditor = .new(agent: filterAgent) } label: { Label("New Schedule…", systemImage: "clock") }
                if team.isSample {
                    Divider()
                    Button { team.replay() } label: { Label("Replay Sample", systemImage: "arrow.clockwise") }
                }
                if let menuError {
                    Divider()
                    Text(verbatim: menuError)
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuOrder(.fixed)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                if segment == .schedules { scheduleEditor = .new(agent: filterAgent) } else { newThread = IOSTeamNewThreadRequest(agent: filterAgent) }
            } label: {
                Label(segment == .schedules ? LocalizedStringKey("New Schedule") : LocalizedStringKey("New Thread"), systemImage: "plus")
            }
            .disabled(!team.isSample && !model.isConnected)
        }
    }

    // MARK: Board

    private func matches(_ t: TeamThread, _ b: TeamBoard) -> Bool {
        guard !search.isEmpty else { return true }
        return t.title.localizedCaseInsensitiveContains(search) || (t.ref ?? "").localizedCaseInsensitiveContains(search)
            || t.step.localizedCaseInsensitiveContains(search) || b.name(t.holder).localizedCaseInsensitiveContains(search)
    }

    /// Flagged and waiting first, then running, then handing off, then the newest.
    private func orderedThreads(_ b: TeamBoard) -> [TeamThread] {
        let now = Date()
        return b.open.filter { t in
            (filterAgent == nil || t.holder == filterAgent || t.participants.contains(filterAgent ?? "")) && matches(t, b)
        }
        .sorted { a, c in
            let aUrgent = a.approval != nil || a.waiting || a.flag(now: now) != nil
            let cUrgent = c.approval != nil || c.waiting || c.flag(now: now) != nil
            if aUrgent != cUrgent { return aUrgent }
            if a.running != c.running { return a.running }
            if (a.handoff != nil) != (c.handoff != nil) { return a.handoff != nil }
            return a.heldSince > c.heldSince
        }
    }

    private func boardList(_ b: TeamBoard) -> some View {
        let items = orderedThreads(b)
        let showNeedsYou = b.needsYouCount > 0 && search.isEmpty
        return List {
            if !team.isSample, case .failed(let msg) = model.connection {
                Label(msg, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .iosTeamCard()
                    .cardRow()
            }
            if !b.members.isEmpty && search.isEmpty {
                pulseStrip(b)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .buttonStyle(.borderless)
            }
            if showNeedsYou {
                needsYouHeader(b)
                    .cardRow()
                if !needsYouCollapsed {
                    ForEach(b.prompts) { p in
                        IOSTeamPromptCard(prompt: p, board: b) { openPrompt(p) }
                            .cardRow()
                    }
                    ForEach(b.approvals) { t in
                        IOSTeamApprovalCard(thread: t, board: b, openThread: { openThread(t.id) },
                                            requestRemoteFolder: { approvalFolder = $0 })
                            .cardRow()
                    }
                    ForEach(b.stopped) { t in
                        IOSTeamStoppedCard(thread: t, board: b) { openThread(t.id) }
                            .cardRow()
                    }
                    ForEach(b.unassigned) { t in
                        IOSTeamUnassignedCard(thread: t, board: b, open: { openThread(t.id) }) { to in
                            handOver = .assign(thread: t.id, to: to)
                        }
                        .cardRow()
                    }
                }
            }
            if !items.isEmpty || (search.isEmpty && filterAgent != nil) {
                threadsHeader(b, count: items.count)
                    .cardRow()
            }
            ForEach(items) { t in
                threadRow(t, b)
                    .cardRow()
            }
            if items.isEmpty && search.isEmpty {
                emptyBoard(b)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { SpaceBackground() }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .overlay {
            if !search.isEmpty && items.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    @ViewBuilder private func emptyBoard(_ b: TeamBoard) -> some View {
        if let f = filterAgent {
            ContentUnavailableView {
                Label("No Active Threads", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("\(b.name(f)) holds no open thread.")
            } actions: {
                Button("Show All") { filterAgent = nil }
                    .buttonStyle(.glass)
                Button("New Thread") { newThread = IOSTeamNewThreadRequest(agent: f) }
                    .buttonStyle(.glassProminent)
            }
        } else {
            ContentUnavailableView {
                Label("No Active Threads", systemImage: "person.3")
            } description: {
                Text("Start a thread to pass work between your agents.")
            } actions: {
                Button("New Thread") { newThread = IOSTeamNewThreadRequest(agent: nil) }
                    .buttonStyle(.glassProminent)
                    .disabled(!team.isSample && !model.isConnected)
            }
        }
    }

    // MARK: Agent pulse strip

    private func pulseStrip(_ b: TeamBoard) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(b.members) { m in pulseChip(m, b) }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
    }

    private func pulseChip(_ m: TeamMember, _ b: TeamBoard) -> some View {
        let presence = b.presence(of: m.id)
        let selected = filterAgent == m.id
        let lane = b.lane(m.id).count
        return Button {
            Haptics.selection()
            withAnimation(Motion.layout) { filterAgent = selected ? nil : m.id }
        } label: {
            HStack(spacing: 10) {
                AgentIcon(agent: m.id, size: 18)
                    .frame(width: 32, height: 32)
                    .background(Theme.bgSunken, in: .circle)
                    .overlay { Circle().strokeBorder(IOSTeamPresence.ring(presence), lineWidth: 1.5) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(verbatim: m.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        if m.isRemote {
                            Image(systemName: "server.rack").font(.caption2).foregroundStyle(Theme.textTertiary)
                        }
                    }
                    HStack(spacing: 4) {
                        Circle().fill(IOSTeamPresence.tint(presence)).frame(width: 5.5, height: 5.5)
                        IOSTeamPresence.text(presence)
                        if lane > 0 { Text(verbatim: "· \(lane)") }
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                }
            }
            .padding(.leading, 10).padding(.trailing, 14)
            .frame(minWidth: 112, minHeight: 54, alignment: .leading)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .fill(selected ? Theme.accent.opacity(0.10) : .clear)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.75) : Theme.hairline, lineWidth: selected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text("Shows only threads with \(m.name)"))
        .contextMenu {
            Button { newThread = IOSTeamNewThreadRequest(agent: m.id) } label: { Label("New Thread with \(m.name)…", systemImage: "plus.bubble") }
            Button { scheduleEditor = .new(agent: m.id) } label: { Label("New Schedule for \(m.name)…", systemImage: "clock") }
            Button { roleFor = m } label: { Label("Edit Role…", systemImage: "person.text.rectangle") }
            if !team.isSample {
                Button { showStanding = true } label: { Label("Standing Instructions…", systemImage: "text.badge.checkmark") }
            }
        }
    }

    // MARK: Needs you

    private func needsYouHeader(_ b: TeamBoard) -> some View {
        Button {
            Haptics.selection()
            withAnimation(Motion.disclose) { needsYouCollapsed.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                Text("Needs You").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Text("\(b.needsYouCount)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Theme.attention, in: .capsule)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .rotationEffect(.degrees(needsYouCollapsed ? -90 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .accessibilityValue(needsYouCollapsed ? Text("Collapsed") : Text("Expanded"))
    }

    private func openPrompt(_ p: TeamPrompt) {
        if let tid = p.thread { openThread(tid) } else if let sid = p.sessionId { openSession(sid) }
    }

    // MARK: Threads

    private func threadsHeader(_ b: TeamBoard, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(filterAgent.map { String(localized: "Threads with \(b.name($0))") } ?? String(localized: "Active Threads"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
            Text("\(count)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 7).padding(.vertical, 1)
                .background(Theme.bgSunken, in: .capsule)
            Spacer()
            if filterAgent != nil {
                Button("Show All") { withAnimation(Motion.layout) { filterAgent = nil } }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                    .buttonStyle(.pressable)
            }
        }
        .padding(.top, 6)
    }

    private func threadRow(_ t: TeamThread, _ b: TeamBoard) -> some View {
        IOSTeamThreadCard(thread: t, board: b, actionError: cardErrors[t.id],
                          handOver: { to in handOver = .handOver(thread: t.id, to: to) },
                          stopHandOver: { act(t.id) { try await team.cancelHandOver(t.id) } },
                          dismissError: { cardErrors[t.id] = nil })
            .onTapGesture { openThread(t.id) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text("Hand Over")) { handOver = .handOver(thread: t.id, to: nil) }
            .accessibilityAction(named: Text("Mark as Done")) { markDone(t) }
            .swipeActions(edge: .trailing, allowsFullSwipe: !t.running && t.handoff == nil) {
                Button { markDone(t) } label: { Label("Mark as Done", systemImage: "checkmark.circle.fill") }
                    .tint(Theme.success)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if t.handoff == nil && b.members.contains(where: { $0.id != t.holder }) {
                    Button { handOver = .handOver(thread: t.id, to: nil) } label: { Label("Hand Over", systemImage: "arrow.triangle.swap") }
                        .tint(Theme.accent)
                }
            }
            .contextMenu { threadMenu(t, b) }
    }

    @ViewBuilder private func threadMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if t.handoff != nil {
            Button(role: .destructive) { act(t.id) { try await team.cancelHandOver(t.id) } } label: { Label("Stop Hand-Over", systemImage: "stop.circle") }
        }
        if let home = t.borrowedFrom, t.handoff == nil {
            Button { handOver = .handOver(thread: t.id, to: home) } label: { Label("Hand Back to \(b.name(home))", systemImage: "arrow.uturn.backward") }
        }
        if t.handoff == nil && b.members.contains(where: { $0.id != t.holder }) {
            Button { handOver = .handOver(thread: t.id, to: nil) } label: { Label("Hand Over…", systemImage: "arrow.triangle.swap") }
        }
        if let holder = t.holder, t.handoff == nil, t.sessions[holder] != nil || team.isSample {
            Button { handOver = .restart(thread: t.id, agent: holder) } label: { Label("Continue in New Conversation", systemImage: "plus.bubble") }
        }
        Divider()
        Button { openThread(t.id) } label: { Label("Open Thread", systemImage: "text.bubble") }
        if let holder = t.holder, let sid = t.sessions[holder] {
            Button { openSession(sid) } label: { Label("Open \(b.name(holder))’s Live Chat", systemImage: "bubble.left") }
        }
        Button { markDone(t) } label: { Label("Mark as Done", systemImage: "checkmark.circle") }
    }

    // MARK: Done

    private func doneList(_ b: TeamBoard) -> some View {
        let done = b.done.filter { matches($0, b) }
        return List {
            ForEach(done) { t in
                doneRow(t, b)
                    .cardRow()
            }
            if done.isEmpty && search.isEmpty {
                ContentUnavailableView {
                    Label {
                        if b.doneToday > 0 { Text("Done Today: \(b.doneToday)") } else { Text("Nothing Done Yet Today") }
                    } icon: {
                        Image(systemName: "checkmark.circle")
                    }
                } description: {
                    Text("Threads marked done today show here, so one marked by mistake can be reopened.")
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { SpaceBackground() }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .overlay {
            if !search.isEmpty && done.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    private func doneRow(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let ref = t.ref {
                        Text(verbatim: ref).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.textSecondary)
                    }
                    Text(verbatim: t.title).font(.body.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                }
                IOSTeamRelayChain(thread: t, board: b, compact: true)
                if let e = cardErrors[t.id] {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.danger).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button("Reopen") { reopen(t) }
                .buttonStyle(.glass)
                .controlSize(.small)
                .frame(minHeight: 44)
        }
        .padding(14)
        .iosTeamCard()
        .onTapGesture { openThread(t.id) }
        .accessibilityAddTraits(.isButton)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button { reopen(t) } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle.fill") }
                .tint(Theme.accent)
        }
    }

    // MARK: Undo pill (kubai 016: do it at once, offer Undo)

    @ViewBuilder private var undoPill: some View {
        if let u = undo {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                Text("Marked “\(u.title)” as done")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button { undoDone(u) } label: {
                    Text("Undo").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            .padding(.leading, 16).padding(.trailing, 8)
            .frame(minHeight: 50)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(Motion.pop)
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: Text("Undo")) { undoDone(u) }
        }
    }

    // MARK: Actions

    /// Mark as done: an idle thread at once with Undo; one whose holder is still at work asks first.
    private func markDone(_ t: TeamThread) {
        if t.running || t.handoff != nil { confirmDone = t } else { finish(t, undoable: true) }
    }

    private func finish(_ t: TeamThread, undoable: Bool) {
        cardErrors[t.id] = nil
        let id = t.id, title = t.label
        Task {
            do {
                try await team.markDone(id)
            } catch {
                cardErrors[id] = error.localizedDescription
                Haptics.error()
                return
            }
            Haptics.success()
            guard undoable else { return }
            let u = IOSTeamUndo(id: id, title: title)
            withAnimation(Motion.layout) { undo = u }
            AccessibilityNotification.Announcement(String(localized: "Marked as done")).post()
            undoManager?.registerUndo(withTarget: TeamModel.shared) { model in
                Task { @MainActor in try? await model.reopen(id) }
            }
            undoManager?.setActionName(String(localized: "Mark as Done"))
            try? await Task.sleep(for: AppModel.queueUndoWindow)
            if undo == u { withAnimation(Motion.layout) { undo = nil } }
        }
    }

    private func undoDone(_ u: IOSTeamUndo) {
        Haptics.selection()
        withAnimation(Motion.layout) { undo = nil }
        undoManager?.removeAllActions(withTarget: TeamModel.shared)
        act(u.id) { try await team.reopen(u.id) }
    }

    private func reopen(_ t: TeamThread) {
        Haptics.selection()
        act(t.id) { try await team.reopen(t.id) }
    }

    private func setAutoLimit(_ n: Int) {
        menuError = nil
        Task {
            do { try await team.setAutoLimit(n) } catch { menuError = error.localizedDescription; Haptics.error() }
        }
    }

    /// Runs an action on the bridge; a refusal shows on the thread's card.
    private func act(_ id: String, _ work: @escaping () async throws -> Void) {
        cardErrors[id] = nil
        Task {
            do { try await work() } catch { cardErrors[id] = error.localizedDescription; Haptics.error() }
        }
    }
}

private extension View {
    /// A full-width card row in the board's plain list: no separator, the space background through it, and borderless
    /// button style so List never hoists inner buttons or DisclosureGroups to a cell-wide tap action.
    func cardRow() -> some View {
        listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .buttonStyle(.borderless)
    }
}
#endif
