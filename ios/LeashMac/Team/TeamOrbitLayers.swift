import SwiftUI

/// Draws ambient constellation rails and glowing animated Bézier relay arcs between agent nodes.
struct OrbitArcsLayer: View {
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
struct TeamOrbitNode: View {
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
struct OrbitSweepRing: View {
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
