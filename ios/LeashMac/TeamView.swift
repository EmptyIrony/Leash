import SwiftUI

// The Team board: what needs you on top, then a lane per agent with the threads it holds. Roles are suggestions:
// drag a thread onto another lane (or use Hand Over To) to give it to that agent; the one holding it writes a handoff
// note first. Clicking a thread opens it. Motion: a thread moving lanes slides across the board; arrivals pop in,
// departures fade; nothing loops. The board is the bridge's (TeamModel); on the sample every action changes only the
// sample.

extension MacNavigation {
    /// The sidebar's Team row. It shares the conversation selection, so picking Team leaves the conversation and
    /// picking a conversation leaves Team.
    static let teamTag = "leash.team"
    static func isTeam(_ selection: String?) -> Bool { selection == teamTag }
}

/// Pushes a thread inside the detail column.
struct TeamThreadRoute: Hashable { let id: String }

struct TeamView: View {
    /// Opens a thread (pushed in the detail column's stack).
    var open: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var cards
    /// A drop (or a menu pick) waiting for its confirmation popover on the target lane.
    @State private var proposal: TeamHandover?
    @State private var targeted: String?
    @State private var hoveredCard: String?
    @State private var narrow = false
    @State private var showNew = false
    @State private var scheduleEditor: TeamScheduleEditor?
    @State private var showDone = false
    /// A thread whose holder is still at work, waiting for "Mark as Done Anyway".
    @State private var confirmDone: TeamThread?
    /// An action the bridge refused, said in an alert.
    @State private var problem: String?
    @Environment(MacNavigation.self) private var navigation
    private var team: TeamModel { .shared }

