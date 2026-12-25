#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed polar rose (`r = cos(3θ)`) for `RoseWaitView` on macOS.
/// Pre-renders one exact period (`π / waitAngularSpeed ≈ 1.57s`) of the 28-segment tapered rose comet
/// into a shared cache of tiny `CGImage` frames (96 frames ≈ 61 fps, ~600 KB total @2x) and plays them
/// on the GPU via `CAKeyframeAnimation(keyPath: "contents")` — pixel-identical to `RoseWaitView.drawRose`,
/// zero `StreamFrameClock` / SwiftUI `ViewGraph` / CPU wakeups, and paused completely offscreen.
struct MacRoseCanvasLayerView: NSViewRepresentable {
    let ink: Color
    let dark: Bool
    let animate: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> MacRoseCanvasHostView {
        let v = MacRoseCanvasHostView()
        v.configure(ink: ink, dark: dark, animate: animate, reduceMotion: reduceMotion)
        return v
    }

    func updateNSView(_ view: MacRoseCanvasHostView, context: Context) {
        view.configure(ink: ink, dark: dark, animate: animate, reduceMotion: reduceMotion)
    }
}

final class MacRoseCanvasHostView: NSView {
    static let animKey = "leash.roseComet"
    private static let frameCount = 96
    private static let noActions: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]

    private struct CacheKey: Hashable {
        let pixelSide: Int
        let r: UInt8, g: UInt8, b: UInt8, a: UInt8
        let reducedMotion: Bool
    }

    private static var frameCache: [CacheKey: [CGImage]] = [:]

    private let imageLayer = CALayer()
    private var currentInk: Color = Theme.textPrimary
    private var currentDark = true
    private var currentAnimate = false
    private var currentReduceMotion = false
    private var lastBounds: CGRect = .zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        imageLayer.actions = Self.noActions
        imageLayer.contentsGravity = .resizeAspect
        layer?.addSublayer(imageLayer)
    }

    required init?(coder: NSCoder) { nil }

    func configure(ink: Color, dark: Bool, animate: Bool, reduceMotion: Bool) {
        let changed = currentDark != dark || currentAnimate != animate || currentReduceMotion != reduceMotion
        currentInk = ink
        currentDark = dark
        currentAnimate = animate
        currentReduceMotion = reduceMotion
        sync(forceRestart: changed)
    }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
        sync(forceRestart: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let scale = window.backingScaleFactor
        layer?.contentsScale = scale
        imageLayer.contentsScale = scale
        sync(forceRestart: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        sync(forceRestart: false)
    }

    private func sync(forceRestart: Bool) {
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pixelSide = max(8, Int((side * scale).rounded()))

        var rgba: (CGFloat, CGFloat, CGFloat, CGFloat) = (1, 1, 1, 1)
        let app = NSAppearance(named: currentDark ? .darkAqua : .aqua) ?? effectiveAppearance
        app.performAsCurrentDrawingAppearance {
            if let srgb = NSColor(currentInk).usingColorSpace(.sRGB) {
                rgba = (srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent)
            }
        }
        let key = CacheKey(
            pixelSide: pixelSide,
            r: UInt8((rgba.0 * 255).rounded()),
            g: UInt8((rgba.1 * 255).rounded()),
            b: UInt8((rgba.2 * 255).rounded()),
            a: UInt8((rgba.3 * 255).rounded()),
            reducedMotion: currentReduceMotion
        )
        let frames: [CGImage]
        if let cached = Self.frameCache[key] {
            frames = cached
        } else {
            let built = Self.renderFrames(pixelSide: pixelSide, rgba: rgba, reducedMotion: currentReduceMotion)
            if Self.frameCache.count > 16 { Self.frameCache.removeAll() }
            Self.frameCache[key] = built
            frames = built
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contentsScale = scale
        imageLayer.contents = frames.first
        if currentReduceMotion || !currentAnimate || frames.count <= 1 {
            imageLayer.removeAnimation(forKey: Self.animKey)
        } else if forceRestart || imageLayer.animation(forKey: Self.animKey) == nil {
            let period = Double.pi / StreamTokens.waitAngularSpeed
            let anim = CAKeyframeAnimation(keyPath: "contents")
            anim.values = frames
            anim.calculationMode = .discrete
            anim.duration = period
            anim.beginTime = CACurrentMediaTime()
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            imageLayer.add(anim, forKey: Self.animKey)
        }
        CATransaction.commit()
    }

    /// Renders exact polar-rose frames using the identical 28-segment taper math as `RoseWaitView.drawRose`.
    private static func renderFrames(
        pixelSide: Int,
        rgba: (CGFloat, CGFloat, CGFloat, CGFloat),
        reducedMotion: Bool
    ) -> [CGImage] {
        let count = reducedMotion ? 1 : frameCount
        let side = CGFloat(pixelSide)
        let unit = side / 64.0
        let center = CGPoint(x: side * 0.5, y: side * 0.5)
        let radius = 26.0 * unit
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!

        // Precompute static 3-petal guide path (θ in [0, π]) in y-down coordinates.
        let guide = CGMutablePath()
        let guideSteps = 120
        for i in 0...guideSteps {
            let theta = Double(i) / Double(guideSteps) * Double.pi
            let pt = RoseWaitView.rosePoint(theta: theta, center: center, radius: radius)
            if i == 0 { guide.move(to: pt) } else { guide.addLine(to: pt) }
        }
        guide.closeSubpath()

        var out: [CGImage] = []
        out.reserveCapacity(count)
        let trailLen = StreamTokens.waitTrailRadians
        let segments = 28

        for f in 0..<count {
            guard let ctx = CGContext(
                data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: pixelSide * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }
            // Flip to y-down so RoseWaitView.rosePoint matches SwiftUI Canvas coordinates exactly.
            ctx.translateBy(x: 0, y: side)
            ctx.scaleBy(x: 1, y: -1)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // Guide curve
            ctx.addPath(guide)
            ctx.setLineWidth(2.4 * unit)
            ctx.setStrokeColor(CGColor(srgbRed: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3 * StreamTokens.waitGuideOpacity))
            ctx.strokePath()

            if reducedMotion {
                ctx.addPath(guide)
                ctx.setLineWidth(1.6 * unit)
                ctx.setStrokeColor(CGColor(srgbRed: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3 * 0.45))
                ctx.strokePath()
            } else {
                let headTheta = trailLen + Double.pi * Double(f) / Double(count)
                for i in 0..<segments {
                    let s0 = Double(i) / Double(segments)
                    let s1 = Double(i + 1) / Double(segments)
                    let sMid = (s0 + s1) * 0.5
                    let t0 = headTheta - trailLen * (1.0 - s0)
                    let t1 = headTheta - trailLen * (1.0 - s1)
                    let tMid = (t0 + t1) * 0.5

                    ctx.beginPath()
                    ctx.move(to: RoseWaitView.rosePoint(theta: t0, center: center, radius: radius))
                    ctx.addLine(to: RoseWaitView.rosePoint(theta: tMid, center: center, radius: radius))
                    ctx.addLine(to: RoseWaitView.rosePoint(theta: t1, center: center, radius: radius))
                    ctx.setLineWidth((0.4 + 7.0 * pow(sMid, 0.9)) * unit)
                    ctx.setStrokeColor(CGColor(srgbRed: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3 * pow(sMid, 1.8)))
                    ctx.strokePath()
                }
            }
            if let img = ctx.makeImage() { out.append(img) }
        }
        return out
    }
}

/// Core Animation layer-backed horizontal sheen for `RoseWaitView`'s label on macOS.
struct MacRoseSheenLayerView: NSViewRepresentable {
    let ink: Color
    let dark: Bool
    let animate: Bool

    final class SheenView: NSView {
        private static let animKey = "leash.roseSheen"
        private let gradient = CAGradientLayer()
        private var currentInk: Color = Theme.textPrimary
        private var currentDark = true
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

        func configure(ink: Color, dark: Bool, animate: Bool) {
            let changed = currentDark != dark || currentAnimate != animate
            currentInk = ink
            currentDark = dark
            currentAnimate = animate
            sync(forceRestart: changed)
        }

        override func layout() {
            super.layout()
            guard bounds.size != lastSize else { return }
            lastSize = bounds.size
            sync(forceRestart: true)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            let scale = window.backingScaleFactor
            layer?.contentsScale = scale
            gradient.contentsScale = scale
            sync(forceRestart: false)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            sync(forceRestart: false)
        }

        private func sync(forceRestart: Bool) {
            var cg = NSColor.labelColor.cgColor
            let app = NSAppearance(named: currentDark ? .darkAqua : .aqua) ?? effectiveAppearance
            app.performAsCurrentDrawingAppearance {
                cg = NSColor(currentInk).cgColor
            }
            let clear = cg.copy(alpha: 0) ?? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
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
                anim.toValue = w + bandW * 1.5
                anim.duration = StreamTokens.waitSheenPeriod
                anim.beginTime = CACurrentMediaTime()
                anim.repeatCount = .infinity
                anim.isRemovedOnCompletion = false
                gradient.add(anim, forKey: Self.animKey)
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> SheenView {
        let v = SheenView(frame: .zero)
        v.configure(ink: ink, dark: dark, animate: animate)
        return v
    }

    func updateNSView(_ view: SheenView, context: Context) {
        view.configure(ink: ink, dark: dark, animate: animate)
    }
}
#endif
