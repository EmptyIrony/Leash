#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed polar rose (`r = cos(3θ)`) for `RoseWaitView` on macOS.
/// Pre-computes the exact arc-length mapping for the closed 3-petal curve and drives a tapered 12-segment
/// `CAShapeLayer` comet with GPU `CAKeyframeAnimation`s (zero `StreamFrameClock` / `@State` / SwiftUI
/// `ViewGraph` wakeups, full display refresh rate, paused cleanly when hidden or reduced-motion).
struct MacRoseCanvasLayerView: NSViewRepresentable {
    let ink: Color
    let animate: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> MacRoseCanvasHostView {
        let v = MacRoseCanvasHostView()
        v.configure(ink: ink, animate: animate, reduceMotion: reduceMotion)
        return v
    }

    func updateNSView(_ view: MacRoseCanvasHostView, context: Context) {
        view.configure(ink: ink, animate: animate, reduceMotion: reduceMotion)
    }
}

final class MacRoseCanvasHostView: NSView {
    private static let segmentCount = 12
    private static let keyframeSteps = 48
    private static let pathSamplesPerLap = 120
    private static let animKey = "leash.roseComet"
    private static let noActions: [String: CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "path": NSNull(), "strokeColor": NSNull(),
        "lineWidth": NSNull(), "strokeStart": NSNull(), "strokeEnd": NSNull(), "hidden": NSNull(),
    ]

