import SwiftUI

// Brand color auras and the live "Orbit" topology canvas for the Mac Team board.
// Every agent gets a restrained signature tint (Claude terracotta, Antigravity Gemini blue-violet, Codex emerald-teal),
// and active/pending/hovered thread flows draw glowing Bézier arcs between the agent nodes.

enum AgentAura {
    static func color(for agent: String) -> Color {
        switch agent {
        case "claude": Color(red: 0.87, green: 0.49, blue: 0.34)
        case "codex": Color(red: 0.19, green: 0.75, blue: 0.59)
        case "agy": Color(red: 0.46, green: 0.58, blue: 0.99)
        default: Theme.accent
        }
    }

    static func secondary(for agent: String) -> Color {
        switch agent {
        case "claude": Color(red: 0.95, green: 0.67, blue: 0.45)
        case "codex": Color(red: 0.42, green: 0.88, blue: 0.78)
        case "agy": Color(red: 0.69, green: 0.44, blue: 0.99)
        default: Theme.accent.opacity(0.7)
        }
    }

    static func gradient(for agent: String) -> LinearGradient {
        LinearGradient(colors: [color(for: agent), secondary(for: agent)], startPoint: .leading, endPoint: .trailing)
    }
}

/// One directed link visualized on the Orbit topology stage.
struct OrbitLink: Identifiable, Hashable {
    enum Style: Hashable {
        /// Active handoff note being written right now (bright animated energy stream).
        case handingOff
        /// Pending user approval to hand over (amber pulsing arc).
        case approval
        /// Next hop scheduled when the current turn ends, or hover preview of a quick hand-over button.
        case nextHop
        /// Recent relay (from -> holder) or historical path of the focused thread.
        case activeRelay
    }

    let id: String
    let from: String
    let to: String
    let style: Style
    let label: String?
    let emphasized: Bool
}

/// Top instrument stage showing all agents as glowing orbital nodes connected by live relay arcs.
/// Supports dragging thread cards onto any node to hand over, clicking a node to filter tasks, and
/// live path previews when hovering cards or quick hand-over buttons below.
struct TeamOrbitStage: View {
    let board: TeamBoard
    let focusedThread: TeamThread?
    /// Preview link when the user hovers a quick hand-over target button on a card (from -> to).
    let previewLink: (from: String, to: String)?
    @Binding var filterAgent: String?
    @Binding var targetedAgent: String?
    var onDropThread: (String, String) -> Void
    var onNewThread: (String) -> Void
    var onNewSchedule: (String) -> Void
    var onEditRole: (TeamMember) -> Void
    var onOpenSchedules: () -> Void
    var popoverBinding: (String) -> Binding<TeamHandover?>
    var popoverContent: (TeamMember, TeamHandover) -> AnyView
    var rolePopoverBinding: (String) -> Binding<Bool>
    var rolePopoverContent: (TeamMember) -> AnyView

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var links: [OrbitLink] {
        var result: [OrbitLink] = []
        var seen = Set<String>()

        // 1. Hover preview from a card's quick hand-over button takes highest visual priority
        if let p = previewLink, p.from != p.to {
            let key = "preview:\(p.from)>\(p.to)"
            seen.insert(key)
            result.append(OrbitLink(id: key, from: p.from, to: p.to, style: .nextHop, label: String(localized: "Hand Over"), emphasized: true))
        }

        // 2. Real board flows across open threads
        for t in board.open {
            let isFocused = focusedThread?.id == t.id

            if case .writing(let from, _)? = t.handoff, let to = t.holder, from != to {
                let key = "handoff:\(from)>\(to)"
                if seen.insert(key).inserted {
                    result.append(OrbitLink(id: key, from: from, to: to, style: .handingOff, label: String(localized: "Handing Off…"), emphasized: true))
                }
            } else if let a = t.approval, a.from != a.to {
                let key = "approval:\(a.from)>\(a.to)"
                if seen.insert(key).inserted {
                    result.append(OrbitLink(id: key, from: a.from, to: a.to, style: .approval, label: String(localized: "Approve"), emphasized: isFocused || focusedThread == nil))
                }
            } else if case .handOver(let to)? = t.next, let from = t.holder, from != to {
                let key = "next:\(from)>\(to)"
                if seen.insert(key).inserted {
                    result.append(OrbitLink(id: key, from: from, to: to, style: .nextHop, label: t.ref ?? String(localized: "Next"), emphasized: isFocused || focusedThread == nil))
                }
            }

            if let from = t.from, let to = t.holder, from != to {
                let key = "relay:\(from)>\(to)"
                if seen.insert(key).inserted {
                    let lbl: String? = isFocused ? (t.round > 1 ? "↻ R\(t.round)" : t.ref) : nil
                    result.append(OrbitLink(id: key, from: from, to: to, style: .activeRelay, label: lbl, emphasized: isFocused))
                }
            }
        }
        return result
    }

