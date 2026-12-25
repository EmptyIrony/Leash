#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed implementation of `LivingHorizonBar.runningLayer` for macOS.
/// Mirrors `LivingHorizonBar.runningCanvas` and `LivingHorizonClock` formulas exactly using GPU
/// `CAGradientLayer` + `CAKeyframeAnimation` / `CABasicAnimation`:
/// - Continuous phase across speed changes (no jump to left edge)
/// - Real GPU opacity crossfade across phase changes (`thinking` / `tools` / `streaming`)
/// - Continuous `intensity = min(1, max(0, smoothedTps) / 88)` with updated sweep width & travel
/// - Zero `TimelineView` or SwiftUI `ViewGraph` wakeups; pauses when hidden or inactive.
struct MacLivingHorizonLayerView: NSViewRepresentable {
    let store: ChatStore
    let primary: Color
    let secondary: Color
    let dark: Bool
    let animate: Bool

    func makeNSView(context: Context) -> MacLivingHorizonHostView {
        let v = MacLivingHorizonHostView()
        v.configure(store: store, primary: primary, secondary: secondary, dark: dark, animate: animate)
        return v
    }

    func updateNSView(_ view: MacLivingHorizonHostView, context: Context) {
        view.configure(store: store, primary: primary, secondary: secondary, dark: dark, animate: animate)
    }
}

final class MacLivingHorizonHostView: NSView {
    private static let breathAngularSpeed = 2.05
    private static let keyframeSteps = 48
    private static let crossfadeDuration: CFTimeInterval = 0.35
    private static let noActions: [String: CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "locations": NSNull(),
        "opacity": NSNull(), "transform": NSNull(), "hidden": NSNull(),
    ]

    private weak var store: ChatStore?
    private var primaryColor: Color = Theme.accent
    private var secondaryColor: Color = Theme.accent
    private var isDark = true
    private var shouldAnimate = false

    // Mirrors LivingHorizonClock state continuously.
    private var activePhase: LiveTelemetryPhase = .thinking
    private var smoothedTps = 0.0
    private var appliedIntensity = -1.0
    private var breathOriginTime: CFTimeInterval = CACurrentMediaTime()
    private var sweepPhaseAnchor = 0.0
    private var sweepTimeAnchor: CFTimeInterval = CACurrentMediaTime()
    private var sweepCyclesPerSec = 0.34
    private var lastBounds: CGRect = .zero
    private var pollTimer: Timer?

    // Group containers crossfade via explicit CABasicAnimation(keyPath: "opacity").
    let thinkingGroup = CALayer()
    let thinkingTrack = CAGradientLayer()
    let thinkingBand = CAGradientLayer()

    let toolsGroup = CALayer()
    let toolsTrack = CAGradientLayer()
    let toolsNodeA = CAGradientLayer()
    let toolsNodeB = CAGradientLayer()