    private let guideLayer = CAShapeLayer()
    private let staticOutlineLayer = CAShapeLayer()
    private var trailLayers: [CAShapeLayer] = []
    private var currentInk: Color = Theme.textPrimary
    private var currentAnimate = false
    private var currentReduceMotion = false
    private var lastBounds: CGRect = .zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setupLayers()
    }

    required init?(coder: NSCoder) { nil }

    private func setupLayers() {
        guard let root = layer else { return }
        for l in [guideLayer, staticOutlineLayer] {
            l.fillColor = nil
            l.lineCap = .round
            l.lineJoin = .round
            l.actions = Self.noActions
            root.addSublayer(l)
        }
        for _ in 0..<Self.segmentCount {
            let s = CAShapeLayer()
            s.fillColor = nil
            s.lineCap = .round
            s.lineJoin = .round
            s.actions = Self.noActions
            root.addSublayer(s)
            trailLayers.append(s)
        }
    }

    func configure(ink: Color, animate: Bool, reduceMotion: Bool) {
        let changed = currentAnimate != animate || currentReduceMotion != reduceMotion
        currentInk = ink
        currentAnimate = animate
        currentReduceMotion = reduceMotion
        applyStyleAndAnimations(forceRestart: changed)
    }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        rebuildGeometry()
        applyStyleAndAnimations(forceRestart: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        guideLayer.contentsScale = scale
        staticOutlineLayer.contentsScale = scale
        for s in trailLayers { s.contentsScale = scale }
        applyStyleAndAnimations(forceRestart: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyleAndAnimations(forceRestart: false)
    }

    private func rebuildGeometry() {
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let unit = side / 64.0
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = 26.0 * unit

        // Single closed lap for guide & static outline (θ in [0, π]).
        let guide = CGMutablePath()
        for i in 0...Self.pathSamplesPerLap {
            let theta = Double(i) / Double(Self.pathSamplesPerLap) * Double.pi
            let pt = RoseWaitView.rosePoint(theta: theta, center: center, radius: radius)
            if i == 0 { guide.move(to: pt) } else { guide.addLine(to: pt) }
        }
        guide.closeSubpath()

        // Two consecutive laps (θ in [0, 2π]) so the trail wraps seamlessly without seam jumps.
        let totalSamples = Self.pathSamplesPerLap * 2
        let twoLap = CGMutablePath()
        for i in 0...totalSamples {
            let theta = Double(i) / Double(totalSamples) * (2.0 * Double.pi)
            let pt = RoseWaitView.rosePoint(theta: theta, center: center, radius: radius)
            if i == 0 { twoLap.move(to: pt) } else { twoLap.addLine(to: pt) }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guideLayer.frame = bounds
        guideLayer.path = guide
        guideLayer.lineWidth = 2.4 * unit
        staticOutlineLayer.frame = bounds
        staticOutlineLayer.path = guide
        staticOutlineLayer.lineWidth = 1.6 * unit
        for (i, s) in trailLayers.enumerated() {
            let sMid = (Double(i) + 0.5) / Double(Self.segmentCount)
            s.frame = bounds
            s.path = twoLap
            s.lineWidth = (0.4 + 7.0 * pow(sMid, 0.9)) * unit
        }
        CATransaction.commit()
    }

    private func applyStyleAndAnimations(forceRestart: Bool) {
        var cg = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cg = NSColor(currentInk).cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guideLayer.strokeColor = cg.copy(alpha: cg.alpha * StreamTokens.waitGuideOpacity) ?? cg
        staticOutlineLayer.strokeColor = cg.copy(alpha: cg.alpha * 0.45) ?? cg
        staticOutlineLayer.isHidden = !currentReduceMotion

        if currentReduceMotion || !currentAnimate || bounds.width <= 0 || bounds.height <= 0 {
            for (i, s) in trailLayers.enumerated() {
                s.removeAnimation(forKey: Self.animKey)
                let s0 = Double(i) / Double(Self.segmentCount)
                let s1 = Double(i + 1) / Double(Self.segmentCount)
                let sMid = (s0 + s1) * 0.5
                s.strokeColor = cg.copy(alpha: cg.alpha * pow(sMid, 1.8)) ?? cg
                s.isHidden = currentReduceMotion
                if !currentReduceMotion {
                    let tail = Self.arcTable.fraction(forTheta: StreamTokens.waitTrailRadians * s0)
                    let head = Self.arcTable.fraction(forTheta: StreamTokens.waitTrailRadians * s1)
                    s.strokeStart = tail
                    s.strokeEnd = head
                }
            }
            CATransaction.commit()
            return
        }

        let period = Double.pi / StreamTokens.waitAngularSpeed
        let steps = Self.keyframeSteps
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        let trailLen = StreamTokens.waitTrailRadians

        for (i, s) in trailLayers.enumerated() {
            let s0 = Double(i) / Double(Self.segmentCount)
            let s1 = Double(i + 1) / Double(Self.segmentCount)
            let sMid = (s0 + s1) * 0.5
            s.strokeColor = cg.copy(alpha: cg.alpha * pow(sMid, 1.8)) ?? cg
            s.isHidden = false
            if !forceRestart && s.animation(forKey: Self.animKey) != nil { continue }

            var starts: [NSNumber] = []
            var ends: [NSNumber] = []
            starts.reserveCapacity(steps + 1)
            ends.reserveCapacity(steps + 1)
            for k in 0...steps {
                let headTheta = trailLen + Double.pi * Double(k) / Double(steps)
                let t0 = headTheta - trailLen * (1.0 - s0)
                let t1 = headTheta - trailLen * (1.0 - s1)
                starts.append(NSNumber(value: Self.arcTable.fraction(forTheta: t0)))
                ends.append(NSNumber(value: Self.arcTable.fraction(forTheta: t1)))
            }
            let aStart = CAKeyframeAnimation(keyPath: "strokeStart")
            aStart.values = starts
            aStart.keyTimes = keyTimes
            aStart.calculationMode = .linear
            let aEnd = CAKeyframeAnimation(keyPath: "strokeEnd")
            aEnd.values = ends
            aEnd.keyTimes = keyTimes
            aEnd.calculationMode = .linear
            let group = CAAnimationGroup()
            group.animations = [aStart, aEnd]
            group.duration = period
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            s.add(group, forKey: Self.animKey)
        }
        CATransaction.commit()
    }

    /// Pre-computed arc-length table mapping `θ ∈ [0, 2π]` to normalized `CAShapeLayer` stroke fraction `[0, 1]`.
    private struct ArcTable {
        let cumulative: [Double]

        init(samples: Int) {
            var pts: [CGPoint] = []
            pts.reserveCapacity(samples + 1)
            for i in 0...samples {
                let theta = Double(i) / Double(samples) * (2.0 * Double.pi)
                let r = cos(3.0 * theta)
                pts.append(CGPoint(x: r * cos(theta), y: r * sin(theta)))
            }
            var cum: [Double] = [0]
            cum.reserveCapacity(samples + 1)
            var total = 0.0
            for i in 1...samples {
                total += hypot(Double(pts[i].x - pts[i - 1].x), Double(pts[i].y - pts[i - 1].y))
                cum.append(total)
            }
            cumulative = cum.map { $0 / max(total, 1e-9) }
        }

        func fraction(forTheta theta: Double) -> Double {
            let n = cumulative.count - 1
            let clamped = min(max(theta, 0), 2.0 * Double.pi)
            let f = (clamped / (2.0 * Double.pi)) * Double(n)
            let idx = min(n - 1, max(0, Int(floor(f))))
            let frac = f - Double(idx)
            return cumulative[idx] + (cumulative[idx + 1] - cumulative[idx]) * frac
        }
    }

    private static let arcTable = ArcTable(samples: pathSamplesPerLap * 2)
}

/// Core Animation layer-backed horizontal sheen for `RoseWaitView`'s label on macOS.
struct MacRoseSheenLayerView: NSViewRepresentable {
    let ink: Color
    let animate: Bool

    final class SheenView: NSView {
        private static let animKey = "leash.roseSheen"
        private let gradient = CAGradientLayer()
        private var currentInk: Color = Theme.textPrimary
        private var currentAnimate = false
        private var lastSize: CGSize = .zero

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = true
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            gradient.locations = [0.0, 0.5, 1.0]
            gradient.actions = ["bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(gradient)
        }

        required init?(coder: NSCoder) { nil }

        func configure(ink: Color, animate: Bool) {
            let changed = currentAnimate != animate
            currentInk = ink
            currentAnimate = animate
            sync(forceRestart: changed)
        }

        override func layout() {
            super.layout()
            guard bounds.size != lastSize else { return }
            lastSize = bounds.size
            sync(forceRestart: true)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            sync(forceRestart: false)
        }

        private func sync(forceRestart: Bool) {
            var cg = NSColor.labelColor.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                cg = NSColor(currentInk).cgColor
            }
            let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
            let peak = cg.copy(alpha: cg.alpha * 0.95) ?? cg

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.colors = [clear, peak, clear]
            let w = bounds.width
            let h = bounds.height
            guard currentAnimate, w > 1, h > 0 else {
                gradient.removeAnimation(forKey: Self.animKey)
                gradient.isHidden = true
                CATransaction.commit()
                return
            }
            gradient.isHidden = false
            let bandW = max(w * 0.55, 42)
            gradient.bounds = CGRect(x: 0, y: 0, width: bandW, height: h)
            gradient.position = CGPoint(x: -bandW * 0.5, y: h * 0.5)
            if forceRestart || gradient.animation(forKey: Self.animKey) == nil {
                let anim = CABasicAnimation(keyPath: "position.x")
                anim.fromValue = -bandW * 0.5
                anim.toValue = w + bandW * 0.5
                anim.duration = StreamTokens.waitSheenPeriod
                anim.repeatCount = .infinity
                anim.isRemovedOnCompletion = false
                gradient.add(anim, forKey: Self.animKey)
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> SheenView {
        let v = SheenView(frame: .zero)
        v.configure(ink: ink, animate: animate)
        return v
    }

    func updateNSView(_ view: SheenView, context: Context) {
        view.configure(ink: ink, animate: animate)
    }
}
#endif
