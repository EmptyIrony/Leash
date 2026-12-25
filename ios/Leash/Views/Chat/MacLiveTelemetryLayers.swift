#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed breathing status dot for `LiveTelemetryDot` on macOS.
/// Runs its 1.05s scale/opacity pulse on the GPU with zero SwiftUI `ViewGraph` or Liquid Glass
/// layout invalidations, and pauses completely when the hosting window is hidden or occluded.
struct MacLiveTelemetryDotLayer: NSViewRepresentable {
    let color: Color
    let animate: Bool

    func makeNSView(context: Context) -> MacLiveTelemetryDotHostView {
        let v = MacLiveTelemetryDotHostView()
        v.configure(color: color, animate: animate)
        return v
    }

    func updateNSView(_ view: MacLiveTelemetryDotHostView, context: Context) {
        view.configure(color: color, animate: animate)
    }
}

final class MacLiveTelemetryDotHostView: NSView {
    private static let animKey = "leash.telemetryPulse"
    private let halo = CALayer()
    private let core = CALayer()
    private var currentColor: Color = Theme.running
    private var currentAnimate = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        for l in [halo, core] {
            l.actions = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "transform": NSNull()]
            layer?.addSublayer(l)
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(color: Color, animate: Bool) {
        currentColor = color
        let changed = currentAnimate != animate
        currentAnimate = animate
        applyStyle(forceRestart: changed)
    }

    override func layout() {
        super.layout()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
        halo.position = center
        halo.cornerRadius = 5
        core.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
        core.position = center
        core.cornerRadius = 3
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle(forceRestart: false)
    }

    private func applyStyle(forceRestart: Bool) {
        var cg = NSColor.systemGreen.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cg = NSColor(currentColor).cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.backgroundColor = cg.copy(alpha: cg.alpha * 0.32) ?? cg
        core.backgroundColor = cg
        if !currentAnimate {
            halo.removeAnimation(forKey: Self.animKey)
            halo.opacity = 0.55
            halo.transform = CATransform3DMakeScale(0.72, 0.72, 1)
        } else if forceRestart || halo.animation(forKey: Self.animKey) == nil {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.72
            scale.toValue = 1.25
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.55
            opacity.toValue = 0.12
            let group = CAAnimationGroup()
            group.animations = [scale, opacity]
            group.duration = 1.05
            group.autoreverses = true
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            group.isRemovedOnCompletion = false
            halo.add(group, forKey: Self.animKey)
        }
        CATransaction.commit()
    }
}

/// `CATextLayer`-backed stopwatch for `LiveElapsedText` and `ActivityTimer` on macOS.
/// Updates its text directly on a Core Animation text layer without touching `NSTextField` Auto Layout,
/// SwiftUI's `ViewGraph`, or Liquid Glass `FlexCoreInteractionModifier`; only invalidates intrinsic size
/// when the formatted character count changes (e.g. `9.9s` → `10.0s`).
struct MacLiveElapsedTextView: NSViewRepresentable {
    enum Style {
        case telemetry
        case duration
    }

    let startedAt: Date
    let animate: Bool
    var style: Style = .telemetry

    func makeNSView(context: Context) -> MacLiveElapsedHostView {
        let v = MacLiveElapsedHostView()
        v.configure(startedAt: startedAt, animate: animate, style: style)
        return v
    }

    func updateNSView(_ view: MacLiveElapsedHostView, context: Context) {
        view.configure(startedAt: startedAt, animate: animate, style: style)
    }
}

final class MacLiveElapsedHostView: NSView {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    private let textLayer = CATextLayer()
    private var startedAt: Date = .now
    private var animate = false
    private var style: MacLiveElapsedTextView.Style = .telemetry
    private var timer: Timer?
    private var currentText = ""
    private var lastCharCount = -1
    private var cachedSize: NSSize = NSSize(width: 28, height: 14)

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        textLayer.font = Self.font
        textLayer.fontSize = Self.font.pointSize
        textLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        textLayer.alignmentMode = .left
        textLayer.isWrapped = false
        textLayer.truncationMode = .none
        textLayer.actions = ["bounds": NSNull(), "position": NSNull(), "string": NSNull(), "foregroundColor": NSNull(), "contents": NSNull()]
        layer?.addSublayer(textLayer)
        applyColor()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        timer?.invalidate()
    }

    override var intrinsicContentSize: NSSize { cachedSize }

    override var firstBaselineOffsetFromTop: CGFloat {
        ceil(Self.font.ascender)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        textLayer.contentsScale = scale
        updateTimer()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            textLayer.foregroundColor = NSColor(Theme.textTertiary).cgColor
            CATransaction.commit()
        }
    }

    func configure(startedAt: Date, animate: Bool, style: MacLiveElapsedTextView.Style) {
        let changed = self.startedAt != startedAt || self.animate != animate || self.style != style
        self.startedAt = startedAt
        self.animate = animate
        self.style = style
        if changed || lastCharCount < 0 {
            refreshText()
            updateTimer()
        }
    }

    private func tickInterval(elapsed: TimeInterval) -> TimeInterval {
        switch style {
        case .telemetry: return elapsed >= 60 ? 1.0 : 0.1
        case .duration: return 1.0
        }
    }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        guard animate, window != nil else { return }
        let elapsed = max(0, Date.now.timeIntervalSince(startedAt))
        let step = tickInterval(elapsed: elapsed)
        let t = Timer(timeInterval: step, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let nowElapsed = max(0, Date.now.timeIntervalSince(self.startedAt))
                self.refreshText(elapsed: nowElapsed)
                if self.style == .telemetry, step < 0.5, nowElapsed >= 60 {
                    self.updateTimer()
                }
            }
        }
        t.tolerance = step < 0.5 ? 0.02 : 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func refreshText(elapsed: TimeInterval? = nil) {
        let secs = elapsed ?? max(0, Date.now.timeIntervalSince(startedAt))
        let text: String = switch style {
        case .telemetry: LiveTelemetryFormat.elapsed(secs)
        case .duration: durationText(secs.rounded())
        }
        guard text != currentText else { return }
        currentText = text
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.string = text
        CATransaction.commit()
        if text.count != lastCharCount {
            lastCharCount = text.count
            let sample = (text as NSString).size(withAttributes: [.font: Self.font])
            cachedSize = NSSize(width: ceil(sample.width) + 2, height: ceil(sample.height))
            invalidateIntrinsicContentSize()
        }
    }
}
#endif
