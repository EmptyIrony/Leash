import SwiftUI

// "Now": a tile per teammate, and an arrow wherever one is held up by another. Arrows are only ever current waiting
// relationships (no org chart): with nobody waiting there are just the tiles. Motion follows Leash's vocabulary: an
// arrow draws itself in once when it appears (head and label land after the line), fades when it goes, and nothing
// on the strip loops except a working teammate's spinner.

/// How a teammate's activity reads: the glyph (nil: the spinner), the words, the tint.
struct TeamStatus {
    let activity: TeamActivity

    /// Changes only when the kind of activity changes: the line is swapped then, and only its digits move otherwise.
    var kind: String {
        switch activity {
        case .working: "working"
        case .waitingForYou: "waiting"
        case .needsYou(let n): n > 0 ? "needs" : "clear"
        case .idle(let q): q > 0 ? "queued" : "idle"
        case .offline: "offline"
        }
    }

    var glyph: String? {
        switch activity {
        case .working: nil
        case .waitingForYou: "hand.raised.fill"
        case .needsYou(let n): n > 0 ? "hand.raised.fill" : "checkmark.circle"
        case .idle(let q): q > 0 ? "tray.full" : "pause.circle"
        case .offline: "bolt.horizontal.circle"
        }
    }

    var tint: Color {
        switch activity {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        case .needsYou(let n): n > 0 ? Theme.attention : Theme.textSecondary
        case .idle: Theme.textSecondary
        case .offline: Theme.textTertiary
        }
    }

    var text: Text {
        switch activity {
        case .working(let ref, let n):
            if let ref { n > 0 ? Text("Working on \(ref) · \(n) subagents") : Text("Working on \(ref)") } else { Text("Working") }
        case .waitingForYou(let ref):
            if let ref { Text("Waiting for you · \(ref)") } else { Text("Waiting for you") }
        case .needsYou(let n):
            n > 0 ? Text("Needs you · \(n)") : Text("All clear")
        case .idle(let q):
            q > 0 ? Text("Idle · \(q) queued") : Text("Idle")
        case .offline:
            Text("Offline")
        }
    }
}

/// A teammate's mark: the agent's own, or a person for you.
struct TeamAvatar: View {
    let member: String
    var size: CGFloat = 20
    /// Bumps once whenever it grows (a new request for you).
    var bounce = 0

    var body: some View {
        if member == TeamMember.you {
            Image(systemName: "person.crop.circle.fill")
                .resizable().scaledToFit()
                .foregroundStyle(Theme.accent)
                .frame(width: size, height: size)
                .symbolEffect(.bounce, value: bounce)
                .accessibilityHidden(true)
        } else {
            AgentIcon(agent: member, size: size)
        }
    }
}

/// The status line under a teammate's name: spinner or glyph, then the words.
struct TeamStatusLine: View {
    let status: TeamStatus
    var font: Font = .caption
    /// A narrow tile lets the words wrap once instead of cutting them.
    var lines = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            ZStack {
                if let glyph = status.glyph {
                    Image(systemName: glyph)
                        .foregroundStyle(status.tint)
                        .contentTransition(.symbolEffect(.replace))
                        .transition(Motion.pop)
                } else {
                    ActivitySpinner(size: 12, color: Theme.running)
                        .transition(Motion.pop)
                }
            }
            .frame(width: 14)
            status.text
                .foregroundStyle(status.tint)
                .lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
                .id(status.kind)
                .transition(Motion.swap)
        }
        .font(font)
        .animation(Motion.quick, value: status.kind)
    }
}

struct TeamNowStrip: View {
    let board: TeamBoard
    let focus: String?
    var select: (String?) -> Void

    @State private var hovered: String?

    /// Room under the tiles for the arrows (the longest span's arc and its label).
    private let arcRoom: CGFloat = 92

