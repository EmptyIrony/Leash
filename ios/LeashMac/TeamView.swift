import SwiftUI

// The Team board: what needs you on top, then a lane per agent with the threads it holds. Roles are suggestions:
// drag a thread onto another lane (or use Hand Over To) to give it to that agent; the one holding it writes a handoff
// note first. Clicking a thread opens it. Motion: a thread moving lanes slides across the board; arrivals pop in,
// departures fade; nothing loops. On the sample board every action changes only the sample.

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
    private var team: TeamModel { .shared }

    var body: some View {
        let board = team.board
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                needsYou(board)
                lanes(board)
                if board.mergedToday > 0 {
                    Text("Merged today: \(board.mergedToday)")
                        .font(.callout)
                        .foregroundStyle(Theme.textTertiary)
                        .contentTransition(.numericText())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(20)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .background { SpaceBackground() }
        .navigationTitle("Team")
        .navigationSubtitle(summary(board))
        .toolbar {
            if team.isSample {
                ToolbarItem(placement: .primaryAction) {
                    Button { team.replay() } label: { Label("Replay Sample", systemImage: "arrow.clockwise") }
                        .help(Text("Plays the sample from the start"))
                }
            }
        }
        .navigationDestination(for: TeamThreadRoute.self) { r in TeamThreadView(threadID: r.id) }
        .onGeometryChange(for: Bool.self) { $0.size.width < 760 } action: { narrow = $0 }
        .onAppear { team.appeared() }
        .onDisappear { team.disappeared() }
    }

    /// "1 waiting on you · 1 looping · 6 threads"
    private func summary(_ b: TeamBoard) -> String {
        let now = Date()
        var parts: [String] = []
        let waiting = Set(b.prompts.map(\.agent)).count
        if waiting > 0 { parts.append(String(localized: "\(waiting) waiting on you")) }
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
                Button("Give to \(b.name(u))") { team.handOver(t.id, to: u, question: "") }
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
                TeamHandoverPopover(thread: t, to: m, fromName: t.holder.map { b.name($0) }) { q in
                    team.handOver(h.thread, to: h.to, question: q)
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
                Text(verbatim: t.title).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if let flag { TeamFlagBadge(flag: flag) }
            }
            stepLine(t, b)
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
            } else if t.round > 1 {
                Text("\(t.step) · Round \(t.round)").foregroundStyle(Theme.textPrimary)
            } else {
                Text(verbatim: t.step).foregroundStyle(Theme.textPrimary)
            }
        }
        .font(.callout)
        .lineLimit(2)
        .id(t.handoff == nil ? t.step + String(t.round) : "writing")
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
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                Text("held \(heldText(t.heldSince, now: tl.date))").monospacedDigit()
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.textTertiary)
        .lineLimit(1)
    }

    /// Hand Back first when it is borrowed, then every other agent (the usual one marked).
    @ViewBuilder private func handOverMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if let home = t.borrowedFrom, t.handoff == nil {
            Button("Hand Back to \(b.name(home))", systemImage: "arrow.uturn.backward") { proposal = TeamHandover(thread: t.id, to: home) }
        }
        Menu("Hand Over To") {
            ForEach(b.members.filter { $0.id != t.holder }) { m in
                Button { proposal = TeamHandover(thread: t.id, to: m.id) } label: {
                    if t.usual == m.id { Text("\(m.name) (usual)") } else { Text(verbatim: m.name) }
                }
            }
        }
        .disabled(t.handoff != nil)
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

/// A permission prompt an agent is stopped on, answerable in place.
struct TeamPromptCard: View {
    let prompt: TeamPrompt
    let board: TeamBoard

    var body: some View {
        HStack(spacing: 10) {
            AgentIcon(agent: prompt.agent, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: board.name(prompt.agent) + " " + prompt.text).font(.callout.weight(.semibold)).lineLimit(2)
                HStack(spacing: 4) {
                    if let t = board.thread(prompt.thread) { Text(verbatim: t.label + " ·") }
                    TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Stopped for you \(heldText(prompt.since, now: tl.date))") }
                }
                .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Deny") { TeamModel.shared.answer(prompt.id, allow: false) }
                .buttonStyle(.glass)
            Button("Allow") { TeamModel.shared.answer(prompt.id, allow: true) }
                .buttonStyle(.glassProminent)
        }
        .padding(12)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.attention.opacity(0.5)) }
    }
}

/// Confirms a hand-over: who gets it, what it should work on, and that the one holding it writes a note first.
struct TeamHandoverPopover: View {
    let thread: TeamThread
    let to: TeamMember
    /// Who holds it now (nil: nobody, so it is simply given out).
    let fromName: String?
    var confirm: (String) -> Void
    var cancel: () -> Void

    @State private var question = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentIcon(agent: to.id, size: 18)
                if fromName == nil { Text("Give \(thread.label) to \(to.name)") } else { Text("Hand \(thread.label) to \(to.name)") }
            }
            .font(.headline)
            TextField("What should it work on?", text: $question, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
                .onSubmit { confirm(question) }
            if let fromName {
                Label {
                    Text("\(fromName) writes a handoff note first. Its conversation pauses; nothing is lost.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "doc.text")
                }
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(fromName == nil ? LocalizedStringKey("Start") : LocalizedStringKey("Hand Over")) { confirm(question) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear { question = thread.ask ?? "" }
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
