#if os(iOS)
import SwiftUI

// The iPhone Team board's building blocks: a thread's card and its pieces (relay chain, live line, auto dots, flag),
// and what waits for you (a permission prompt, a hand-over held for approval, a thread whose holder stopped, an
// unassigned thread). Phone-first: full-width vertical cards, 44 pt targets, no hover. Agent tints are accents only.

// MARK: - Shared pieces

/// An agent's state as a short word and a tint (pulse strip, pickers).
enum IOSTeamPresence {
    static func tint(_ p: TeamPresence) -> Color {
        switch p {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        case .offline: Theme.textTertiary
        default: Theme.textSecondary
        }
    }

    static func ring(_ p: TeamPresence) -> Color {
        switch p {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        default: Theme.hairline
        }
    }

    static func text(_ p: TeamPresence) -> Text {
        switch p {
        case .working: Text("Working")
        case .idle: Text("Idle")
        case .waitingForYou: Text("Waiting")
        case .nextRun(let d): Text("Next \(d.formatted(date: .omitted, time: .shortened))")
        case .offline: Text("Offline")
        }
    }

    static func word(_ p: TeamPresence) -> String {
        switch p {
        case .working: String(localized: "Working")
        case .idle, .nextRun: String(localized: "Idle")
        case .waitingForYou: String(localized: "Waiting")
        case .offline: String(localized: "Offline")
        }
    }
}

