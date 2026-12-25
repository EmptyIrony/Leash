import SwiftUI

/// Razor-thin (2–2.5pt) GPU-friendly kinetic light vein for the top hairline of a composer card or active workspace
/// on both macOS and iOS.
///
/// States:
/// - Idle: calm ultra-faint agent hairline (zero timers, zero wakeups).
/// - Launch Impulse (`launchTick`): center-out luminous pulse (~0.48s) in the agent's aura.
/// - Attention (`hasPendingAttention`): warm amber double-heartbeat breathing glow.
/// - Thinking / Tools (`store.running`): warm sand (`Theme.thoughtInk`) breathing ribbon or aura dual-node cadence.
/// - Streaming (`store.running`): speed-reactive luminous ribbon responding continuously to live `tok/s`.
/// - Turn Settle (`settleTick`): brief ~0.65s edge-to-center convergence shimmer ("落印") in `Theme.success` / aura.
struct LivingHorizonBar: View {
    let store: ChatStore
    var hasPendingAttention: Bool = false
    var launchTick: Int = 0
    var settleTick: Int = 0
    var height: CGFloat = 2.25

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.isWindowVisible) private var windowVisible
    #endif

    @State private var clock = LivingHorizonClock()
    @State private var launchProgress: CGFloat = 0
    @State private var launchOpacity: Double = 0
    @State private var launchTask: Task<Void, Never>?

    @State private var settleProgress: CGFloat = 0
    @State private var settleOpacity: Double = 0
    @State private var settleSealOpacity: Double = 0
    @State private var settleTask: Task<Void, Never>?

    private var auraPrimary: Color { Self.primaryAura(for: store.agent) }
    private var auraSecondary: Color { Self.secondaryAura(for: store.agent) }

    var body: some View {
        ZStack {
            baseLayer
                .animation(Motion.quick, value: hasPendingAttention)
                .animation(Motion.quick, value: store.running)
            launchImpulseLayer
            settleSealLayer
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: store.sessionId) { _, _ in
            resetTransientState()
        }
        .onChange(of: store.running) { _, isRunning in
            if !isRunning { clock.reset() }
        }
        .onChange(of: launchTick) { oldValue, newValue in
            guard newValue != oldValue else { return }
            triggerLaunchImpulse()
        }
        .onChange(of: settleTick) { oldValue, newValue in
            guard newValue != oldValue else { return }
            triggerSettleSeal()
        }
        .onDisappear {
            resetTransientState()
        }
    }

    // MARK: - Base Horizon Layer

    @ViewBuilder
    private var baseLayer: some View {
        if hasPendingAttention {
            attentionLayer.transition(.opacity)
        } else if store.running {
            runningLayer.transition(.opacity)
        } else {
            idleHairline.transition(.opacity)
        }
    }

    /// Ultra-faint anodized hairline at rest (zero timers or active animations).
    private var idleHairline: some View {
        let opacity = colorScheme == .dark ? 0.10 : 0.08
        return taperedRibbon(edge: auraPrimary, core: auraPrimary, opacity: opacity, edgeRatio: 1.0)
    }

    /// Warm amber double-heartbeat breathing glow when user approval or input is pending.
    @ViewBuilder
    private var attentionLayer: some View {
        if reduceMotion {
            taperedRibbon(edge: Theme.attention, core: Theme.attention, opacity: 0.65)
        } else {
            PhaseAnimator(HeartbeatPhase.allCases) { phase in
                let core = colorScheme == .dark ? Color(paletteHex: 0xFFE6B0) : Theme.attention
                ZStack {
                    taperedRibbon(edge: Theme.attention, core: Theme.attention, opacity: 0.16 + 0.18 * phase.intensity)
                    taperedRibbon(edge: Theme.attention, core: core, opacity: 0.92 * phase.intensity)
                        .scaleEffect(x: phase.spanScale, y: 1, anchor: .center)
                }
            } animation: { $0.animation }
        }
    }

    /// Active running horizon: mounts a lightweight animation timeline ONLY while `store.running`.
    @ViewBuilder
    private var runningLayer: some View {
        if reduceMotion {
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                let snap = store.liveTelemetrySnapshot(at: ctx.date)
                let edge: Color = snap.phase == .thinking ? Theme.thoughtInk : auraPrimary
                let core: Color = snap.phase == .thinking ? Theme.thoughtInk : auraSecondary
                taperedRibbon(edge: edge, core: core, opacity: snap.phase == .thinking ? 0.52 : 0.72)
                    .animation(Motion.quick, value: snap.phase)
            }
        } else {
            #if os(iOS)
            let power = IOSPowerPolicy.shared
            TimelineView(.animation(minimumInterval: power.ambientFrameInterval, paused: power.pauseAmbientAnimations)) { ctx in
                runningCanvas(frame: clock.step(to: ctx.date, store: store))
            }
            #else
            MacLivingHorizonLayerView(
                store: store,
                primary: auraPrimary,
                secondary: auraSecondary,
                dark: colorScheme == .dark,
                animate: controlActiveState != .inactive && windowVisible
            )
            #endif
        }
    }

    /// Pure GPU Canvas pass for thinking, tools, and speed-reactive streaming phases.
    func runningCanvas(frame: LivingHorizonFrame) -> some View {
        Self.runningCanvas(frame: frame, primary: auraPrimary, secondary: auraSecondary, dark: colorScheme == .dark)
    }

    static func runningCanvas(frame: LivingHorizonFrame, primary: Color, secondary: Color, dark: Bool) -> some View {
        let thought = Theme.thoughtInk

        return Canvas { ctx, size in
            guard size.width > 1, size.height > 0 else { return }
            let w = size.width
            let h = size.height
            let fullRect = CGRect(origin: .zero, size: size)

            // 1. Thinking: soft warm sand breathing ribbon with meditative lateral swell.
            if frame.thinkingMix > 0.005 {
                let breath = 0.5 + 0.5 * sin(frame.breathPhase)
                let alpha = frame.thinkingMix
                let track = (dark ? 0.16 : 0.18) * alpha * (0.75 + 0.25 * breath)
                Self.fillSymmetric(ctx, rect: fullRect, edge: thought, core: thought, edgeAlpha: track, coreAlpha: track * 1.35, edgeStop: 0.16)

                let bandW = max(w * (0.46 + 0.14 * breath), 110)
                let startX = w * 0.5 + sin(frame.breathPhase * 0.55) * (w * 0.16) - bandW * 0.5
                let peak = (dark ? 0.68 : 0.72) * alpha * (0.52 + 0.48 * breath)
                let coreColor = dark ? Color(paletteHex: 0xE6D5BC) : thought
                Self.fillSymmetric(ctx, rect: CGRect(x: startX, y: 0, width: bandW, height: h), edge: thought, core: coreColor, edgeAlpha: peak * 0.55, coreAlpha: peak, edgeStop: 0.28)
            }

            // 2. Tools: composed aura hairline with a calm technical dual-node glide.
            if frame.toolsMix > 0.005 {
                let alpha = frame.toolsMix
                let pulse = 0.5 + 0.5 * sin(frame.breathPhase * 1.15)
                let track = (dark ? 0.18 : 0.20) * alpha
                Self.fillSymmetric(ctx, rect: fullRect, edge: primary, core: secondary, edgeAlpha: track, coreAlpha: track * 1.2, edgeStop: 0.12)

                let nodeW = max(w * 0.28, 72)
                let travel = w * 0.26 * CGFloat(sin(frame.breathPhase * 0.85))
                let peak = (dark ? 0.66 : 0.72) * alpha * (0.68 + 0.32 * pulse)
                for cx in [w * 0.34 + travel, w * 0.66 - travel] {
                    Self.fillSymmetric(ctx, rect: CGRect(x: cx - nodeW * 0.5, y: 0, width: nodeW, height: h), edge: primary, core: secondary, edgeAlpha: peak * 0.65, coreAlpha: peak, edgeStop: 0.32)
                }
            }

            // 3. Streaming: speed-reactive luminous ribbon responding continuously to live tok/s.
            if frame.streamingMix > 0.005 {
                let alpha = frame.streamingMix
                let energy = frame.intensity
                let track = (dark ? 0.16 : 0.18) * alpha * (0.72 + 0.45 * energy)
                Self.fillSymmetric(ctx, rect: fullRect, edge: primary, core: secondary, edgeAlpha: track, coreAlpha: track * 1.15, edgeStop: 0.10)

                let bandW = max(w * (0.36 + 0.14 * energy), 96)
                let x0 = -bandW + (w + bandW * 2) * CGFloat(frame.sweepPhase)
                let coreColor: Color = dark
                    ? Color.white.opacity((0.68 + 0.28 * energy) * alpha)
                    : primary.opacity((0.88 + 0.12 * energy) * alpha)
                let edgeAlpha = (0.58 + 0.34 * energy) * alpha

                Self.fillHorizontal(ctx, rect: CGRect(x: x0, y: 0, width: bandW, height: h), stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: primary.opacity(edgeAlpha * 0.72), location: 0.24),
                    .init(color: secondary.opacity(edgeAlpha), location: 0.46),
                    .init(color: coreColor, location: 0.56),
                    .init(color: secondary.opacity(edgeAlpha * 0.78), location: 0.76),
                    .init(color: .clear, location: 1.0),
                ])

                // Secondary trailing harmonic glint during brisk generation (> ~45 tok/s).
                if energy > 0.38 {
                    let harmonicAlpha = ((energy - 0.38) / 0.62) * alpha * (dark ? 0.44 : 0.38)
                    let secondPhase = (frame.sweepPhase + 0.5).truncatingRemainder(dividingBy: 1.0)
                    let hw = max(w * 0.24, 68)
                    let hx0 = -hw + (w + hw * 2) * CGFloat(secondPhase)
                    Self.fillHorizontal(ctx, rect: CGRect(x: hx0, y: 0, width: hw, height: h), stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: primary.opacity(harmonicAlpha * 0.7), location: 0.35),
                        .init(color: secondary.opacity(harmonicAlpha), location: 0.55),
                        .init(color: .clear, location: 1.0),
                    ])
                }
            }
        }
    }

    // MARK: - Transient Ritual Overlays

    /// Center-out luminous energy pulse triggered on prompt send (~0.50s).
    /// Always mounted at opacity 0 when idle so SwiftUI animates from the initial state cleanly.
    private var launchImpulseLayer: some View {
        let core = colorScheme == .dark ? Color.white.opacity(0.92) : auraPrimary
        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: auraPrimary.opacity(0.95), location: 0.14),
                .init(color: auraSecondary, location: 0.36),
                .init(color: core, location: 0.50),
                .init(color: auraSecondary, location: 0.64),
                .init(color: auraPrimary.opacity(0.95), location: 0.86),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .scaleEffect(x: reduceMotion ? 1 : max(0.02, launchProgress), y: 1, anchor: .center)
        .opacity(launchOpacity)
    }

    /// Edge-to-center convergence shimmer ("落印" seal ritual) triggered on turn settle (~0.65s).
    /// Always mounted at opacity 0 when idle so SwiftUI animates from the initial state cleanly.
    private var settleSealLayer: some View {
        let span = reduceMotion ? 1.0 : max(0.14, 1.0 - settleProgress * 0.84)
        let core = colorScheme == .dark ? Color(paletteHex: 0xD7FFE9) : Theme.success
        return ZStack {
            taperedRibbon(edge: auraPrimary, core: Theme.success, opacity: 1.0, edgeRatio: 0.78)
                .scaleEffect(x: span, y: 1, anchor: .center)
                .opacity(settleOpacity)
            taperedRibbon(edge: Theme.success, core: core, opacity: 1.0, edgeRatio: 0.85)
                .scaleEffect(x: reduceMotion ? 1.0 : 0.36, y: 1, anchor: .center)
                .opacity(settleSealOpacity)
        }
    }

    // MARK: - Ritual Triggers

    private func withoutAnimation(_ body: () -> Void) {
        var txn = Transaction()
        txn.disablesAnimations = true
        withTransaction(txn, body)
    }

    private func resetTransientState() {
        launchTask?.cancel()
        launchTask = nil
        settleTask?.cancel()
        settleTask = nil
        withoutAnimation {
            launchProgress = 0
            launchOpacity = 0
            settleProgress = 0
            settleOpacity = 0
            settleSealOpacity = 0
        }
        clock.reset()
    }

    private func triggerLaunchImpulse() {
        launchTask?.cancel()
        if reduceMotion {
            withoutAnimation {
                launchProgress = 1
                launchOpacity = 0.65
            }
            launchTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.28)) { launchOpacity = 0 }
            }
            return
        }

        withoutAnimation {
            launchProgress = 0.03
            launchOpacity = 1.0
        }
        launchTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.50, bounce: 0.16)) { launchProgress = 1.0 }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.30)) { launchOpacity = 0 }
        }
    }

    private func triggerSettleSeal() {
        settleTask?.cancel()
        if reduceMotion {
            withoutAnimation {
                settleProgress = 1
                settleOpacity = 0.68
                settleSealOpacity = 0
            }
            settleTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.42)) { settleOpacity = 0 }
            }
            return
        }

        withoutAnimation {
            settleProgress = 0.0
            settleOpacity = 0.92
            settleSealOpacity = 0.0
        }
        settleTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.44, bounce: 0.12)) { settleProgress = 1.0 }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) { settleSealOpacity = 0.95 }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                settleOpacity = 0
                settleSealOpacity = 0
            }
        }
    }

    // MARK: - Helpers

    private func taperedRibbon(edge: Color, core: Color, opacity: Double, edgeRatio: Double = 0.72) -> some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: edge.opacity(opacity * edgeRatio), location: 0.16),
                .init(color: core.opacity(opacity), location: 0.50),
                .init(color: edge.opacity(opacity * edgeRatio), location: 0.84),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private static func fillSymmetric(_ ctx: GraphicsContext, rect: CGRect, edge: Color, core: Color, edgeAlpha: Double, coreAlpha: Double, edgeStop: Double) {
        fillHorizontal(ctx, rect: rect, stops: [
            .init(color: .clear, location: 0.0),
            .init(color: edge.opacity(edgeAlpha), location: edgeStop),
            .init(color: core.opacity(coreAlpha), location: 0.50),
            .init(color: edge.opacity(edgeAlpha), location: 1.0 - edgeStop),
            .init(color: .clear, location: 1.0),
        ])
    }

    private static func fillHorizontal(_ ctx: GraphicsContext, rect: CGRect, stops: [Gradient.Stop]) {
        ctx.fill(Path(rect), with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
    }

    private static func primaryAura(for agent: String) -> Color {
        #if os(macOS)
        AgentAura.color(for: agent)
        #else
        Theme.agentTint(for: agent)
        #endif
    }

    private static func secondaryAura(for agent: String) -> Color {
        #if os(macOS)
        AgentAura.secondary(for: agent)
        #else
        switch agent {
        case "claude": Color(paletteHex: 0xF2AB73)
        case "codex": Color(paletteHex: 0x6BE0C7)
        case "agy": Color(paletteHex: 0xB070FC)
        default: Theme.accent.opacity(0.72)
        }
        #endif
    }
}

