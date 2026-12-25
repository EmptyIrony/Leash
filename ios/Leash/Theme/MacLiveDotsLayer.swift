#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed implementation of `LiveDots` for macOS.
/// Pre-samples the exact `LiveDots.cellState` orbit/ping physics into GPU-interpolated `CAKeyframeAnimation`s
/// so the 5x5 matrix runs smoothly at 120-144 fps with zero SwiftUI `ViewGraph` or CPU wakeups, and pauses
/// completely when the hosting window is hidden or occluded.
struct MacLiveDotsLayerView: NSViewRepresentable {
    let dark: Bool
    let highContrast: Bool
    let reduceMotion: Bool
    let animate: Bool

    func makeNSView(context: Context) -> MacLiveDotsHostView {
        let v = MacLiveDotsHostView()
        v.configure(dark: dark, highContrast: highContrast, reduceMotion: reduceMotion, animate: animate)
        return v
    }

    func updateNSView(_ view: MacLiveDotsHostView, context: Context) {
        view.configure(dark: dark, highContrast: highContrast, reduceMotion: reduceMotion, animate: animate)
    }
}

final class MacLiveDotsHostView: NSView {
    private static let keyframeSteps = 48
    private static let animKey = "leash.liveDots"

    private struct CellLayers {
        let row: Int
        let col: Int
        let halo: CAGradientLayer
        let substrate: CALayer
        let active: CALayer
    }

