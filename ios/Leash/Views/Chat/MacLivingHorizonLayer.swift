#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed implementation of `LivingHorizonBar.runningLayer` for macOS.
/// Renders the thinking, tools, and speed-reactive streaming light veins with GPU `CAGradientLayer` +
/// `CABasicAnimation` (zero `TimelineView`, zero SwiftUI `ViewGraph` or Liquid Glass layout invalidations,
/// full display refresh rate on ProMotion / 144 Hz panels), pausing completely when hidden or inactive.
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
    private static let noActions: [String: CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "locations": NSNull(),
        "opacity": NSNull(), "transform": NSNull(), "hidden": NSNull(),
    ]

    private weak var store: ChatStore?
    private var primaryColor: Color = Theme.accent
    private var secondaryColor: Color = Theme.accent
    private var isDark = true
    private var shouldAnimate = false

    private var activePhase: LiveTelemetryPhase = .thinking
    private var streamIntensityBucket = 0
    private var lastBounds: CGRect = .zero
    private var pollTimer: Timer?

    // Group containers crossfade cleanly on the GPU when phase changes.
    private let thinkingGroup = CALayer()
    private let thinkingTrack = CAGradientLayer()
    private let thinkingBand = CAGradientLayer()

    private let toolsGroup = CALayer()
    private let toolsTrack = CAGradientLayer()
    private let toolsNodeA = CAGradientLayer()
    private let toolsNodeB = CAGradientLayer()

    private let streamingGroup = CALayer()
    private let streamingTrack = CAGradientLayer()
    private let streamingSweep = CAGradientLayer()
    private let streamingHarmonic = CAGradientLayer()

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

        if storeChanged || appearanceChanged || animChanged {
            refreshTelemetry(animated: false)
            applyColors()
            rebuildAnimations()
            updatePollTimer()
        }
    }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        layoutSublayers()
        applyColors()
        rebuildAnimations()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        updatePollTimer()
        rebuildAnimations()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func updatePollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard shouldAnimate, window != nil else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTelemetry(animated: true) }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func refreshTelemetry(animated: Bool) {
        guard let store else { return }
        let snap = store.liveTelemetrySnapshot(at: .now)
        let tps = snap.instantTps ?? 0
        let intensity = min(1.0, max(0.0, log1p(tps / 18.0) / log1p(120.0 / 18.0)))
        let bucket = Int((intensity * 5.0).rounded())
        let phaseChanged = snap.phase != activePhase
        let bucketChanged = bucket != streamIntensityBucket
        activePhase = snap.phase
        streamIntensityBucket = bucket

        if phaseChanged {
            applyPhaseVisibility(animated: animated)
        }
        if bucketChanged && activePhase == .streaming {
            applyColors()
            rebuildStreamingAnimations()
        }
    }

    private func applyPhaseVisibility(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated { CATransaction.setAnimationDuration(0.32) }
        thinkingGroup.opacity = activePhase == .thinking ? 1 : 0
        toolsGroup.opacity = activePhase == .tools ? 1 : 0
        streamingGroup.opacity = activePhase == .streaming ? 1 : 0
        CATransaction.commit()
    }

    private func layoutSublayers() {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 0 else { return }
        let midY = h * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for g in [thinkingGroup, toolsGroup, streamingGroup] {
            g.frame = bounds
        }
        for track in [thinkingTrack, toolsTrack, streamingTrack] {
            track.frame = bounds
        }

        let thinkW = max(w * 0.53, 110)
        thinkingBand.bounds = CGRect(x: 0, y: 0, width: thinkW, height: h)
        thinkingBand.position = CGPoint(x: w * 0.5, y: midY)

        let nodeW = max(w * 0.28, 72)
        toolsNodeA.bounds = CGRect(x: 0, y: 0, width: nodeW, height: h)
        toolsNodeA.position = CGPoint(x: w * 0.34, y: midY)
        toolsNodeB.bounds = CGRect(x: 0, y: 0, width: nodeW, height: h)
        toolsNodeB.position = CGPoint(x: w * 0.66, y: midY)

        let intensity = Double(streamIntensityBucket) / 5.0
        let sweepW = max(w * (0.36 + 0.14 * intensity), 96)
        streamingSweep.bounds = CGRect(x: 0, y: 0, width: sweepW, height: h)
        streamingSweep.position = CGPoint(x: w * 0.5, y: midY)

        let harmW = max(w * 0.24, 68)
        streamingHarmonic.bounds = CGRect(x: 0, y: 0, width: harmW, height: h)
        streamingHarmonic.position = CGPoint(x: w * 0.5, y: midY)
        CATransaction.commit()
    }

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
        let intensity = Double(streamIntensityBucket) / 5.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Thinking
        let tTrack = isDark ? 0.16 : 0.18
        Self.setSymmetric(thinkingTrack, edge: thought, core: thought, edgeAlpha: tTrack, coreAlpha: tTrack * 1.35, edgeStop: 0.16)
        let tPeak = isDark ? 0.68 : 0.72
        Self.setSymmetric(thinkingBand, edge: thought, core: thinkCore, edgeAlpha: tPeak * 0.55, coreAlpha: tPeak, edgeStop: 0.28)

        // Tools
        let toolTrack = isDark ? 0.18 : 0.20
        Self.setSymmetric(toolsTrack, edge: primary, core: secondary, edgeAlpha: toolTrack, coreAlpha: toolTrack * 1.2, edgeStop: 0.12)
        let toolPeak = isDark ? 0.66 : 0.72
        Self.setSymmetric(toolsNodeA, edge: primary, core: secondary, edgeAlpha: toolPeak * 0.65, coreAlpha: toolPeak, edgeStop: 0.32)
        Self.setSymmetric(toolsNodeB, edge: primary, core: secondary, edgeAlpha: toolPeak * 0.65, coreAlpha: toolPeak, edgeStop: 0.32)

        // Streaming
        let sTrack = (isDark ? 0.16 : 0.18) * (0.72 + 0.45 * intensity)
        Self.setSymmetric(streamingTrack, edge: primary, core: secondary, edgeAlpha: sTrack, coreAlpha: sTrack * 1.15, edgeStop: 0.10)
        let edgeAlpha = 0.58 + 0.34 * intensity
        let coreColor: CGColor = isDark
            ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.68 + 0.28 * intensity)
            : primary.copy(alpha: 0.88 + 0.12 * intensity) ?? primary
        streamingSweep.colors = [
            CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0),
            primary.copy(alpha: edgeAlpha * 0.72) ?? primary,
            secondary.copy(alpha: edgeAlpha) ?? secondary,
            coreColor,
            secondary.copy(alpha: edgeAlpha * 0.78) ?? secondary,
            CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0),
        ]
        streamingSweep.locations = [0.0, 0.24, 0.46, 0.56, 0.76, 1.0]

        if intensity > 0.38 {
            let hAlpha = ((intensity - 0.38) / 0.62) * (isDark ? 0.44 : 0.38)
            streamingHarmonic.isHidden = false
            streamingHarmonic.colors = [
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0),
                primary.copy(alpha: hAlpha * 0.7) ?? primary,
                secondary.copy(alpha: hAlpha) ?? secondary,
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0),
            ]
            streamingHarmonic.locations = [0.0, 0.35, 0.55, 1.0]
        } else {
            streamingHarmonic.isHidden = true
        }

        applyPhaseVisibility(animated: false)
        CATransaction.commit()
    }

    private func rebuildAnimations() {
        let w = bounds.width
        guard w > 1 else { return }
        for l in [thinkingTrack, thinkingBand, toolsNodeA, toolsNodeB, streamingSweep, streamingHarmonic] {
            l.removeAllAnimations()
        }
        guard shouldAnimate else { return }

        // Thinking: meditative breath & lateral swell
        let trackBreath = Self.pulse("opacity", from: 0.75, to: 1.0, duration: 1.61)
        thinkingTrack.add(trackBreath, forKey: "breath")

        let bandBreath = Self.pulse("opacity", from: 0.52, to: 1.0, duration: 1.61)
        let bandSway = Self.pulse("position.x", from: w * 0.34, to: w * 0.66, duration: 2.93)
        thinkingBand.add(bandBreath, forKey: "breath")
        thinkingBand.add(bandSway, forKey: "sway")

        // Tools: calm opposing dual-node glide
        let nodeASway = Self.pulse("position.x", from: w * 0.08, to: w * 0.60, duration: 1.90)
        let nodeBSway = Self.pulse("position.x", from: w * 0.92, to: w * 0.40, duration: 1.90)
        let nodePulse = Self.pulse("opacity", from: 0.68, to: 1.0, duration: 1.40)
        toolsNodeA.add(nodeASway, forKey: "sway")
        toolsNodeA.add(nodePulse, forKey: "pulse")
        toolsNodeB.add(nodeBSway, forKey: "sway")
        toolsNodeB.add(nodePulse, forKey: "pulse")

        rebuildStreamingAnimations()
    }

    private func rebuildStreamingAnimations() {
        streamingSweep.removeAllAnimations()
        streamingHarmonic.removeAllAnimations()
        let w = bounds.width
        guard shouldAnimate, w > 1 else { return }
        let intensity = Double(streamIntensityBucket) / 5.0
        let speed = 0.42 + 0.92 * intensity
        let period = 1.0 / speed

        let sw = streamingSweep.bounds.width
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -sw * 0.5
        sweep.toValue = w + sw * 0.5
        sweep.duration = period
        sweep.repeatCount = .infinity
        sweep.isRemovedOnCompletion = false
        streamingSweep.add(sweep, forKey: "sweep")

        if !streamingHarmonic.isHidden {
            let hw = streamingHarmonic.bounds.width
            let harm = CABasicAnimation(keyPath: "position.x")
            harm.fromValue = -hw * 0.5
            harm.toValue = w + hw * 0.5
            harm.duration = period
            harm.beginTime = CACurrentMediaTime() - period * 0.5
            harm.repeatCount = .infinity
            harm.isRemovedOnCompletion = false
            streamingHarmonic.add(harm, forKey: "sweep")
        }
    }

    private static func pulse(_ keyPath: String, from: Any, to: Any, duration: CFTimeInterval) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.isRemovedOnCompletion = false
        return a
    }

    private static func setSymmetric(_ layer: CAGradientLayer, edge: CGColor, core: CGColor, edgeAlpha: Double, coreAlpha: Double, edgeStop: NSNumber) {
        let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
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
