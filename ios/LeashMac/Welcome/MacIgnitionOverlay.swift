import AppKit
import SwiftUI

/// 0.95s Apple / Teenage-Engineering-grade cold-boot Orbit ignition ritual for Leash Mac.
///
/// - Stage 1 (0.00–0.28s): Orbit veil with expanding hairline orbital ring, 36-tick radial dial, and ambient glow.
/// - Stage 2 (0.20–0.62s): Sequential 85ms spring ignition of agent avionics nodes (Agy / Claude / Codex),
///   status micro-dots, Leash Orbit emblem, and tracked monospaced `"ORBIT ONLINE"`.
/// - Stage 3 (0.62–0.95s): Scale `1.0 -> 1.04` and opacity -> 0 dissolve, calling `onFinish()`.
/// - Non-blocking: click or any key press immediately dissolves; Reduce Motion performs a 0.25s crossfade.
struct MacIgnitionOverlay: View {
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
    var freezeAtPeak: Bool = false
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var ringScale: CGFloat = 0.86
    @State private var ringTrim: CGFloat = 0.0
    @State private var ringOpacity: Double = 0.0
    @State private var glowOpacity: Double = 0.0
    @State private var emblemScale: CGFloat = 0.84
    @State private var emblemOpacity: Double = 0.0
    @State private var statusVisible = false
    @State private var ignitedCount = 0
    @State private var snapshotNodes: [AvionicsNode] = []

    @State private var stageScale: CGFloat = 1.0
    @State private var overlayOpacity: Double = 1.0
    @State private var dismissing = false
    @State private var finished = false
    @State private var started = false
    @State private var sequenceTask: Task<Void, Never>?
    @State private var keyMonitor: Any?

    private var activeNodes: [AvionicsNode] {
        snapshotNodes.isEmpty ? Self.resolveNodes(from: agents) : snapshotNodes
    }