    private func shouldAnimateArcs(_ currentLinks: [OrbitLink]) -> Bool {
        guard !reduceMotion, !currentLinks.isEmpty else { return false }
        if previewLink != nil { return true }
        return currentLinks.contains { $0.style == .handingOff || $0.style == .nextHop || $0.style == .approval || $0.emphasized }
    }

    var body: some View {
        let currentLinks = links
        let members = board.members
        let activeWorking = board.open.filter(\.running).count

        VStack(alignment: .leading, spacing: 10) {
            // Subtle instrument header inside the Orbit deck
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(activeWorking > 0 ? Theme.running : Theme.textTertiary.opacity(0.6))
                        .frame(width: 6, height: 6)
                    Text("Team Orbit")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                if let f = filterAgent {
                    Button {
                        withAnimation(Motion.quick) { filterAgent = nil }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Filtered: \(board.name(f))")
                            Image(systemName: "xmark.circle.fill")
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AgentAura.color(for: f))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(AgentAura.color(for: f).opacity(0.14), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .transition(Motion.pop)
                }
                Spacer()
                Text(activeWorking > 0
                     ? String(localized: "\(activeWorking) active · Drag a card onto any node to hand over")
                     : String(localized: "Drag a card onto any node to hand over · Click a node to filter"))
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)

            // Interactive Topology Canvas + Agent Nodes
            ZStack {
                OrbitArcsLayer(
                    members: members,
                    links: currentLinks,
                    animate: shouldAnimateArcs(currentLinks)
                )

                HStack(spacing: 14) {
                    ForEach(members) { m in
                        let items = board.lane(m.id)
                        let isSelected = filterAgent == m.id
                        let isHot = targetedAgent == m.id
                        let isFocusedHolder = focusedThread?.holder == m.id
                        let isFocusedParticipant = focusedThread != nil && !isFocusedHolder && (focusedThread?.participants.contains(m.id) == true)
                        let isPreviewTarget = previewLink?.to == m.id || focusedThread?.next == .handOver(to: m.id) || focusedThread?.approval?.to == m.id

                        TeamOrbitNode(
                            member: m,
                            board: board,
                            threadCount: items.count,
                            runningCount: items.filter(\.running).count,
                            isSelected: isSelected,
                            isHot: isHot,
                            isFocusedHolder: isFocusedHolder,
                            isFocusedParticipant: isFocusedParticipant,
                            isIncomingTarget: isPreviewTarget,
                            onTap: {
                                withAnimation(Motion.quick) {
                                    filterAgent = (filterAgent == m.id) ? nil : m.id
                                }
                            },
                            onNewThread: { onNewThread(m.id) },
                            onNewSchedule: { onNewSchedule(m.id) },
                            onEditRole: { onEditRole(m) },
                            onOpenSchedules: onOpenSchedules
                        )
                        .dropDestination(for: String.self) { ids, _ in
                            guard let id = ids.first, let t = board.thread(id), t.holder != m.id, t.handoff == nil else { return false }
                            onDropThread(id, m.id)
                            return true
                        } isTargeted: { inside in
                            withAnimation(Motion.quick) {
                                if inside { targetedAgent = m.id } else if targetedAgent == m.id { targetedAgent = nil }
                            }
                        }
                        .popover(item: popoverBinding(m.id), arrowEdge: .bottom) { h in
                            popoverContent(m, h)
                        }
                        .popover(isPresented: rolePopoverBinding(m.id), arrowEdge: .bottom) {
                            rolePopoverContent(m)
                        }
                    }
                }
                .padding(.top, 24)
                .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Theme.bgRaised.opacity(0.62))
                // Subtle ambient glow from currently working agents
                LinearGradient(
                    colors: [
                        ambientGlowColor.opacity(0.11),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.hairline)
        }
    }

    private var ambientGlowColor: Color {
        if let f = filterAgent { return AgentAura.color(for: f) }
        if let p = previewLink { return AgentAura.color(for: p.to) }
        if let h = focusedThread?.holder { return AgentAura.color(for: h) }
        if let running = board.open.first(where: \.running)?.holder { return AgentAura.color(for: running) }
        return Theme.accent
    }
}

/// Draws ambient constellation rails and glowing animated Bézier relay arcs between agent nodes.
private struct OrbitArcsLayer: View {
    let members: [TeamMember]
    let links: [OrbitLink]
    let animate: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !animate)) { tl in
            let phase = animate ? tl.date.timeIntervalSinceReferenceDate : 0
            GeometryReader { geo in
                let centers = nodeAnchors(width: geo.size.width, count: members.count)
                ZStack {
                    Canvas { ctx, size in
                        guard centers.count >= 2 else { return }

                        // 1. Quiet ambient constellation rail connecting all nodes
                        var baseline = Path()
                        baseline.move(to: CGPoint(x: centers[0].x, y: 28))
                        for i in 1..<centers.count {
                            let a = CGPoint(x: centers[i - 1].x, y: 28)
                            let b = CGPoint(x: centers[i].x, y: 28)
                            let mid = CGPoint(x: (a.x + b.x) / 2, y: 18)
                            baseline.addQuadCurve(to: b, control: mid)
                        }
                        ctx.stroke(baseline, with: .color(Theme.textTertiary.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))

                        // 2. Active & preview relay arcs (zero per-frame blur filters: crisp layered GPU glow strokes)
                        for (idx, link) in links.enumerated() {
                            guard let fromIdx = members.firstIndex(where: { $0.id == link.from }),
                                  let toIdx = members.firstIndex(where: { $0.id == link.to }),
                                  fromIdx != toIdx else { continue }
                            let p0 = CGPoint(x: centers[fromIdx].x, y: 26)
                            let p2 = CGPoint(x: centers[toIdx].x, y: 26)
                            let span = abs(toIdx - fromIdx)
                            let lift: CGFloat = span > 1 ? 4 : (idx.isMultiple(of: 2) ? 10 : 15)
                            let ctrl = CGPoint(x: (p0.x + p2.x) / 2, y: lift)

                            var arc = Path()
                            arc.move(to: p0)
                            arc.addQuadCurve(to: p2, control: ctrl)

                            let fromColor = link.style == .approval ? Theme.attention : AgentAura.color(for: link.from)
                            let toColor = link.style == .approval ? Theme.attention : AgentAura.color(for: link.to)
                            let grad = GraphicsContext.Shading.linearGradient(
                                Gradient(colors: [fromColor, toColor]),
                                startPoint: p0,
                                endPoint: p2
                            )

                            let baseAlpha: Double = link.emphasized ? 0.95 : (link.style == .activeRelay ? 0.45 : 0.75)
                            let lineWidth: CGFloat = link.emphasized ? 2.4 : 1.5

                            // Layered soft outer halo without expensive offscreen Gaussian blur passes
                            ctx.opacity = baseAlpha * 0.14
                            ctx.stroke(arc, with: grad, style: StrokeStyle(lineWidth: lineWidth + 7, lineCap: .round))
                            ctx.opacity = baseAlpha * 0.24
                            ctx.stroke(arc, with: grad, style: StrokeStyle(lineWidth: lineWidth + 3, lineCap: .round))

                            // Core arc stroke
                            ctx.opacity = baseAlpha
                            switch link.style {
                            case .nextHop:
                                ctx.stroke(arc, with: grad, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [6, 5], dashPhase: CGFloat(-phase * 28)))
                            case .handingOff, .approval, .activeRelay:
                                ctx.stroke(arc, with: grad, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                            }

                            // Direction arrowhead near target
                            let arrowT: CGFloat = 0.88
                            let tip = quadPoint(p0, ctrl, p2, t: arrowT)
                            let tan = quadTangent(p0, ctrl, p2, t: arrowT)
                            let angle = atan2(tan.y, tan.x)
                            var head = Path()
                            let len: CGFloat = link.emphasized ? 6.5 : 5.0
                            head.move(to: tip)
                            head.addLine(to: CGPoint(x: tip.x - len * cos(angle - 0.55), y: tip.y - len * sin(angle - 0.55)))
                            head.move(to: tip)
                            head.addLine(to: CGPoint(x: tip.x - len * cos(angle + 0.55), y: tip.y - len * sin(angle + 0.55)))
                            ctx.stroke(head, with: .color(toColor.opacity(baseAlpha)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

                            // Flowing energy particle with radial halo (pure GPU, zero blur filter)
                            if animate && (link.style == .handingOff || link.style == .nextHop || link.style == .approval || link.emphasized) {
                                let speed = link.style == .handingOff ? 0.72 : 0.42
                                let t = CGFloat((phase * speed + Double(idx) * 0.31).truncatingRemainder(dividingBy: 1.0))
                                let pt = quadPoint(p0, ctrl, p2, t: t)
                                let r: CGFloat = link.emphasized ? 3.5 : 2.6
                                let particleColor = fromColor.mix(with: toColor, by: Double(t))
                                let haloR = r * 2.8
                                let haloRect = CGRect(x: pt.x - haloR, y: pt.y - haloR, width: haloR * 2, height: haloR * 2)
                                ctx.opacity = 1
                                ctx.fill(
                                    Path(ellipseIn: haloRect),
                                    with: .radialGradient(
                                        Gradient(colors: [particleColor.opacity(0.65), particleColor.opacity(0)]),
                                        center: pt,
                                        startRadius: 0,
                                        endRadius: haloR
                                    )
                                )
                                ctx.fill(Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.95)))
                            }
                            ctx.opacity = 1
                        }
                    }

                    // Apex pills for labeled links (e.g. "Handing Off…", "Approve", "↻ R3")
                    ForEach(Array(links.enumerated()), id: \.element.id) { idx, link in
                        if let label = link.label,
                           let fromIdx = members.firstIndex(where: { $0.id == link.from }),
                           let toIdx = members.firstIndex(where: { $0.id == link.to }),
                           fromIdx != toIdx,
                           centers.indices.contains(fromIdx), centers.indices.contains(toIdx) {
                            let p0 = CGPoint(x: centers[fromIdx].x, y: 26)
                            let p2 = CGPoint(x: centers[toIdx].x, y: 26)
                            let span = abs(toIdx - fromIdx)
                            let lift: CGFloat = span > 1 ? 4 : (idx.isMultiple(of: 2) ? 10 : 15)
                            let apex = quadPoint(p0, CGPoint(x: (p0.x + p2.x) / 2, y: lift), p2, t: 0.5)
                            let tint = link.style == .approval ? Theme.attention : AgentAura.color(for: link.to)

                            Text(verbatim: label)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(tint)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.bgBase.opacity(0.92), in: Capsule())
                                .overlay { Capsule().strokeBorder(tint.opacity(0.45)) }
                                .position(x: apex.x, y: max(10, apex.y - 4))
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func nodeAnchors(width: CGFloat, count: Int) -> [CGPoint] {
        guard count > 0 else { return [] }
        let spacing: CGFloat = 14
        let cardWidth = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
        return (0..<count).map { i in
            CGPoint(x: CGFloat(i) * (cardWidth + spacing) + cardWidth / 2, y: 26)
        }
    }

    private func quadPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, t: CGFloat) -> CGPoint {
        let mt = 1 - t
        return CGPoint(
            x: mt * mt * p0.x + 2 * mt * t * p1.x + t * t * p2.x,
            y: mt * mt * p0.y + 2 * mt * t * p1.y + t * t * p2.y
        )
    }

    private func quadTangent(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, t: CGFloat) -> CGPoint {
        let mt = 1 - t
        return CGPoint(
            x: 2 * mt * (p1.x - p0.x) + 2 * t * (p2.x - p1.x),
            y: 2 * mt * (p1.y - p0.y) + 2 * t * (p2.y - p1.y)
        )
    }
}

/// One glowing orbital Agent pod inside `TeamOrbitStage`.
private struct TeamOrbitNode: View {
    let member: TeamMember
    let board: TeamBoard
    let threadCount: Int
    let runningCount: Int
    let isSelected: Bool
    let isHot: Bool
    let isFocusedHolder: Bool
    let isFocusedParticipant: Bool
    let isIncomingTarget: Bool
    var onTap: () -> Void
    var onNewThread: () -> Void
    var onNewSchedule: () -> Void
    var onEditRole: () -> Void
    var onOpenSchedules: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var team: TeamModel { .shared }

    private var aura: Color { AgentAura.color(for: member.id) }
    private var presence: TeamPresence { board.presence(of: member.id) }
    private var isWorking: Bool { presence == .working || runningCount > 0 }
    private var isWaiting: Bool { presence == .waitingForYou }

    var body: some View {
        let roleText = team.role(for: member)
        let borderTint: Color = {
            if isHot || isSelected { return aura }
            if isWaiting { return Theme.attention }
            if isIncomingTarget { return aura.opacity(0.85) }
            if isFocusedHolder { return aura.opacity(0.75) }
            if isFocusedParticipant { return aura.opacity(0.45) }
            if isWorking { return aura.opacity(0.35) }
            return Theme.hairline
        }()

        HStack(spacing: 11) {
            // Glowing Orbital Core
            ZStack {
                if isWorking || isHot || isSelected || isIncomingTarget {
                    Circle()
                        .fill(aura.opacity(isHot ? 0.28 : 0.16))
                        .frame(width: 42, height: 42)
                        .blur(radius: 5)
                }
                Circle()
                    .fill(Theme.bgSunken)
                    .frame(width: 36, height: 36)
                    .overlay {
                        if isWorking && !reduceMotion {
                            OrbitSweepRing(color: aura, secondary: AgentAura.secondary(for: member.id))
                        } else {
                            Circle()
                                .strokeBorder(isWaiting ? Theme.attention : (isWorking || isHot || isSelected ? aura : Theme.hairline), lineWidth: (isHot || isSelected || isWaiting) ? 1.8 : 1)
                        }
                    }
                AgentIcon(agent: member.id, size: 19)
            }
            .frame(width: 40, height: 40)

            // Agent Identity + Status
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(verbatim: member.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if member.isRemote {
                        Image(systemName: "server.rack")
                            .font(.caption2)
                            .foregroundStyle(Theme.textTertiary)
                            .help(Text("\(member.name) runs on another computer"))
                    }
                    Spacer(minLength: 2)
                    if hovered || isHot {
                        Button(action: onNewThread) {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(aura)
                                .frame(width: 18, height: 18)
                                .background(aura.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(Text("New thread for \(member.name)"))
                        .transition(.opacity)
                    } else if threadCount > 0 {
                        Text("\(threadCount)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(aura)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(aura.opacity(0.14), in: .capsule)
                    }
                }

                if isHot {
                    Text("Release to hand over")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(aura)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 5) {
                        statusBadge
                        if !roleText.isEmpty {
                            Text(verbatim: "· " + roleText)
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isHot ? aura.opacity(0.16) : isSelected ? aura.opacity(0.12) : Theme.bgBase.opacity(0.75))
        }
        .overlay {
            if isIncomingTarget && !isHot {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderTint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderTint, lineWidth: (isHot || isSelected || isFocusedHolder) ? 1.5 : 1)
            }
        }
        .scaleEffect(isHot ? 1.02 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: onTap)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
        .animation(Motion.quick, value: isHot)
        .animation(Motion.quick, value: isSelected)
        .animation(Motion.quick, value: isIncomingTarget)
        .contextMenu {
            Button("New Thread for \(member.name)…", systemImage: "plus.bubble", action: onNewThread)
            Button("New Schedule for \(member.name)…", systemImage: "clock", action: onNewSchedule)
            Divider()
            Button("Edit Role Label…", systemImage: "tag", action: onEditRole)
        }
    }

    @ViewBuilder private var statusBadge: some View {
        switch presence {
        case .working:
            HStack(spacing: 4) {
                Circle().fill(Theme.running).frame(width: 5.5, height: 5.5)
                Text("Working")
                    .foregroundStyle(Theme.running)
            }
            .font(.caption2.weight(.medium))
        case .waitingForYou:
            HStack(spacing: 3) {
                Image(systemName: "hand.raised.fill")
                Text("Waiting")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.attention)
        case .nextRun(let d):
            Button(action: onOpenSchedules) {
                HStack(spacing: 3) {
                    Image(systemName: "clock")
                    Text("Next \(d.formatted(date: .omitted, time: .shortened))")
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
        case .idle:
            Text("Idle")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
        case .offline:
            Text("Offline")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

/// Smoothly rotating gradient orbital sweep ring driven by CoreAnimation on GPU (ProMotion 120fps, ~0% CPU).
private struct OrbitSweepRing: View {
    let color: Color
    let secondary: Color
    @State private var spinning = false

    var body: some View {
        Circle()
            .strokeBorder(
                AngularGradient(
                    gradient: Gradient(colors: [color.opacity(0.16), color, secondary, color.opacity(0.16)]),
                    center: .center
                ),
                lineWidth: 2
            )
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) {
                    spinning = true
                }
            }
    }
}
