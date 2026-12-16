#if os(iOS)
import SwiftUI

/// 0.95s Apple / Teenage-Engineering-grade cold-boot Orbit ignition ritual for iPhone.
/// - Stage 1 (0.00–0.28s): Orbit veil, 36-tick GPU Canvas dial, sweeping accent arc, emblem, ignition SFX.
/// - Stage 2 (0.20–0.65s): Sequential 85ms jelly ignition of up to 3 agent nodes with ascending Taptic pulses.
/// - Stage 3 (0.65–0.95s): Scale 1.0 -> 1.045 & opacity dissolve, calling `onFinish()`.
struct IOSIgnitionOverlay: View {
    static let enabledDefaultsKey = "leash.ignitionAnimationEnabled"

    static var isEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: enabledDefaultsKey) == nil
                ? true
                : UserDefaults.standard.bool(forKey: enabledDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
    }

    let agents: [AgentInfo]
    var replayMode: Bool = false
    var freezeAtPeak: Bool = false
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var ringScale: CGFloat = 0.84
    @State private var ringTrim: CGFloat = 0.0
    @State private var ringOpacity: Double = 0.0
    @State private var glowOpacity: Double = 0.0
    @State private var emblemScale: CGFloat = 0.80
    @State private var emblemOpacity: Double = 0.0
    @State private var statusVisible = false
    @State private var ignitedCount = 0
    @State private var snapshotNodes: [OrbitAvionicsNode] = []

    @State private var stageScale: CGFloat = 1.0
    @State private var overlayOpacity: Double = 1.0
    @State private var dismissing = false
    @State private var finished = false
    @State private var started = false
    @State private var sequenceTask: Task<Void, Never>?

    private var activeNodes: [OrbitAvionicsNode] {
        snapshotNodes.isEmpty ? Self.resolveNodes(from: agents) : snapshotNodes
    }

    var body: some View {
        ZStack {
            orbitVeil
            ZStack {
                ambientBloom
                VStack(spacing: 28) {
                    orbitalDial
                    avionicsDeck
                }
                .padding(.horizontal, 18)
            }
            .scaleEffect(stageScale)
        }
        .opacity(overlayOpacity)
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { dismissImmediately() }
        .onAppear { startIfNeeded() }
        .onDisappear { sequenceTask?.cancel(); sequenceTask = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Leash Orbit"))
        .accessibilityHint(Text("Tap anywhere to skip"))
    }

    // MARK: - Backdrop & Ambient Glow

    private var orbitVeil: some View {
        let dark = colorScheme == .dark
        return ZStack {
            Theme.bgBase
            RadialGradient(
                colors: [
                    dark ? Color(paletteHex: 0x111526, opacity: 0.78) : Color(paletteHex: 0xE6EAF8, opacity: 0.82),
                    Theme.bgBase,
                ],
                center: .center, startRadius: 16, endRadius: 380
            )
        }
    }

    private var ambientBloom: some View {
        let dark = colorScheme == .dark
        let agy = Theme.agentTint(for: "agy")
        let claude = Theme.agentTint(for: "claude")
        let codex = Theme.agentTint(for: "codex")
        return ZStack {
            RadialGradient(
                colors: [agy.opacity(dark ? 0.18 : 0.12), codex.opacity(dark ? 0.06 : 0.04), .clear],
                center: .center, startRadius: 6, endRadius: 230
            )
            RadialGradient(
                colors: [claude.opacity(dark ? 0.08 : 0.05), .clear],
                center: UnitPoint(x: 0.56, y: 0.44), startRadius: 4, endRadius: 165
            )
        }
        .opacity(glowOpacity)
        .allowsHitTesting(false)
    }

    // MARK: - Orbital Dial & Avionics Nodes

    private var orbitalDial: some View {
        let dark = colorScheme == .dark
        let agy = Theme.agentTint(for: "agy")
        let claude = Theme.agentTint(for: "claude")
        let codex = Theme.agentTint(for: "codex")
        let ringColor = dark ? Color.white.opacity(0.14) : Color(paletteHex: 0x0F172A, opacity: 0.12)

        return ZStack {
            Circle().stroke(ringColor, lineWidth: 0.75).frame(width: 196, height: 196).opacity(ringOpacity)

            OrbitTickDialCanvas(
                diameter: 168,
                tickColor: dark ? Color.white.opacity(0.16) : Color(paletteHex: 0x0F172A, opacity: 0.14),
                cardinalColor: dark ? Color.white.opacity(0.40) : Color(paletteHex: 0x0F172A, opacity: 0.32)
            )
            .opacity(ringOpacity * 0.94)

            Circle()
                .trim(from: 0, to: ringTrim)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(stops: [
                            .init(color: agy.opacity(0.16), location: 0.0),
                            .init(color: agy.opacity(0.90), location: 0.34),
                            .init(color: claude.opacity(0.80), location: 0.66),
                            .init(color: codex.opacity(0.94), location: 0.96),
                            .init(color: agy.opacity(0.16), location: 1.0),
                        ]),
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: 196, height: 196)
                .opacity(ringOpacity)

            VStack(spacing: 12) {
                orbitEmblem.scaleEffect(emblemScale).opacity(emblemOpacity)

                HStack(spacing: 6) {
                    let anyReady = activeNodes.contains(where: \.isReady)
                    let dotTint = anyReady ? Theme.success : Theme.accent
                    Circle().fill(dotTint).frame(width: 5, height: 5)
                        .shadow(color: dark ? dotTint.opacity(0.75) : .clear, radius: dark ? 4 : 0)
                    Text(verbatim: anyReady ? "ORBIT ONLINE" : "ORBIT SYNC")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(2.6)
                        .foregroundStyle(dark ? Color.white.opacity(0.78) : Theme.textSecondary)
                }
                .opacity(statusVisible ? 1 : 0)
                .offset(y: statusVisible ? 0 : 4)
            }
        }
        .scaleEffect(ringScale)
    }

    private var orbitEmblem: some View {
        let dark = colorScheme == .dark
        let agy = Theme.agentTint(for: "agy")
        let rim = dark ? Color.white.opacity(0.32) : Color(paletteHex: 0x0F172A, opacity: 0.24)
        return ZStack {
            Circle()
                .strokeBorder(LinearGradient(colors: [rim, agy.opacity(0.62)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: dark ? 1.1 : 0.9)
                .frame(width: 42, height: 42)
            Circle()
                .strokeBorder(agy.opacity(dark ? 0.38 : 0.30), style: StrokeStyle(lineWidth: 0.85, dash: [2.5, 3.5]))
                .frame(width: 28, height: 28)
            Circle()
                .fill(RadialGradient(colors: [dark ? .white : agy, Theme.accent], center: .center, startRadius: 0.5, endRadius: 6))
                .frame(width: 8, height: 8)
                .shadow(color: dark ? agy.opacity(0.65) : .clear, radius: dark ? 6 : 0)
            Circle().fill(dark ? Color(paletteHex: 0xF0F6FF) : agy).frame(width: 4.5, height: 4.5).offset(x: 15, y: -15)
        }
        .frame(width: 46, height: 46)
    }

    private var avionicsDeck: some View {
        HStack(spacing: 10) {
            ForEach(Array(activeNodes.enumerated()), id: \.element.id) { index, node in
                avionicsNodeView(node, ignited: index < ignitedCount)
            }
        }
    }

    private func avionicsNodeView(_ node: OrbitAvionicsNode, ignited: Bool) -> some View {
        let tint = Theme.agentTint(for: node.id)
        let dark = colorScheme == .dark
        let dotColor = node.isReady ? tint : Theme.attention
        let border = dark ? tint.opacity(ignited ? 0.34 : 0.08) : Color(paletteHex: 0x0F172A, opacity: ignited ? 0.12 : 0.05)

        return HStack(spacing: 7) {
            ZStack {
                Circle().fill(dark ? Color.white.opacity(0.06) : Color(paletteHex: 0x0F172A, opacity: 0.04)).frame(width: 24, height: 24)
                Circle().strokeBorder(tint.opacity(ignited ? (dark ? 0.78 : 0.55) : 0.16), lineWidth: dark ? 1.0 : 0.7).frame(width: 24, height: 24)
                AgentIcon(agent: node.id, size: 13)
            }
            .shadow(color: dark && ignited ? tint.opacity(0.38) : .clear, radius: dark ? 7 : 0)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: node.callsign)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced)).tracking(1.0)
                    .foregroundStyle(dark ? Color.white.opacity(0.88) : Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 3.5) {
                    Circle().fill(dotColor).frame(width: 4, height: 4)
                        .shadow(color: dark ? dotColor.opacity(0.75) : .clear, radius: dark ? 3 : 0)
                    Text(verbatim: node.isReady ? "RDY" : "SYNC")
                        .font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(0.8)
                        .foregroundStyle(dark ? Color.white.opacity(0.48) : Theme.textTertiary).lineLimit(1)
                }
            }
        }
        .padding(.leading, 5).padding(.trailing, 9).padding(.vertical, 5.5)
        .background(Capsule(style: .continuous).fill(dark ? Color.white.opacity(0.045) : Theme.bgRaised))
        .overlay(Capsule(style: .continuous).strokeBorder(border, lineWidth: dark ? 0.8 : 0.6))
        .scaleEffect(ignited ? 1.0 : 0.82)
        .opacity(ignited ? 1.0 : 0.0)
        .offset(y: ignited ? 0 : 7)
    }

    // MARK: - Choreography & Dismiss

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        let frozenNodes = Self.resolveNodes(from: agents)
        snapshotNodes = frozenNodes
        if freezeAtPeak {
            ringScale = 1.0; ringTrim = 1.0; ringOpacity = 1.0; glowOpacity = 0.92
            emblemScale = 1.0; emblemOpacity = 1.0; statusVisible = true; ignitedCount = frozenNodes.count
            return
        }
        LeashSoundEngine.shared.play(.ignition, force: replayMode)

        if reduceMotion {
            ringScale = 1.0; ringTrim = 1.0; ringOpacity = 1.0; glowOpacity = 0.85
            emblemScale = 1.0; emblemOpacity = 1.0; statusVisible = true; ignitedCount = frozenNodes.count
            sequenceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, !dismissing else { return }
                dismissing = true
                withAnimation(.easeOut(duration: 0.25)) { overlayOpacity = 0.0 }
                try? await Task.sleep(for: .milliseconds(255))
                guard !Task.isCancelled else { return }
                completeOnce()
            }
            return
        }

        Haptics.prepare(.light)
        withAnimation(.spring(duration: 0.42, bounce: 0.16)) {
            ringScale = 1.0; ringOpacity = 1.0; glowOpacity = 1.0
        }

        let nodeCount = frozenNodes.count
        let pulseIntensities: [CGFloat] = [0.45, 0.65, 0.85]
        sequenceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled, !dismissing else { return }
            withAnimation(.easeOut(duration: 0.25)) { ringTrim = 1.0 }

            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, !dismissing else { return }
            withAnimation(.spring(duration: 0.38, bounce: 0.28)) { emblemScale = 1.0; emblemOpacity = 1.0 }

            try? await Task.sleep(for: .milliseconds(135))
            guard !Task.isCancelled, !dismissing else { return }
            withAnimation(.easeOut(duration: 0.18)) { statusVisible = true }

            let stepMs = 85
            var elapsedMs = 200
            for idx in 0..<nodeCount {
                Haptics.impact(.light, intensity: pulseIntensities[min(idx, pulseIntensities.count - 1)])
                withAnimation(.spring(response: 0.34, dampingFraction: 0.68)) { ignitedCount = idx + 1 }
                if idx + 1 < nodeCount {
                    try? await Task.sleep(for: .milliseconds(stepMs))
                    elapsedMs += stepMs
                    guard !Task.isCancelled, !dismissing else { return }
                }
            }

            let holdMs = max(0, 650 - elapsedMs)
            if holdMs > 0 {
                try? await Task.sleep(for: .milliseconds(holdMs))
                guard !Task.isCancelled, !dismissing else { return }
            }

            dismissing = true
            withAnimation(.timingCurve(0.40, 0.0, 0.20, 1.0, duration: 0.30)) {
                stageScale = 1.045; overlayOpacity = 0.0
            }
            try? await Task.sleep(for: .milliseconds(305))
            guard !Task.isCancelled else { return }
            completeOnce()
        }
    }

    private func dismissImmediately() {
        guard !dismissing, !finished else { return }
        dismissing = true
        sequenceTask?.cancel()
        Haptics.selection()
        let duration = reduceMotion ? 0.14 : 0.18
        withAnimation(.easeOut(duration: duration)) {
            if !reduceMotion { stageScale = 1.035 }
            overlayOpacity = 0.0
        }
        sequenceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000) + 15))
            guard !Task.isCancelled else { return }
            completeOnce()
        }
    }

    private func completeOnce() {
        guard !finished else { return }
        finished = true
        onFinish()
    }

    // MARK: - Avionics Node Resolution

    private static let canonicalOrder = ["agy", "claude", "codex"]

    private static func resolveNodes(from agents: [AgentInfo]) -> [OrbitAvionicsNode] {
        guard !agents.isEmpty else {
            return canonicalOrder.map { OrbitAvionicsNode(id: $0, callsign: callsign(for: $0, fallback: $0), isReady: false) }
        }
        let sorted = agents.sorted { lhs, rhs in
            let li = canonicalOrder.firstIndex(of: lhs.id) ?? canonicalOrder.count
            let ri = canonicalOrder.firstIndex(of: rhs.id) ?? canonicalOrder.count
            return li != ri ? li < ri : lhs.id < rhs.id
        }
        return Array(sorted.prefix(3)).map {
            OrbitAvionicsNode(id: $0.id, callsign: callsign(for: $0.id, fallback: $0.label), isReady: $0.isReady)
        }
    }

    private static func callsign(for id: String, fallback: String) -> String {
        switch id {
        case "agy": "AGY"
        case "claude": "CLAUDE"
        case "codex": "CODEX"
        default: String(fallback.trimmingCharacters(in: .whitespacesAndNewlines).prefix(6)).uppercased()
        }
    }
}

private struct OrbitAvionicsNode: Identifiable {
    let id: String
    let callsign: String
    let isReady: Bool
}

/// 36-tick radial orbital dial rendered once in a zero-layout GPU Canvas.
private struct OrbitTickDialCanvas: View {
    let diameter: CGFloat
    let tickColor: Color
    let cardinalColor: Color

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let outerRadius = min(size.width, size.height) * 0.5
            for idx in 0..<36 {
                let isCardinal = idx % 9 == 0
                let len: CGFloat = isCardinal ? 6.5 : 3.2
                let angle = (Double(idx) / 36.0) * (.pi * 2) - (.pi * 0.5)
                let cosA = CGFloat(cos(angle)), sinA = CGFloat(sin(angle))
                var path = Path()
                path.move(to: CGPoint(x: center.x + (outerRadius - len) * cosA, y: center.y + (outerRadius - len) * sinA))
                path.addLine(to: CGPoint(x: center.x + outerRadius * cosA, y: center.y + outerRadius * sinA))
                ctx.stroke(path, with: .color(isCardinal ? cardinalColor : tickColor), lineWidth: isCardinal ? 1.15 : 0.7)
            }
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }
}
#endif