/// How a thread travels: past participants → the holder (name and live dot) → what comes next; the review round.
struct IOSTeamRelayChain: View {
    let thread: TeamThread
    let board: TeamBoard
    var compact = false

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
                        .font(.caption2.weight(.semibold))
                        .imageScale(.small)
                        .foregroundStyle(Theme.textTertiary)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: agent, size: isHolder ? 14 : 12)
                    if isHolder && !compact {
                        Text(verbatim: board.name(agent))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if thread.running && thread.handoff == nil {
                            Circle().fill(Theme.running).frame(width: 6, height: 6)
                        } else if thread.waiting || thread.approval != nil {
                            Circle().fill(Theme.attention).frame(width: 6, height: 6)
                        }
                    }
                }
                .padding(.horizontal, isHolder && !compact ? 8 : 4)
                .padding(.vertical, 3)
                .background {
                    if isHolder {
                        Capsule().fill(Theme.agentTint(for: agent).opacity(0.14))
                    } else {
                        Capsule().fill(Theme.bgSunken)
                    }
                }
                .overlay {
                    if isHolder { Capsule().strokeBorder(Theme.agentTint(for: agent).opacity(0.45), lineWidth: 0.75) }
                }
                .opacity(isHolder ? 1 : 0.7)
            }

            if let a = thread.approval {
                Image(systemName: "arrow.right").font(.caption2.weight(.bold)).imageScale(.small).foregroundStyle(Theme.attention)
                HStack(spacing: 3) {
                    AgentIcon(agent: a.to, size: 12)
                    Image(systemName: "hand.raised.fill").font(.caption2).imageScale(.small).foregroundStyle(Theme.attention)
                }
                .padding(.horizontal, 5).padding(.vertical, 3)
                .background(Theme.attention.opacity(0.14), in: .capsule)
            } else if case .handOver(let to)? = thread.next {
                Image(systemName: "arrow.right").font(.caption2.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.accent)
                AgentIcon(agent: to, size: 12)
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .overlay { Capsule().strokeBorder(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
            } else if thread.next == .finish {
                Image(systemName: "arrow.right").font(.caption2.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.textTertiary)
                Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(Theme.success)
            }

            if !compact {
                Spacer(minLength: 4)
                if thread.round > 1 {
                    Text("↻ R\(thread.round)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(thread.round >= 3 ? Theme.attention : Theme.textSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background((thread.round >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                        .accessibilityLabel(Text("Review round \(thread.round)"))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Automatic hand-overs used out of the board's limit (●●○○○○ 2/6).
struct IOSTeamAutoDots: View {
    let used: Int
    let limit: Int

    var body: some View {
        let slots = min(limit, 8)
        let warn = used >= max(1, limit - 1)
        HStack(spacing: 2.5) {
            ForEach(0..<slots, id: \.self) { i in
                Circle()
                    .fill(i < used ? (warn ? Theme.attention : Theme.accent) : Theme.textTertiary.opacity(0.3))
                    .frame(width: 5, height: 5)
            }
            Text("\(used)/\(limit)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(warn ? Theme.attention : Theme.textTertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(used) of \(limit) automatic hand-overs in a row before asking for approval"))
    }
}

struct IOSTeamFlagBadge: View {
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
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Theme.attention.opacity(0.12), in: .capsule)
    }
}

/// What a running holder is doing right now, read from its conversation's live steps (watched while on screen).
struct IOSTeamCardLiveLine: View {
    let sessionID: String?
    let agent: String
    let fallback: String

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(IOSTeamLive.line)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt
        HStack(spacing: 6) {
            Text(verbatim: "❯")
                .font(Theme.mono.weight(.bold))
                .foregroundStyle(Theme.agentTint(for: agent))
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
                ActivitySpinner(size: 12, color: Theme.agentTint(for: agent))
            }
        }
        .task(id: sessionID) { await IOSTeamLive.follow(sessionID, model: model, followed: $followed) }
        .onDisappear { IOSTeamLive.stop(model: model, followed: $followed) }
    }
}

/// Following a holder's conversation from the board or a thread: attach it and watch it while it is on screen.
@MainActor
enum IOSTeamLive {
    static func follow(_ sessionID: String?, model: AppModel, followed: Binding<ChatStore?>) async {
        stop(model: model, followed: followed)
        guard let sid = sessionID, !TeamModel.shared.isSample else { return }
        let s = model.store(for: sid)
        followed.wrappedValue = s
        model.watch(s)
        if !s.attached { await model.attach(s) }
    }

    static func stop(model: AppModel, followed: Binding<ChatStore?>) {
        if let f = followed.wrappedValue { model.unwatch(f); followed.wrappedValue = nil }
    }

    /// The current action of the turn still going, or the last thing it said along the way.
    static func line(_ s: ChatStore) -> String? {
        guard s.running else { return nil }
        for item in s.displayItems().reversed() {
            switch item {
            case .segment(let seg):
                if let line = seg.liveLine { return line }
            case .activity(let g) where g.live && g.carried != nil:
                return g.liveAction
            case .answer(let m):
                let line = m.text.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let line { return String(line).trimmingCharacters(in: .whitespaces) }
            case .thought(let m):
                let source = m.displayedThoughtText(translate: ThoughtTranslator.shared.enabled)
                let line = source.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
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

/// The Board / Schedules / Done switch. Each segment shows it as the first row of its own List rather than in a
/// pinned top safe-area bar, so it scrolls away with the content and never fights the navigation bar's search drawer.
struct IOSTeamSegmentPicker: View {
    @Binding var segment: IOSTeamSegment

    var body: some View {
        Picker("View", selection: $segment) {
            Text("Board").tag(IOSTeamSegment.board)
            Text("Schedules").tag(IOSTeamSegment.schedules)
            Text("Done").tag(IOSTeamSegment.done)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Search field and pull-to-refresh for a Team segment's List. Attached to the List itself (as Projects and Chats
/// do), not to a view outside a pinned top bar, so the automatic search drawer never fights a top safe-area inset.
private struct IOSTeamListChrome: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var search: String

    func body(content: Content) -> some View {
        content
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search threads"))
            .refreshable { await model.refreshTeamBoard() }
    }
}

extension View {
    /// The segment switch's row at the head of each segment's List: card-width, no separator, clear background.
    func iosTeamSegmentRow(horizontal: CGFloat = 16) -> some View {
        listRowInsets(EdgeInsets(top: 8, leading: horizontal, bottom: 8, trailing: horizontal))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// Search threads and pull to refresh on a Team segment's List.
    func iosTeamListChrome(search: Binding<String>) -> some View {
        modifier(IOSTeamListChrome(search: search))
    }

    /// A Team card's surface: raised, continuous corners, a hairline (or an attention edge).
    func iosTeamCard(radius: CGFloat = Theme.Radius.card, attention: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(Theme.bgRaised, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(attention ? Theme.attention.opacity(0.45) : Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(shape)
    }

    /// Docked above a thread's composer: a Liquid Glass tray, with an optional edge.
    func iosTeamDockedTray(tint: Color = .clear, border: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tray, style: .continuous)
        return self
            .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: Theme.Radius.tray))
            .overlay {
                if let border { shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false) }
            }
    }

    /// A small glyph button's 44 pt hit area without growing the line it sits on (as ChatView's composer ×).
    func iosTeamHitArea() -> some View {
        padding(12).contentShape(Rectangle()).padding(-12)
    }
}

#endif