// MARK: - Supporting Kinetic State

private enum HeartbeatPhase: CaseIterable {
    case rest, beatOne, trough, beatTwo

    var intensity: Double {
        switch self {
        case .rest: 0.22
        case .beatOne: 0.96
        case .trough: 0.36
        case .beatTwo: 0.78
        }
    }

    var spanScale: CGFloat {
        switch self {
        case .rest: 0.46
        case .beatOne: 0.96
        case .trough: 0.62
        case .beatTwo: 0.82
        }
    }

    var animation: Animation {
        switch self {
        case .beatOne: .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.22)
        case .trough: .easeInOut(duration: 0.16)
        case .beatTwo: .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.24)
        case .rest: .easeInOut(duration: 1.18)
        }
    }
}

struct LivingHorizonFrame: Sendable {
    let sweepPhase, breathPhase, streamingMix, thinkingMix, toolsMix, intensity: Double
}

/// Phase-continuous non-Observable clock mutated only while `store.running` is true,
/// keeping shimmer velocity transitions glitch-free when live `tok/s` fluctuates.
@MainActor
private final class LivingHorizonClock {
    private var lastFrameAt: Date?
    private var lastSampleAt: Date?
    private var phaseKind: LiveTelemetryPhase = .thinking
    private var smoothedTps = 0.0
    private var sweepPhase = 0.0
    private var breathPhase = 0.0
    private var streamingMix = 0.0
    private var thinkingMix = 1.0
    private var toolsMix = 0.0