    var body: some View {
        let board = team.board
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                needsYou(board)
                lanes(board)
                if board.doneToday > 0 { doneToday(board) }
            }
            .padding(20)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .background { SpaceBackground() }
        .navigationTitle("Team")
        .navigationSubtitle(summary(board))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // ⇧⌘N and ⌥⌘N are the File menu's (LeashCommands)
                Menu {
                    Button("New Thread…", systemImage: "plus.bubble") { showNew = true }
                    Button("New Schedule…", systemImage: "clock") { scheduleEditor = .new(agent: nil) }
                } label: {
                    Label("New Thread…", systemImage: "plus")
                } primaryAction: {
                    showNew = true
                }
                .help(Text("Starts a piece of work for one agent, now or every day"))
            }
            if !team.isSample {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Ask Before a Hand-Over", selection: Binding(get: { board.autoLimit }, set: { n in act { try await team.setAutoLimit(n) } })) {
                            Text("Every Time").tag(0)
                            ForEach([3, 6, 10, 20], id: \.self) { n in Text("After \(n) in a Row").tag(n) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("Automatic Hand-Overs", systemImage: "arrow.triangle.swap")
                    }
                    .help(Text("How many hand-overs the agents make on their own in a row before you approve the next"))
                }
            }
            if team.isSample {
                ToolbarItem(placement: .primaryAction) {
                    Button { team.replay() } label: { Label("Replay Sample", systemImage: "arrow.clockwise") }
                        .help(Text("Plays the sample from the start"))
                }
            }
        }
        .sheet(isPresented: $showNew) { TeamNewThreadSheet(members: board.members) }
        .sheet(item: $scheduleEditor) { e in TeamScheduleSheet(editor: e, members: board.members) }
        .onChange(of: navigation.teamNew, initial: true) { _, what in
            guard let what else { return }
            navigation.teamNew = nil
            switch what {
            case .thread: showNew = true
            case .schedule: scheduleEditor = .new(agent: nil)
            }
        }
        .confirmationDialog(Text("\(board.name(confirmDone?.holder)) is still working on it"), isPresented: Binding(get: { confirmDone != nil }, set: { if !$0 { confirmDone = nil } }), presenting: confirmDone) { t in
            Button("Mark as Done Anyway") { act { try await team.markDone(t.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its conversation keeps going; the thread only leaves the board. You can reopen it from Done Today.")
        }
        .alert("Couldn’t Do That", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: problem ?? "")
        }
        .navigationDestination(for: TeamThreadRoute.self) { r in TeamThreadView(threadID: r.id) }
        .onGeometryChange(for: Bool.self) { $0.size.width < 760 } action: { narrow = $0 }
        .onAppear { team.appeared() }
        .onDisappear { team.disappeared() }
    }

    /// "Done today: 3", opening the list of them, each reopenable.
    @ViewBuilder private func doneToday(_ b: TeamBoard) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Button { withAnimation(Motion.disclose) { showDone.toggle() } } label: {
                HStack(spacing: 4) {
                    Text("Done today: \(b.doneToday)").contentTransition(.numericText())
                    if !b.done.isEmpty {
                        Image(systemName: "chevron.right").imageScale(.small).rotationEffect(.degrees(showDone ? 90 : 0))
                    }
                }
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(Theme.textTertiary)
            .disabled(b.done.isEmpty)
            // a bridge from before the list counts them but does not list them
            .help(b.done.isEmpty ? Text("Restart the bridge to list them and reopen one") : Text("Shows them, to reopen one"))
            if showDone {
                ForEach(b.done) { t in
                    HStack(spacing: 8) {
                        if let h = t.holder { AgentIcon(agent: h, size: 14) }
                        Text(verbatim: t.label).font(.callout).lineLimit(1)
                        Button("Reopen") { act { try await team.reopen(t.id) } }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                    }
                    .transition(Motion.reveal)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Mark as done, asking first while its holder is still at work.
    private func markDone(_ t: TeamThread) {
        if t.running || t.handoff != nil { confirmDone = t } else { act { try await team.markDone(t.id) } }
    }

    /// "1 waiting on you · 1 looping · 6 threads"
    private func summary(_ b: TeamBoard) -> String {
        let now = Date()
        var parts: [String] = []
        let waiting = Set(b.prompts.map(\.agent)).count
        if waiting > 0 { parts.append(String(localized: "\(waiting) waiting on you")) }
        if !b.approvals.isEmpty { parts.append(String(localized: "\(b.approvals.count) to approve")) }
        let looping = b.open.filter { $0.flag(now: now) == .looping }.count
        if looping > 0 { parts.append(String(localized: "\(looping) looping")) }
        let stalled = b.open.filter { $0.flag(now: now) == .stalled }.count
        if stalled > 0 { parts.append(String(localized: "\(stalled) stalled")) }
        parts.append(String(localized: "\(b.open.count) threads"))
        if team.isSample { parts.append(String(localized: "Sample data")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Needs you

    @ViewBuilder private func needsYou(_ b: TeamBoard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Needs You", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(b.needsYouCount > 0 ? Theme.attention : Theme.textSecondary)
            if b.needsYouCount == 0 {
                Text("Nothing needs you")
                    .font(.callout)
                    .foregroundStyle(Theme.textTertiary)
                    .transition(.opacity)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                    ForEach(b.prompts) { p in
                        TeamPromptCard(prompt: p, board: b)
                            .transition(Motion.pop)
                    }
                    ForEach(b.approvals) { t in
                        TeamApprovalCard(thread: t, board: b)
                            .transition(Motion.pop)
                    }
                    ForEach(b.stopped) { t in
                        stoppedCard(t, b)
                            .transition(Motion.pop)
                    }
                    ForEach(b.unassigned) { t in
                        unassignedCard(t, b)
                            .modifier(CardMotion(id: t.id, namespace: cards, enabled: !reduceMotion))
                            .transition(Motion.pop)
                    }
                }
            }
        }
        .animation(Motion.layout, value: b.needsYouCount)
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
            Button("Open") { open(t.id) }
                .buttonStyle(.glassProminent)
        }
        .padding(12)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline) }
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
                Button("Give to \(b.name(u))") { proposal = TeamHandover(thread: t.id, to: u) }
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(12)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline) }
        .draggable(t.id)
        .contextMenu { handOverMenu(t, b) }
    }

    // MARK: Lanes

    @ViewBuilder private func lanes(_ b: TeamBoard) -> some View {
        let layout = narrow ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            ForEach(b.members) { m in lane(m, b) }
        }
    }

    private func lane(_ m: TeamMember, _ b: TeamBoard) -> some View {
        let items = b.lane(m.id)
        let hot = targeted == m.id
        return VStack(alignment: .leading, spacing: 8) {
            laneHeader(m, b, hot: hot)
            ForEach(items) { t in
                card(t, b)
                    .modifier(CardMotion(id: t.id, namespace: cards, enabled: !reduceMotion))
                    .transition(Motion.pop)
            }
            if items.isEmpty {
                Text("Free to take work")
                    .font(.callout)
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .transition(.opacity)
            }
            let schedules = b.schedules(of: m.id)
            if !schedules.isEmpty {
                TeamLaneSchedules(agent: m.id, schedules: schedules, edit: { scheduleEditor = $0 }, act: act)
                    .transition(Motion.reveal)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(hot ? Theme.accent.opacity(0.08) : Theme.bgSunken.opacity(0.6))
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(hot ? Theme.accent : Theme.hairline, lineWidth: hot ? 1.5 : 1)
        }
        .animation(Motion.quick, value: hot)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, let t = b.thread(id), t.holder != m.id, t.handoff == nil else { return false }
            proposal = TeamHandover(thread: id, to: m.id)
            return true
        } isTargeted: { inside in
            if inside { targeted = m.id } else if targeted == m.id { targeted = nil }
        }
        .popover(item: proposalBinding(for: m.id), arrowEdge: .top) { h in
            if let t = b.thread(h.thread) {
                TeamHandoverPopover(thread: t, to: m, fromName: t.holder.map { b.name($0) }, fresh: h.fresh) { q, folder in
                    try await team.handOver(h.thread, to: h.to, question: q, folder: folder, fresh: h.fresh)
                    proposal = nil
                } cancel: { proposal = nil }
            }
        }
    }

    private func proposalBinding(for agent: String) -> Binding<TeamHandover?> {
        Binding(get: { proposal?.to == agent ? proposal : nil },
                set: { if $0 == nil, proposal?.to == agent { proposal = nil } })
    }

    private func laneHeader(_ m: TeamMember, _ b: TeamBoard, hot: Bool) -> some View {
        HStack(spacing: 10) {
            AgentIcon(agent: m.id, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: m.name).font(.headline).lineLimit(1)
                Text(verbatim: m.role).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Group {
                if hot {
                    Text("Hand over to \(m.name)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                } else {
                    TeamPresenceLabel(presence: b.presence(of: m.id))
                }
            }
            .id(hot)
            .transition(Motion.swap)
        }
        .padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 4)
        .animation(Motion.quick, value: hot)
    }

    private func card(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let flag = t.flag(now: Date())
        // a plain view, not a button: a Mac button takes the mouse-down a drag starts with
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if let ref = t.ref {
                    Text(verbatim: ref).font(.caption).monospacedDigit().foregroundStyle(Theme.textTertiary)
                }
                if t.scheduled {
                    Image(systemName: "clock")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .help(Text("Started by a schedule"))
                        .accessibilityLabel(Text("Started by a schedule"))
                }
                Text(verbatim: t.title).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if let flag { TeamFlagBadge(flag: flag) }
            }
            stepLine(t, b)
            if let error = t.error, t.handoff == nil {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
                    .transition(Motion.reveal)
            }
            metaLine(t, b)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hoveredCard == t.id ? Theme.bgSunken : Theme.bgRaised,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .strokeBorder(flag != nil ? Theme.attention.opacity(0.45) : Theme.hairline)
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .onTapGesture { open(t.id) }
        .onHover { inside in withAnimation(Motion.quick) { hoveredCard = inside ? t.id : (hoveredCard == t.id ? nil : hoveredCard) } }
        .accessibilityAddTraits(.isButton)
        .draggable(t.id)
        .contextMenu { handOverMenu(t, b) }
        .accessibilityAction(named: Text("Hand Over")) { if let to = b.members.first(where: { $0.id != t.holder })?.id { proposal = TeamHandover(thread: t.id, to: to) } }
    }

    /// What the holder is doing, or that it is waiting for the last holder's handoff note.
    @ViewBuilder private func stepLine(_ t: TeamThread, _ b: TeamBoard) -> some View {
        Group {
            if case .writing(let from, _)? = t.handoff {
                Text("Waiting for \(b.name(from))'s handoff note…")
                    .foregroundStyle(Theme.textSecondary)
                    .shimmer()
            } else if let a = t.approval {
                Text("Hand-over to \(b.name(a.to)) waits for you").foregroundStyle(Theme.attention)
            } else if case .handOver(let to)? = t.next {
                Text("Hands it to \(b.name(to)) when this turn ends").foregroundStyle(Theme.textSecondary)
            } else if t.next == .finish {
                Text("Finishes when this turn ends").foregroundStyle(Theme.textSecondary)
            } else if t.round > 1 {
                Text("\(t.step) · Round \(t.round)").foregroundStyle(Theme.textPrimary)
            } else if t.step.isEmpty {
                Text(t.running ? LocalizedStringKey("Working") : LocalizedStringKey("Waiting for you")).foregroundStyle(Theme.textSecondary)
            } else {
                Text(verbatim: t.step).foregroundStyle(Theme.textPrimary)
            }
        }
        .font(.callout)
        .lineLimit(2)
        .id(t.handoff != nil ? "writing" : t.approval != nil ? "approval" : t.next != nil ? "next" : t.step + String(t.round))
        .transition(Motion.swap)
    }

    private func metaLine(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 4) {
            if t.borrowedFrom != nil {
                Image(systemName: "hand.point.right").accessibilityHidden(true)
                Text("Handed over by you")
                Text(verbatim: "·")
            } else if let from = t.from {
                Text("from \(b.name(from))")
                Text(verbatim: "·")
            }
            if t.auto > 0 {
                Text("auto \(t.auto) of \(b.autoLimit)")
                    .monospacedDigit()
                    .help(Text("Hand-overs the agents made on their own in a row; past \(b.autoLimit) the next one waits for you"))
                Text(verbatim: "·")
            }
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                Text("held \(heldText(t.heldSince, now: tl.date))").monospacedDigit()
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.textTertiary)
        .lineLimit(1)
    }

    /// Hand Back first when it is borrowed, then every other agent (the usual one marked), then the thread itself.
    @ViewBuilder private func handOverMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if t.handoff != nil {
            Button("Stop Hand-Over", systemImage: "stop.circle") { act { try await team.cancelHandOver(t.id) } }
        }
        if let home = t.borrowedFrom, t.handoff == nil {
            Button("Hand Back to \(b.name(home))", systemImage: "arrow.uturn.backward") { proposal = TeamHandover(thread: t.id, to: home) }
        }
        if let holder = t.holder, t.handoff == nil, t.sessions[holder] != nil || team.isSample {
            Button("Continue in New Conversation", systemImage: "plus.bubble") { proposal = TeamHandover(thread: t.id, to: holder, fresh: true) }
        }
        Menu("Hand Over To") {
            ForEach(b.members.filter { $0.id != t.holder }) { m in
                Button { proposal = TeamHandover(thread: t.id, to: m.id) } label: {
                    if t.usual == m.id { Text("\(m.name) (usual)") } else { Text(verbatim: m.name) }
                }
            }
        }
        .disabled(t.handoff != nil)
        Divider()
        Button("Open Thread", systemImage: "text.bubble") { open(t.id) }
        if let holder = t.holder, let sid = t.sessions[holder] {
            Button("Open \(b.name(holder))’s Conversation", systemImage: "bubble.left") { navigation.selection = sid }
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
        case .waitingForYou: Text("Waiting for you")
        case .nextRun(let d): Text("Next run \(d.formatted(date: .omitted, time: .shortened))")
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
                HStack(spacing: 10) {
                    AgentIcon(agent: a.from, size: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(board.name(a.from)) wants to hand \(thread.label) to \(board.name(a.to))")
                            .font(.callout.weight(.semibold))
                            .lineLimit(2)
                        reason(a)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    if busy { ProgressView().controlSize(.small) }
                    Button("Keep with \(board.name(a.from))") { run { try await team.decline(thread.id) } }
                        .buttonStyle(.glass)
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
                        .padding(.leading, 32)
                }
                DisclosureGroup("Handoff Note", isExpanded: $showNote) {
                    MarkdownView(text: a.note)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.caption)
                .padding(.leading, 32)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .padding(.leading, 32)
                        .transition(Motion.reveal)
                }
            }
            .padding(12)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.attention.opacity(0.5)) }
            .animation(Motion.layout, value: error)
        }
    }

    private func reason(_ a: TeamApproval) -> Text {
        switch a.reason {
        case .limit: board.autoLimit == 0 ? Text("You approve every automatic hand-over") : Text("\(board.autoLimit) automatic hand-overs in a row")
        case .offline: Text("\(board.name(a.to)) is not running")
        case .folder: Text("First hand-over to \(board.name(a.to))’s computer: Approve asks for the folder there that has this project (only this once)")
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
    @Environment(MacNavigation.self) private var navigation

    var body: some View {
        HStack(spacing: 10) {
            AgentIcon(agent: prompt.agent, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: board.name(prompt.agent) + " " + prompt.text).font(.callout.weight(.semibold)).lineLimit(2)
                HStack(spacing: 4) {
                    if let t = board.thread(prompt.thread) { Text(verbatim: t.label + " ·") }
                    else if let c = prompt.conversation { Text(verbatim: c + " ·") }
                    TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Stopped for you \(heldText(prompt.since, now: tl.date))") }
                }
                .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if prompt.isPermission {
                Button("Deny") { TeamModel.shared.answer(prompt.id, allow: false) }
                    .buttonStyle(.glass)
                Button("Allow") { TeamModel.shared.answer(prompt.id, allow: true) }
                    .buttonStyle(.glassProminent)
            } else if let sid = prompt.sessionId {
                Button("Open") { navigation.selection = sid }
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(12)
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
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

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
        .onAppear { if agent.isEmpty { pick(members.first?.id ?? "") } }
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
                try await TeamModel.shared.start(agent: agent, folder: existing == nil ? folder : nil, text: existing == nil ? text : "", sessionId: existing)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Sidebar

/// The sidebar's one Team row, counting what needs you.
struct TeamSidebarSection: View {
    private var team: TeamModel { .shared }

    var body: some View {
        Section {
            Label {
                HStack(spacing: 6) {
                    Text("Team")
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
            .badge(team.board.needsYouCount)
            .tag(MacNavigation.teamTag)
        }
    }
}