    var body: some View {
        ZStack {
            orbitVeil
            ZStack {
                ambientBloom
                VStack(spacing: 26) {
                    orbitalDial
                    avionicsDeck
                }
            }
            .scaleEffect(stageScale)
        }
        .opacity(overlayOpacity)
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { dismissImmediately() }
        .onAppear { startIfNeeded() }
        .onDisappear {
            sequenceTask?.cancel()
            sequenceTask = nil
            removeKeyMonitor()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Leash Orbit Online"))
    }

    // MARK: - Backdrop & Ambient Glow

    private var orbitVeil: some View {
        ZStack {
            if colorScheme == .dark {
                Color(paletteHex: 0x07080D)
                RadialGradient(
                    colors: [Color(paletteHex: 0x111526, opacity: 0.72), Color(paletteHex: 0x07080D, opacity: 0.96)],
                    center: .center, startRadius: 20, endRadius: 520
                )
            } else {
                Theme.macCanvas
                RadialGradient(
                    colors: [Color(paletteHex: 0xEEF1FA, opacity: 0.78), Theme.macCanvas],
                    center: .center, startRadius: 20, endRadius: 520
                )
            }
        }
    }

    private var ambientBloom: some View {
        let dark = colorScheme == .dark
        return ZStack {
            RadialGradient(
                colors: [
                    AgentAura.color(for: "agy").opacity(dark ? 0.16 : 0.11),
                    AgentAura.color(for: "codex").opacity(dark ? 0.05 : 0.03),
                    .clear,
                ],
                center: .center, startRadius: 8, endRadius: 270
            )
            RadialGradient(
                colors: [AgentAura.color(for: "claude").opacity(dark ? 0.07 : 0.05), .clear],
                center: UnitPoint(x: 0.54, y: 0.46), startRadius: 4, endRadius: 190
            )
        }
        .opacity(glowOpacity)
        .allowsHitTesting(false)
    }

    // MARK: - Ignition Instrument Stage

    private var orbitalDial: some View {
        let dark = colorScheme == .dark
        let ringColor = dark ? Color.white.opacity(0.14) : Color(paletteHex: 0x0F172A, opacity: 0.12)
        let agy = AgentAura.color(for: "agy")
        let claude = AgentAura.color(for: "claude")
        let codex = AgentAura.color(for: "codex")

        return ZStack {
            Circle()
                .stroke(ringColor, lineWidth: 0.75)
                .frame(width: 214, height: 214)
                .opacity(ringOpacity)

            OrbitalTickDial(
                diameter: 184,
                tickColor: dark ? Color.white.opacity(0.16) : Color(paletteHex: 0x0F172A, opacity: 0.14),
                cardinalColor: dark ? Color.white.opacity(0.36) : Color(paletteHex: 0x0F172A, opacity: 0.30)
            )
            .opacity(ringOpacity * 0.92)

            Circle()
                .trim(from: 0, to: ringTrim)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(stops: [
                            .init(color: agy.opacity(0.18), location: 0.0),
                            .init(color: agy.opacity(0.85), location: 0.34),
                            .init(color: claude.opacity(0.75), location: 0.66),
                            .init(color: codex.opacity(0.92), location: 0.96),
                            .init(color: agy.opacity(0.18), location: 1.0),
                        ]),
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 1.35, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: 214, height: 214)
                .opacity(ringOpacity)

            VStack(spacing: 12) {
                orbitEmblem
                    .scaleEffect(emblemScale)
                    .opacity(emblemOpacity)

                HStack(spacing: 6) {
                    Circle()
                        .fill(Theme.success)
                        .frame(width: 4.5, height: 4.5)
                        .overlay {
                            if !dark {
                                Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                            }
                        }
                        .shadow(color: dark ? Theme.success.opacity(0.75) : .clear, radius: dark ? 4 : 0)
                    Text(verbatim: "ORBIT ONLINE")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(2.8)
                        .foregroundStyle(dark ? Color.white.opacity(0.76) : Theme.textSecondary)
                }
                .opacity(statusVisible ? 1 : 0)
                .offset(y: statusVisible ? 0 : 4)
            }
        }
        .scaleEffect(ringScale)
    }

    private var orbitEmblem: some View {
        let dark = colorScheme == .dark
        let agy = AgentAura.color(for: "agy")
        let secondary = AgentAura.secondary(for: "agy")
        let rim = dark ? Color.white.opacity(0.32) : Color(paletteHex: 0x0F172A, opacity: 0.24)

        return ZStack {
            Circle()
                .strokeBorder(
                    LinearGradient(colors: [rim, agy.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: dark ? 1.1 : 0.85
                )
                .frame(width: 40, height: 40)

            Circle()
                .strokeBorder(agy.opacity(dark ? 0.35 : 0.28), style: StrokeStyle(lineWidth: 0.8, dash: [2.5, 3.5]))
                .frame(width: 26, height: 26)

            Circle()
                .fill(RadialGradient(colors: [dark ? .white : agy, secondary], center: .center, startRadius: 0.5, endRadius: 6))
                .frame(width: 7.5, height: 7.5)
                .shadow(color: dark ? agy.opacity(0.65) : .clear, radius: dark ? 6 : 0)

            Circle()
                .fill(dark ? Color(paletteHex: 0xF0F6FF) : agy)
                .frame(width: 4, height: 4)
                .offset(x: 14, y: -14)
        }
        .frame(width: 44, height: 44)
    }

    private var avionicsDeck: some View {
        HStack(spacing: 14) {
            ForEach(Array(activeNodes.enumerated()), id: \.element.id) { index, node in
                avionicsNodeView(node, ignited: index < ignitedCount)
            }
        }
    }

    private func avionicsNodeView(_ node: AvionicsNode, ignited: Bool) -> some View {
        let aura = AgentAura.color(for: node.id)
        let secondary = AgentAura.secondary(for: node.id)
        let dark = colorScheme == .dark
        let dotColor = node.isReady ? aura : Theme.attention
        let capsuleBorder = dark
            ? aura.opacity(ignited ? 0.28 : 0.06)
            : Color(paletteHex: 0x0F172A, opacity: ignited ? 0.11 : 0.05)

        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(dark ? Color.white.opacity(0.05) : Color(paletteHex: 0x0F172A, opacity: 0.03))
                    .frame(width: 26, height: 26)
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                aura.opacity(ignited ? (dark ? 0.80 : 0.52) : 0.16),
                                secondary.opacity(ignited ? (dark ? 0.38 : 0.24) : 0.08),
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: dark ? 1.0 : 0.5
                    )
                    .frame(width: 26, height: 26)
                AgentIcon(agent: node.id, size: 13.5)
            }
            .shadow(color: dark && ignited ? aura.opacity(0.38) : .clear, radius: dark ? 8 : 0)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: node.callsign)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(dark ? Color.white.opacity(0.86) : Theme.textPrimary)