    func reset() {
        lastFrameAt = nil; lastSampleAt = nil; phaseKind = .thinking
        smoothedTps = 0; sweepPhase = 0; breathPhase = 0
        streamingMix = 0; thinkingMix = 1; toolsMix = 0
    }

    func step(to now: Date, store: ChatStore) -> LivingHorizonFrame {
        if lastSampleAt == nil || now.timeIntervalSince(lastSampleAt!) >= 0.32 {
            lastSampleAt = now
            let snap = store.liveTelemetrySnapshot(at: now)
            phaseKind = snap.phase
            let rawTps = snap.instantTps ?? (snap.phase == .streaming ? (snap.displayTps ?? 16) : 0)
            smoothedTps = smoothedTps == 0 ? rawTps : (smoothedTps * 0.65 + rawTps * 0.35)
        }

        let dt = lastFrameAt.map { min(0.05, max(0, now.timeIntervalSince($0))) } ?? 0
        lastFrameAt = now

        let blend = dt > 0 ? (1.0 - exp(-dt * 6.5)) : 1.0
        streamingMix += ((phaseKind == .streaming ? 1.0 : 0.0) - streamingMix) * blend
        thinkingMix += ((phaseKind == .thinking ? 1.0 : 0.0) - thinkingMix) * blend
        toolsMix += ((phaseKind == .tools ? 1.0 : 0.0) - toolsMix) * blend

        // 0...88 tok/s -> calm drift at low tok/s, brisk luminous flow at 80+ tok/s.
        let intensity = min(1.0, max(0, smoothedTps) / 88.0)
        let cyclesPerSecond = 0.34 + 0.86 * pow(intensity, 0.85)
        sweepPhase = (sweepPhase + dt * cyclesPerSecond).truncatingRemainder(dividingBy: 1.0)
        breathPhase += dt * 2.05

        return LivingHorizonFrame(
            sweepPhase: sweepPhase, breathPhase: breathPhase,
            streamingMix: streamingMix, thinkingMix: thinkingMix, toolsMix: toolsMix,
            intensity: intensity
        )
    }
}
