#if os(iOS)
import SwiftUI

// The iPhone's Team tab: Board / Schedules / Done under one stable title. The board is phone-first: a horizontal
// strip of agents (tap to filter), what needs you (answerable in place), then the open threads as full-width cards
// with native swipes (trailing: Mark as Done with Undo; leading: Hand Over) and a context menu. Sheets replace the
// Mac's popovers. Nothing here is hover-only.

enum IOSTeamSegment: Hashable { case board, schedules, done }

/// A thread just marked done from the board, while its Undo is offered.
struct IOSTeamUndo: Equatable {
    let id: String
    let title: String
    let token = UUID()
}

struct IOSTeamHomeView: View {
    @Environment(AppModel.self) var model
    @Environment(\.undoManager) var undoManager
    @Binding var showSettings: Bool
    var openThread: (String) -> Void
    var openSession: (String) -> Void

    @State var segment: IOSTeamSegment = .board
    @State var search = ""
    @State var filterAgent: String?
    @State var needsYouCollapsed = false
    @State var handOver: IOSTeamHandoverMode?
    @State var newThread: IOSTeamNewThreadRequest?
    @State var scheduleEditor: TeamScheduleEditor?
    @State var showStanding = false
    @State var roleFor: TeamMember?
    @State var approvalFolder: IOSTeamApprovalFolderRequest?
    /// A thread whose holder is still at work, waiting for "Mark as Done Anyway".
    @State var confirmDone: TeamThread?
    @State var undo: IOSTeamUndo?
    /// Board actions that failed, on the card they are about.
    @State var cardErrors: [String: String] = [:]
    @State var menuError: String?
    var team: TeamModel { .shared }

    var boardReady: Bool { model.teamSupported || team.forcesSample }


    init(
        showSettings: Binding<Bool>,
        openThread: @escaping (String) -> Void,
        openSession: @escaping (String) -> Void
    ) {
        self._showSettings = showSettings
        self.openThread = openThread
        self.openSession = openSession
    }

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

    @ViewBuilder func content(_ b: TeamBoard) -> some View {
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

    @ViewBuilder func segmentContent(_ b: TeamBoard) -> some View {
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

    var segmentPicker: some View {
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

    func summary(_ b: TeamBoard) -> String {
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

    @ToolbarContentBuilder func toolbar(_ b: TeamBoard) -> some ToolbarContent {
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

    func matches(_ t: TeamThread, _ b: TeamBoard) -> Bool {
        guard !search.isEmpty else { return true }
        return t.title.localizedCaseInsensitiveContains(search) || (t.ref ?? "").localizedCaseInsensitiveContains(search)
            || t.step.localizedCaseInsensitiveContains(search) || b.name(t.holder).localizedCaseInsensitiveContains(search)
    }

    /// Flagged and waiting first, then running, then handing off, then the newest.
    func orderedThreads(_ b: TeamBoard) -> [TeamThread] {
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

    func boardList(_ b: TeamBoard) -> some View {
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
            if let msg = team.boardError {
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

    @ViewBuilder func emptyBoard(_ b: TeamBoard) -> some View {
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