    private var cellLayers: [CellLayers] = []
    private var lastConfig: (dark: Bool, highContrast: Bool, reduceMotion: Bool, animate: Bool)?
    private var lastBounds: CGRect = .zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        buildLayers()
    }

    required init?(coder: NSCoder) { nil }

    private func buildLayers() {
        guard let root = layer else { return }
        for row in 0..<5 {
            for col in 0..<5 where !((row == 0 || row == 4) && (col == 0 || col == 4)) {
                let halo = CAGradientLayer()
                halo.type = .radial
                halo.startPoint = CGPoint(x: 0.5, y: 0.5)
                halo.endPoint = CGPoint(x: 1.0, y: 1.0)
                halo.locations = [0, 1]
                halo.actions = ["bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "opacity": NSNull(), "transform": NSNull()]

                let sub = CALayer()
                sub.cornerCurve = .continuous
                sub.actions = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(), "backgroundColor": NSNull(), "transform": NSNull()]

                let act = CALayer()
                act.cornerCurve = .continuous
                act.actions = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "transform": NSNull()]

                root.addSublayer(halo)
                root.addSublayer(sub)
                root.addSublayer(act)
                cellLayers.append(CellLayers(row: row, col: col, halo: halo, substrate: sub, active: act))
            }
        }
    }

    func configure(dark: Bool, highContrast: Bool, reduceMotion: Bool, animate: Bool) {
        let next = (dark, highContrast, reduceMotion, animate)
        if let prev = lastConfig, prev == next { return }
        lastConfig = next
        applyStyleAndAnimations(forceRestart: true)
    }

    override func layout() {
        super.layout()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        layoutCells()
        applyStyleAndAnimations(forceRestart: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let scale = window.backingScaleFactor
        layer?.contentsScale = scale
        for cell in cellLayers {
            cell.halo.contentsScale = scale
            cell.substrate.contentsScale = scale
            cell.active.contentsScale = scale
        }
        applyStyleAndAnimations(forceRestart: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyleAndAnimations(forceRestart: true)
    }

    private func layoutCells() {
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        let pitch = min(w, h) / 5
        let ox = (w - pitch * 5) / 2
        let oy = (h - pitch * 5) / 2
        let maxD = pitch * (0.48 + 0.29)
        let maxHaloR = pitch * (0.82 + 0.56)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in cellLayers {
            let center = CGPoint(x: ox + (CGFloat(cell.col) + 0.5) * pitch,
                                 y: oy + (CGFloat(cell.row) + 0.5) * pitch)
            cell.halo.bounds = CGRect(x: 0, y: 0, width: maxHaloR * 2, height: maxHaloR * 2)
            cell.halo.position = center

            cell.substrate.bounds = CGRect(x: 0, y: 0, width: maxD, height: maxD)
            cell.substrate.position = center
            cell.substrate.cornerRadius = maxD * 0.34

            cell.active.bounds = CGRect(x: 0, y: 0, width: maxD, height: maxD)
            cell.active.position = center
            cell.active.cornerRadius = maxD * 0.34
        }
        CATransaction.commit()
    }

    private func applyStyleAndAnimations(forceRestart: Bool) {
        guard let cfg = lastConfig, bounds.width > 0, bounds.height > 0 else { return }
        let isDark = cfg.dark
        let subAlpha = (isDark ? 0.14 : 0.12) + (cfg.highContrast ? 0.08 : 0)
        var subCG = NSColor.controlAccentColor.withAlphaComponent(subAlpha).cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            subCG = NSColor(Theme.accent.opacity(subAlpha)).cgColor
        }

        let maxDFactor = 0.48 + 0.29
        let maxHaloFactor = 0.82 + 0.56
        let steps = Self.keyframeSteps
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        let phaseNow = Shimmer.phase(at: .now)
        let beginTime = CACurrentMediaTime() - phaseNow * Shimmer.period

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cell in cellLayers {
            cell.substrate.backgroundColor = subCG

            if !cfg.animate {
                cell.halo.removeAnimation(forKey: Self.animKey)
                cell.substrate.removeAnimation(forKey: Self.animKey)
                cell.active.removeAnimation(forKey: Self.animKey)
                let (e, temp) = LiveDots.cellState(row: cell.row, col: cell.col, phase: 0.25, reduceMotion: cfg.reduceMotion)
                let scale = (0.48 + 0.29 * e) / maxDFactor
                let rgb = Self.cellRGB(energy: e, temp: temp, isDark: isDark)
                let color = CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
                cell.substrate.transform = CATransform3DMakeScale(scale, scale, 1)
                cell.active.transform = CATransform3DMakeScale(scale, scale, 1)
                cell.active.backgroundColor = color
                cell.active.opacity = Float(Self.activeAlpha(energy: e, isDark: isDark))
                let hAlpha = Self.haloAlpha(energy: e, isDark: isDark)
                let hScale = (0.82 + 0.56 * e) / maxHaloFactor
                cell.halo.colors = [color, color.copy(alpha: 0) ?? color]
                cell.halo.opacity = Float(hAlpha)
                cell.halo.transform = CATransform3DMakeScale(hScale, hScale, 1)
                continue
            }

            if !forceRestart && cell.active.animation(forKey: Self.animKey) != nil { continue }

            var scales: [NSNumber] = []
            var actAlphas: [NSNumber] = []
            var actColors: [CGColor] = []
            var haloAlphas: [NSNumber] = []
            var haloScales: [NSNumber] = []
            var haloColors: [[CGColor]] = []
            scales.reserveCapacity(steps + 1)
            actAlphas.reserveCapacity(steps + 1)
            actColors.reserveCapacity(steps + 1)
            haloAlphas.reserveCapacity(steps + 1)
            haloScales.reserveCapacity(steps + 1)
            haloColors.reserveCapacity(steps + 1)

            for k in 0...steps {
                let t = k == steps ? 0.0 : Double(k) / Double(steps)
                let (e, temp) = LiveDots.cellState(row: cell.row, col: cell.col, phase: t, reduceMotion: cfg.reduceMotion)
                let rgb = Self.cellRGB(energy: e, temp: temp, isDark: isDark)
                let c = CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
                let clear = CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 0)
                scales.append(NSNumber(value: (0.48 + 0.29 * e) / maxDFactor))
                actAlphas.append(NSNumber(value: Self.activeAlpha(energy: e, isDark: isDark)))
                actColors.append(c)
                haloAlphas.append(NSNumber(value: Self.haloAlpha(energy: e, isDark: isDark)))
                haloScales.append(NSNumber(value: (0.82 + 0.56 * e) / maxHaloFactor))
                haloColors.append([c, clear])
            }

            cell.active.backgroundColor = actColors[0]
            cell.active.opacity = actAlphas[0].floatValue
            cell.halo.colors = haloColors[0]
            cell.halo.opacity = haloAlphas[0].floatValue

            cell.substrate.add(Self.keyframe("transform.scale", values: scales, keyTimes: keyTimes, beginTime: beginTime), forKey: Self.animKey)

            let actGroup = CAAnimationGroup()
            actGroup.animations = [
                Self.keyframe("transform.scale", values: scales, keyTimes: keyTimes, beginTime: 0),
                Self.keyframe("opacity", values: actAlphas, keyTimes: keyTimes, beginTime: 0),
                Self.keyframe("backgroundColor", values: actColors, keyTimes: keyTimes, beginTime: 0),
            ]
            actGroup.duration = Shimmer.period
            actGroup.repeatCount = .infinity
            actGroup.beginTime = beginTime
            actGroup.isRemovedOnCompletion = false
            cell.active.add(actGroup, forKey: Self.animKey)

            let haloGroup = CAAnimationGroup()
            haloGroup.animations = [
                Self.keyframe("transform.scale", values: haloScales, keyTimes: keyTimes, beginTime: 0),
                Self.keyframe("opacity", values: haloAlphas, keyTimes: keyTimes, beginTime: 0),
                Self.keyframe("colors", values: haloColors, keyTimes: keyTimes, beginTime: 0),
            ]
            haloGroup.duration = Shimmer.period
            haloGroup.repeatCount = .infinity
            haloGroup.beginTime = beginTime
            haloGroup.isRemovedOnCompletion = false
            cell.halo.add(haloGroup, forKey: Self.animKey)
        }
        CATransaction.commit()
    }

    private static func keyframe(_ keyPath: String, values: [Any], keyTimes: [NSNumber], beginTime: CFTimeInterval) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: keyPath)
        a.values = values
        a.keyTimes = keyTimes
        a.duration = Shimmer.period
        a.calculationMode = .linear
        if beginTime > 0 {
            a.repeatCount = .infinity
            a.beginTime = beginTime
            a.isRemovedOnCompletion = false
        }
        return a
    }

    private static func activeAlpha(energy: Double, isDark: Bool) -> Double {
        guard energy > 0.02 else { return 0 }
        return min(1.0, (isDark ? 0.20 : 0.26) + (isDark ? 0.80 : 0.74) * pow(energy, 0.84))
    }

    private static func haloAlpha(energy: Double, isDark: Bool) -> Double {
        guard energy > 0.28 else { return 0 }
        let s = (energy - 0.28) / 0.72
        return (isDark ? 0.32 : 0.14) * s * s
    }

    private static func cellRGB(energy: Double, temp: Double, isDark: Bool) -> (Double, Double, Double) {
        let t = min(1, max(0, temp))
        if isDark {
            let b0 = (0.502 + (0.310 - 0.502) * t, 0.533 + (0.847 - 0.533) * t, 1.000 + (0.933 - 1.000) * t)
            let k = min(1, max(0, max(0, (energy - 0.62) / 0.38) * 0.88))
            return (b0.0 + (0.937 - b0.0) * k, b0.1 + (0.980 - b0.1) * k, b0.2 + (1.000 - b0.2) * k)
        } else {
            let b0 = (0.294 + (0.039 - 0.294) * t, 0.314 + (0.612 - 0.314) * t, 0.902 + (0.722 - 0.902) * t)
            let k = min(1, max(0, max(0, (energy - 0.66) / 0.34) * 0.65))
            return (b0.0 + (0.133 - b0.0) * k, b0.1 + (0.757 - b0.1) * k, b0.2 + (0.863 - b0.2) * k)
        }
    }
}
#endif