    var body: some View {
        let edges = board.edges
        HStack(alignment: .top, spacing: 20) {
            ForEach(board.members) { m in
                tile(m)
                    .anchorPreference(key: TileBoundsKey.self, value: .bounds) { [m.id: $0] }
            }
        }
        .padding(.bottom, arcRoom)
        .overlayPreferenceValue(TileBoundsKey.self) { bounds in
            GeometryReader { g in
                ZStack {
                    ForEach(edges) { e in
                        if let a = bounds[e.from], let b = bounds[e.to] {
                            TeamEdgeView(edge: e, from: g[a], to: g[b], depth: depth(e, in: edges),
                                         emphasized: hovered == nil || hovered == e.from || hovered == e.to)
                                .transition(.opacity.animation(Motion.quick))
                        }
                    }
                    if edges.isEmpty {
                        Text("Nobody is waiting on anyone")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, arcRoom / 2 - 8)
                            .transition(.opacity)
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
    }

    private func tile(_ m: TeamMember) -> some View {
        let activity = board.activity(of: m.id)
        let status = TeamStatus(activity: activity)
        let lit = focus == m.id
        let requests: Int = { if case .needsYou(let n) = activity { return n } else { return 0 } }()
        return Button { select(lit ? nil : m.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TeamAvatar(member: m.id, size: 22, bounce: requests)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: m.name).font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                        Text(verbatim: m.role).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                TeamStatusLine(status: status, lines: 2)
            }
            .padding(10)
            .frame(minWidth: 96, maxWidth: 210, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(hovered == m.id ? Theme.bgSunken : Theme.bgRaised)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(lit ? Theme.accent : activity.wantsYou ? Theme.attention.opacity(0.55) : Theme.hairline,
                                  lineWidth: lit ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(.pressable(scale: 0.98))
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside ? m.id : (hovered == m.id ? nil : hovered) } }
        .animation(Motion.quick, value: activity.wantsYou)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Shows this teammate's activity"))
    }

    /// How far an arrow dips: further for longer spans, a little more for the second of a pair going back.
    private func depth(_ e: TeamEdge, in edges: [TeamEdge]) -> CGFloat {
        let ids = board.members.map(\.id)
        guard let i = ids.firstIndex(of: e.from), let j = ids.firstIndex(of: e.to) else { return 30 }
        let span = CGFloat(abs(i - j))
        let back = edges.contains { $0.from == e.to && $0.to == e.from } && i > j
        return 26 + 18 * (span - 1) + (back ? 12 : 0)
    }
}

private struct TileBoundsKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// One arrow: an arc under the tiles from the teammate held up to the one it waits on, with what and how long.
struct TeamEdgeView: View {
    let edge: TeamEdge
    let from: CGRect
    let to: CGRect
    let depth: CGFloat
    let emphasized: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false
    @State private var landed = false

    private var tint: Color { edge.to == TeamMember.you ? Theme.attention : Theme.accent }

    var body: some View {
        let dir: CGFloat = to.midX >= from.midX ? 1 : -1
        let start = CGPoint(x: from.midX + dir * 14, y: from.maxY + 4)
        let end = CGPoint(x: to.midX - dir * 14, y: to.maxY + 6)
        let apex = CGPoint(x: (start.x + end.x) / 2, y: max(start.y, end.y) + depth * 0.75)
        ZStack {
            Path { p in
                p.move(to: start)
                p.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y + depth), control2: CGPoint(x: end.x, y: end.y + depth))
            }
            .trim(from: 0, to: drawn ? 1 : 0)
            .stroke(tint.opacity(emphasized ? 0.9 : 0.35), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            if landed {
                ArrowHead()
                    .fill(tint.opacity(emphasized ? 1 : 0.4))
                    .frame(width: 9, height: 7)
                    .position(x: end.x, y: end.y + 3.5)
                    .transition(Motion.pop)
                label
                    .opacity(emphasized ? 1 : 0.5)
                    .position(x: apex.x, y: apex.y + 13)
                    .transition(Motion.pop)
            }
        }
        .animation(Motion.quick, value: emphasized)
        .onAppear {
            if reduceMotion {
                drawn = true; landed = true
            } else {
                withAnimation(Motion.layout) { drawn = true }
                withAnimation(Motion.layout.delay(0.28)) { landed = true }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: edge.label + " " + edge.ref))
    }

    private var label: some View {
        VStack(spacing: 1) {
            Text(verbatim: edge.label + " " + edge.ref + (edge.count > 1 ? " +\(edge.count - 1)" : ""))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .id(edge.label + edge.ref + String(edge.count))
                .transition(Motion.swap)
            if let since = edge.since {
                TimelineView(.periodic(from: .now, by: 30)) { tl in
                    Text(waited(since, now: tl.date))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textTertiary)
                        .contentTransition(.numericText())
                }
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Theme.bgBase.opacity(0.92), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .fixedSize()
        .animation(Motion.quick, value: edge.label + edge.ref)
    }

    /// "4m", "1h": minutes at least, one unit.
    private func waited(_ since: Date, now: Date) -> String {
        let s = max(60, Int64(now.timeIntervalSince(since)))
        return Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 1))
    }
}

/// A small triangle pointing up (the arrow ends under a tile).
private struct ArrowHead: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }
}