                HStack(spacing: 4) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 4, height: 4)
                        .overlay {
                            if !dark {
                                Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5)
                            }
                        }
                        .shadow(color: dark ? dotColor.opacity(0.75) : .clear, radius: dark ? 3 : 0)
                    Text(verbatim: node.isReady ? "RDY" : "SYNC")
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .tracking(1.0)
                        .foregroundStyle(dark ? Color.white.opacity(0.44) : Theme.textTertiary)
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 11)
        .padding(.vertical, 6)
        .background(Capsule(style: .continuous).fill(dark ? Color.white.opacity(0.035) : Color.white.opacity(0.88)))
        .overlay(Capsule(style: .continuous).strokeBorder(capsuleBorder, lineWidth: dark ? 0.75 : 0.5))
        .scaleEffect(ignited ? 1.0 : 0.84)
        .opacity(ignited ? 1.0 : 0.0)
        .offset(y: ignited ? 0 : 6)
    }

    // MARK: - Choreography & Dismiss

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        let frozenNodes = Self.resolveNodes(from: agents)
        snapshotNodes = frozenNodes
        if freezeAtPeak {
            ringScale = 1.0; ringTrim = 1.0; ringOpacity = 1.0; glowOpacity = 1.0
            emblemScale = 1.0; emblemOpacity = 1.0; statusVisible = true
            ignitedCount = frozenNodes.count
            return
        }
        LeashSoundEngine.shared.play(.ignition)
        installKeyMonitor()

        if reduceMotion {
            ringScale = 1.0
            ringTrim = 1.0
            ringOpacity = 1.0
            glowOpacity = 0.85
            emblemScale = 1.0
            emblemOpacity = 1.0
            statusVisible = true
            ignitedCount = frozenNodes.count

            sequenceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, !dismissing else { return }
                dismissing = true
                withAnimation(.easeOut(duration: 0.25)) { overlayOpacity = 0.0 }
                try? await Task.sleep(for: .milliseconds(255))
                guard !Task.isCancelled else { return }
                completeOnce()
            }
            return
        }

        // Stage 1 (0.00–0.28s): Orbital ring blooms with organic spring; arc sweep & emblem stagger behind.
        withAnimation(.spring(duration: 0.46, bounce: 0.14)) {
            ringScale = 1.0
            ringOpacity = 1.0
            glowOpacity = 1.0
        }

        let nodeCount = frozenNodes.count
        sequenceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled, !dismissing else { return }
            withAnimation(.easeOut(duration: 0.30)) { ringTrim = 1.0 }

            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, !dismissing else { return }
            withAnimation(.spring(duration: 0.42, bounce: 0.26)) {
                emblemScale = 1.0
                emblemOpacity = 1.0
            }

            // Stage 2 (0.20–0.62s): Sequential 85ms spring stagger for avionics nodes + status line.
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, !dismissing else { return }
            withAnimation(.easeOut(duration: 0.20)) { statusVisible = true }

            let stepMs = 85
            var elapsedMs = 200
            for idx in 0..<nodeCount {
                withAnimation(.spring(duration: 0.30, bounce: 0.20)) { ignitedCount = idx + 1 }
                if idx + 1 < nodeCount {
                    try? await Task.sleep(for: .milliseconds(stepMs))
                    elapsedMs += stepMs
                    guard !Task.isCancelled, !dismissing else { return }
                }
            }

            let holdMs = max(0, 620 - elapsedMs)
            if holdMs > 0 {
                try? await Task.sleep(for: .milliseconds(holdMs))
                guard !Task.isCancelled, !dismissing else { return }
            }

            // Stage 3 (0.62–0.95s): Scale 1.0 -> 1.04 and dissolve to opacity 0.
            dismissing = true
            removeKeyMonitor()
            withAnimation(.timingCurve(0.40, 0.0, 0.20, 1.0, duration: 0.33)) {
                stageScale = 1.04
                overlayOpacity = 0.0
            }
            try? await Task.sleep(for: .milliseconds(335))
            guard !Task.isCancelled else { return }
            completeOnce()
        }
    }

    private func dismissImmediately() {
        guard !dismissing, !finished else { return }
        dismissing = true
        sequenceTask?.cancel()
        removeKeyMonitor()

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
        removeKeyMonitor()
        onFinish()
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            Task { @MainActor in dismissImmediately() }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    // MARK: - Avionics Node Resolution

    private static let canonicalOrder = ["agy", "claude", "codex"]

    private static func resolveNodes(from agents: [AgentInfo]) -> [AvionicsNode] {
        guard !agents.isEmpty else {
            return canonicalOrder.map { AvionicsNode(id: $0, callsign: callsign(for: $0, fallback: $0), isReady: true) }
        }
        let sorted = agents.sorted { lhs, rhs in
            let li = canonicalOrder.firstIndex(of: lhs.id) ?? canonicalOrder.count
            let ri = canonicalOrder.firstIndex(of: rhs.id) ?? canonicalOrder.count
            return li != ri ? li < ri : lhs.id < rhs.id
        }
        return Array(sorted.prefix(4)).map {
            AvionicsNode(id: $0.id, callsign: callsign(for: $0.id, fallback: $0.label), isReady: $0.isReady)
        }
    }

    private static func callsign(for id: String, fallback: String) -> String {
        switch id {
        case "agy": "AGY"
        case "claude": "CLAUDE"
        case "codex": "CODEX"
        default: String(fallback.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8)).uppercased()
        }
    }
}