    let streamingGroup = CALayer()
    let streamingTrack = CAGradientLayer()
    let streamingSweep = CAGradientLayer()
    let streamingHarmonic = CAGradientLayer()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        setupLayers()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        pollTimer?.invalidate()
    }

    private func setupLayers() {
        guard let root = layer else { return }
        for g in [thinkingGroup, toolsGroup, streamingGroup] {
            g.actions = Self.noActions
            g.opacity = 0
            root.addSublayer(g)
        }
        for gl in [thinkingTrack, thinkingBand, toolsTrack, toolsNodeA, toolsNodeB, streamingTrack, streamingSweep, streamingHarmonic] {
            gl.startPoint = CGPoint(x: 0, y: 0.5)
            gl.endPoint = CGPoint(x: 1, y: 0.5)
            gl.actions = Self.noActions
        }
        thinkingGroup.addSublayer(thinkingTrack)
        thinkingGroup.addSublayer(thinkingBand)
        toolsGroup.addSublayer(toolsTrack)
        toolsGroup.addSublayer(toolsNodeA)
        toolsGroup.addSublayer(toolsNodeB)
        streamingGroup.addSublayer(streamingTrack)
        streamingGroup.addSublayer(streamingSweep)
        streamingGroup.addSublayer(streamingHarmonic)
    }

    func configure(store: ChatStore, primary: Color, secondary: Color, dark: Bool, animate: Bool) {
        let storeChanged = self.store !== store
        let appearanceChanged = self.isDark != dark
        let animChanged = self.shouldAnimate != animate
        self.store = store
        self.primaryColor = primary
        self.secondaryColor = secondary
        self.isDark = dark
        self.shouldAnimate = animate

        if storeChanged {
            smoothedTps = 0
            appliedIntensity = -1
            let now = CACurrentMediaTime()
            breathOriginTime = now
            sweepPhaseAnchor = 0
            sweepTimeAnchor = now
            sweepCyclesPerSec = 0.34
            refreshTelemetry(animated: false)
            applyColors()
            applyPhaseVisibility(animated: false, at: now)
            rebuildAllAnimations(at: now)
            updatePollTimer()
        } else if appearanceChanged || animChanged {
            let now = CACurrentMediaTime()
            if animChanged {
                refreshTelemetry(animated: false)
                applyPhaseVisibility(animated: false, at: now)
                rebuildAllAnimations(at: now)
                updatePollTimer()
            }
            applyColors()
        }
    }

    /// Deterministic control entry point for visual pixel tests (phase change, speed change, exact anchor time).
    func setTestState(phase: LiveTelemetryPhase, tps: Double, animated: Bool, at now: CFTimeInterval) {
        let phaseChanged = phase != activePhase
        activePhase = phase
        smoothedTps = max(0, tps)
        let intensity = min(1.0, smoothedTps / 88.0)
        appliedIntensity = intensity
        applyColors()
        if phaseChanged || !animated {
            applyPhaseVisibility(animated: animated, at: now)
        }
        if !animated {
            breathOriginTime = now
            sweepPhaseAnchor = 0
            sweepTimeAnchor = now
            sweepCyclesPerSec = Self.cyclesPerSecond(for: intensity)
            rebuildAllAnimations(at: now)
        } else {
            updateStreamingSpeed(intensity: intensity, at: now)
        }
    }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        let now = CACurrentMediaTime()
        layoutSublayers()
        applyColors()
        rebuildAllAnimations(at: now)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePollTimer()
        guard let window else { return }
        layer?.contentsScale = window.backingScaleFactor
        rebuildAllAnimations(at: CACurrentMediaTime())
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func updatePollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard shouldAnimate, window != nil else { return }
        let t = Timer(timeInterval: 0.32, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTelemetry(animated: true) }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func refreshTelemetry(animated: Bool) {
        guard let store else { return }
        let now = CACurrentMediaTime()
        let snap = store.liveTelemetrySnapshot(at: .now)
        let rawTps = snap.instantTps ?? (snap.phase == .streaming ? (snap.displayTps ?? 16) : 0)
        smoothedTps = smoothedTps == 0 ? rawTps : (smoothedTps * 0.65 + rawTps * 0.35)
        let intensity = min(1.0, max(0.0, smoothedTps) / 88.0)

        let phaseChanged = snap.phase != activePhase
        let intensityChanged = abs(intensity - appliedIntensity) > 0.01
        activePhase = snap.phase
        if intensityChanged { appliedIntensity = intensity }

        if phaseChanged {
            applyPhaseVisibility(animated: animated, at: now)
        }
        if intensityChanged {
            applyColors()
            updateStreamingSpeed(intensity: intensity, at: now)
        }
    }

    private func applyPhaseVisibility(animated: Bool, at now: CFTimeInterval) {
        let targets: [(CALayer, Float)] = [
            (thinkingGroup, activePhase == .thinking ? 1 : 0),
            (toolsGroup, activePhase == .tools ? 1 : 0),
            (streamingGroup, activePhase == .streaming ? 1 : 0),
        ]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (group, target) in targets {
            let current = group.presentation()?.opacity ?? group.opacity
            group.removeAnimation(forKey: "phaseFade")
            group.opacity = target
            if animated, abs(current - target) > 0.001 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = current
                fade.toValue = target
                fade.duration = Self.crossfadeDuration
                fade.beginTime = now
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                fade.fillMode = .backwards
                group.add(fade, forKey: "phaseFade")
            }
        }
        CATransaction.commit()
    }

    private func layoutSublayers() {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 0 else { return }
        let midY = h * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for g in [thinkingGroup, toolsGroup, streamingGroup] { g.frame = bounds }
        for track in [thinkingTrack, toolsTrack, streamingTrack] { track.frame = bounds }

        let thinkW = max(w * 0.53, 110)
        thinkingBand.bounds = CGRect(x: 0, y: 0, width: thinkW, height: h)
        thinkingBand.position = CGPoint(x: w * 0.5, y: midY)

        let nodeW = max(w * 0.28, 72)
        toolsNodeA.bounds = CGRect(x: 0, y: 0, width: nodeW, height: h)
        toolsNodeA.position = CGPoint(x: w * 0.34, y: midY)
        toolsNodeB.bounds = CGRect(x: 0, y: 0, width: nodeW, height: h)
        toolsNodeB.position = CGPoint(x: w * 0.66, y: midY)

        let intensity = max(0, appliedIntensity)
        let sweepW = max(w * (0.36 + 0.14 * intensity), 96)
        streamingSweep.bounds = CGRect(x: 0, y: 0, width: sweepW, height: h)
        streamingSweep.position = CGPoint(x: -sweepW * 0.5, y: midY)

        let harmW = max(w * 0.24, 68)
        streamingHarmonic.bounds = CGRect(x: 0, y: 0, width: harmW, height: h)
        streamingHarmonic.position = CGPoint(x: -harmW * 0.5, y: midY)
        CATransaction.commit()
    }

    /// Updates colors without touching `phaseFade` opacity animations so a running crossfade is never cut short.
    private func applyColors() {
        var primary = NSColor.controlAccentColor.cgColor
        var secondary = NSColor.controlAccentColor.cgColor
        var thought = NSColor.secondaryLabelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            primary = NSColor(primaryColor).cgColor
            secondary = NSColor(secondaryColor).cgColor
            thought = NSColor(Theme.thoughtInk).cgColor
        }
        let thinkCore = isDark ? CGColor(srgbRed: 0.902, green: 0.835, blue: 0.737, alpha: 1) : thought
        let intensity = max(0, appliedIntensity)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // 1. Thinking
        let tTrack = isDark ? 0.16 : 0.18
        Self.setSymmetric(thinkingTrack, edge: thought, core: thought, edgeAlpha: tTrack, coreAlpha: tTrack * 1.35, edgeStop: 0.16)
        let tPeak = isDark ? 0.68 : 0.72
        Self.setSymmetric(thinkingBand, edge: thought, core: thinkCore, edgeAlpha: tPeak * 0.55, coreAlpha: tPeak, edgeStop: 0.28)

        // 2. Tools
        let toolTrack = isDark ? 0.18 : 0.20
        Self.setSymmetric(toolsTrack, edge: primary, core: secondary, edgeAlpha: toolTrack, coreAlpha: toolTrack * 1.2, edgeStop: 0.12)
        let toolPeak = isDark ? 0.66 : 0.72
        Self.setSymmetric(toolsNodeA, edge: primary, core: secondary, edgeAlpha: toolPeak * 0.65, coreAlpha: toolPeak, edgeStop: 0.32)
        Self.setSymmetric(toolsNodeB, edge: primary, core: secondary, edgeAlpha: toolPeak * 0.65, coreAlpha: toolPeak, edgeStop: 0.32)

        // 3. Streaming
        let sTrack = (isDark ? 0.16 : 0.18) * (0.72 + 0.45 * intensity)
        Self.setSymmetric(streamingTrack, edge: primary, core: secondary, edgeAlpha: sTrack, coreAlpha: sTrack * 1.15, edgeStop: 0.10)
        let edgeAlpha = 0.58 + 0.34 * intensity
        let coreColor: CGColor = isDark
            ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.68 + 0.28 * intensity)
            : primary.copy(alpha: 0.88 + 0.12 * intensity) ?? primary
        let clearPrimary = primary.copy(alpha: 0) ?? primary
        let clearSecondary = secondary.copy(alpha: 0) ?? secondary
        streamingSweep.colors = [
            clearPrimary,
            primary.copy(alpha: edgeAlpha * 0.72) ?? primary,
            secondary.copy(alpha: edgeAlpha) ?? secondary,
            coreColor,
            secondary.copy(alpha: edgeAlpha * 0.78) ?? secondary,
            clearSecondary,
        ]
        streamingSweep.locations = [0.0, 0.24, 0.46, 0.56, 0.76, 1.0]

        if intensity > 0.38 {
            let hAlpha = ((intensity - 0.38) / 0.62) * (isDark ? 0.44 : 0.38)
            streamingHarmonic.isHidden = false
            streamingHarmonic.colors = [
                clearPrimary,
                primary.copy(alpha: hAlpha * 0.7) ?? primary,
                secondary.copy(alpha: hAlpha) ?? secondary,
                clearSecondary,
            ]
            streamingHarmonic.locations = [0.0, 0.35, 0.55, 1.0]
        } else {
            streamingHarmonic.isHidden = true
        }
        CATransaction.commit()
    }

    private func rebuildAllAnimations(at now: CFTimeInterval) {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 0 else { return }
        for l in [thinkingTrack, thinkingBand, toolsNodeA, toolsNodeB, streamingSweep, streamingHarmonic] {
            l.removeAllAnimations()
        }
        guard shouldAnimate else { return }

        let steps = Self.keyframeSteps
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        let breathPeriod = (2.0 * .pi) / Self.breathAngularSpeed

        // 1. Thinking: exact breath = 0.5 + 0.5 * sin(2.05 * t), sway = sin(2.05 * 0.55 * t) * 0.16w
        let trackOps = (0...steps).map { k -> NSNumber in
            let b = 0.5 + 0.5 * sin(2.0 * .pi * Double(k) / Double(steps))
            return NSNumber(value: 0.75 + 0.25 * b)
        }
        let bandOps = (0...steps).map { k -> NSNumber in
            let b = 0.5 + 0.5 * sin(2.0 * .pi * Double(k) / Double(steps))
            return NSNumber(value: 0.52 + 0.48 * b)
        }
        let bandWidths = (0...steps).map { k -> NSNumber in
            let b = 0.5 + 0.5 * sin(2.0 * .pi * Double(k) / Double(steps))
            return NSNumber(value: Double(max(w * (0.46 + 0.14 * b), 110)))
        }
        let swayPeriod = (2.0 * .pi) / (Self.breathAngularSpeed * 0.55)
        let bandCenters = (0...steps).map { k -> NSNumber in
            let theta = 2.0 * .pi * Double(k) / Double(steps)
            return NSNumber(value: Double(w * 0.5 + sin(theta) * (w * 0.16)))
        }
        thinkingTrack.add(Self.keyframe("opacity", values: trackOps, keyTimes: keyTimes, duration: breathPeriod, beginTime: breathOriginTime), forKey: "breath")
        thinkingBand.add(Self.keyframe("opacity", values: bandOps, keyTimes: keyTimes, duration: breathPeriod, beginTime: breathOriginTime), forKey: "breath")
        thinkingBand.add(Self.keyframe("bounds.size.width", values: bandWidths, keyTimes: keyTimes, duration: breathPeriod, beginTime: breathOriginTime), forKey: "width")
        thinkingBand.add(Self.keyframe("position.x", values: bandCenters, keyTimes: keyTimes, duration: swayPeriod, beginTime: breathOriginTime), forKey: "sway")

        // 2. Tools: exact travel = 0.26w * sin(2.05 * 0.85 * t), pulse = 0.5 + 0.5 * sin(2.05 * 1.15 * t)
        let toolsTravelPeriod = (2.0 * .pi) / (Self.breathAngularSpeed * 0.85)
        let toolsPulsePeriod = (2.0 * .pi) / (Self.breathAngularSpeed * 1.15)
        let nodeAX = (0...steps).map { k -> NSNumber in
            let tr = w * 0.26 * sin(2.0 * .pi * Double(k) / Double(steps))
            return NSNumber(value: Double(w * 0.34 + tr))
        }
        let nodeBX = (0...steps).map { k -> NSNumber in
            let tr = w * 0.26 * sin(2.0 * .pi * Double(k) / Double(steps))
            return NSNumber(value: Double(w * 0.66 - tr))
        }
        let nodeOps = (0...steps).map { k -> NSNumber in
            let p = 0.5 + 0.5 * sin(2.0 * .pi * Double(k) / Double(steps))
            return NSNumber(value: 0.68 + 0.32 * p)
        }
        toolsNodeA.add(Self.keyframe("position.x", values: nodeAX, keyTimes: keyTimes, duration: toolsTravelPeriod, beginTime: breathOriginTime), forKey: "sway")
        toolsNodeA.add(Self.keyframe("opacity", values: nodeOps, keyTimes: keyTimes, duration: toolsPulsePeriod, beginTime: breathOriginTime), forKey: "pulse")
        toolsNodeB.add(Self.keyframe("position.x", values: nodeBX, keyTimes: keyTimes, duration: toolsTravelPeriod, beginTime: breathOriginTime), forKey: "sway")
        toolsNodeB.add(Self.keyframe("opacity", values: nodeOps, keyTimes: keyTimes, duration: toolsPulsePeriod, beginTime: breathOriginTime), forKey: "pulse")

        // 3. Streaming
        updateStreamingSpeed(intensity: max(0, appliedIntensity), at: now)
    }

    /// Updates sweep width & speed while preserving exact continuous phase across speed changes.
    private func updateStreamingSpeed(intensity: Double, at now: CFTimeInterval) {
        let w = bounds.width
        let h = bounds.height
        guard shouldAnimate, w > 1, h > 0 else { return }

        // Advance phase anchor using previous speed before switching to new speed.
        let dt = max(0, now - sweepTimeAnchor)
        var phase = (sweepPhaseAnchor + dt * sweepCyclesPerSec).truncatingRemainder(dividingBy: 1.0)
        if phase < 0 { phase += 1.0 }
        let newSpeed = Self.cyclesPerSecond(for: intensity)
        sweepPhaseAnchor = phase
        sweepTimeAnchor = now
        sweepCyclesPerSec = newSpeed
        let period = 1.0 / newSpeed

        // Update band width for the new intensity (matches x0 = -bandW + (w + 2*bandW)*phase -> center in [-bandW/2, w + 1.5*bandW]).
        let bandW = max(w * (0.36 + 0.14 * intensity), 96)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        streamingSweep.bounds = CGRect(x: 0, y: 0, width: bandW, height: h)
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -bandW * 0.5
        sweep.toValue = w + bandW * 1.5
        sweep.duration = period
        sweep.beginTime = now - phase * period
        sweep.repeatCount = .infinity
        sweep.isRemovedOnCompletion = false
        streamingSweep.add(sweep, forKey: "sweep")

        if !streamingHarmonic.isHidden {
            let hw = max(w * 0.24, 68)
            streamingHarmonic.bounds = CGRect(x: 0, y: 0, width: hw, height: h)
            let secondPhase = (phase + 0.5).truncatingRemainder(dividingBy: 1.0)
            let harm = CABasicAnimation(keyPath: "position.x")
            harm.fromValue = -hw * 0.5
            harm.toValue = w + hw * 1.5
            harm.duration = period
            harm.beginTime = now - secondPhase * period
            harm.repeatCount = .infinity
            harm.isRemovedOnCompletion = false
            streamingHarmonic.add(harm, forKey: "sweep")
        } else {
            streamingHarmonic.removeAnimation(forKey: "sweep")
        }
        CATransaction.commit()
    }

    static func cyclesPerSecond(for intensity: Double) -> Double {
        0.34 + 0.86 * pow(min(1, max(0, intensity)), 0.85)
    }

    private static func keyframe(_ keyPath: String, values: [Any], keyTimes: [NSNumber], duration: CFTimeInterval, beginTime: CFTimeInterval) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: keyPath)
        a.values = values
        a.keyTimes = keyTimes
        a.duration = duration
        a.beginTime = beginTime
        a.calculationMode = .linear
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        return a
    }

    private static func setSymmetric(_ layer: CAGradientLayer, edge: CGColor, core: CGColor, edgeAlpha: Double, coreAlpha: Double, edgeStop: NSNumber) {
        let clear = edge.copy(alpha: 0) ?? edge
        layer.colors = [
            clear,
            edge.copy(alpha: edgeAlpha) ?? edge,
            core.copy(alpha: coreAlpha) ?? core,
            edge.copy(alpha: edgeAlpha) ?? edge,
            clear,
        ]
        layer.locations = [0.0, edgeStop, 0.5, NSNumber(value: 1.0 - edgeStop.doubleValue), 1.0]
    }
}
#endif