// MARK: - Supporting Avionics Primitives

private struct AvionicsNode: Identifiable {
    let id: String
    let callsign: String
    let isReady: Bool
}

/// Static 36-tick precision radial dial rendered once in a lightweight GPU Canvas.
private struct OrbitalTickDial: View {
    let diameter: CGFloat
    let tickColor: Color
    let cardinalColor: Color

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let outerRadius = min(size.width, size.height) * 0.5
            let totalTicks = 36

            for idx in 0..<totalTicks {
                let isCardinal = idx % 9 == 0
                let tickLength: CGFloat = isCardinal ? 6.5 : 3.2
                let angle = (Double(idx) / Double(totalTicks)) * (.pi * 2) - (.pi * 0.5)
                let cosA = CGFloat(cos(angle))
                let sinA = CGFloat(sin(angle))

                var path = Path()
                path.move(to: CGPoint(x: center.x + (outerRadius - tickLength) * cosA, y: center.y + (outerRadius - tickLength) * sinA))
                path.addLine(to: CGPoint(x: center.x + outerRadius * cosA, y: center.y + outerRadius * sinA))
                ctx.stroke(path, with: .color(isCardinal ? cardinalColor : tickColor), lineWidth: isCardinal ? 1.1 : 0.7)
            }
        }
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }
}
