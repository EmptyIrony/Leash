#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed pulsing SF Symbol for macOS.
/// Replaces `.symbolEffect(.pulse, options: .repeating)` inside transcript rows so pulsing runs purely
/// on GPU `CAKeyframeAnimation(keyPath: "opacity")` with zero SwiftUI `ViewGraph` or hosting-view layout wakeups.
///
/// Curve matched to measured macOS SwiftUI `.symbolEffect(.pulse, options: .repeating)` output:
/// full period = 2.00s, smooth cosine between opacity 1.000 (peak) and 0.376 (trough).
struct MacPulsingSymbolView: View {
    let systemName: String
    let pointSize: CGFloat
    var weight: NSFont.Weight = .regular
    let color: Color
    let pulsing: Bool

    var body: some View {
        Representable(systemName: systemName, pointSize: pointSize, weight: weight, color: color, pulsing: pulsing)
            .fixedSize()
            .alignmentGuide(.firstTextBaseline) { d in
                let font = NSFont.systemFont(ofSize: pointSize, weight: weight)
                let lineH = font.ascender - font.descender
                return (d.height - lineH) * 0.5 + font.ascender
            }
    }

    private struct Representable: NSViewRepresentable {
        let systemName: String
        let pointSize: CGFloat
        let weight: NSFont.Weight
        let color: Color
        let pulsing: Bool

        func makeNSView(context: Context) -> MacPulsingSymbolHostView {
            let v = MacPulsingSymbolHostView()
            v.configure(systemName: systemName, pointSize: pointSize, weight: weight, color: color, pulsing: pulsing)
            return v
        }

        func updateNSView(_ view: MacPulsingSymbolHostView, context: Context) {
            view.configure(systemName: systemName, pointSize: pointSize, weight: weight, color: color, pulsing: pulsing)
        }
    }
}

final class MacPulsingSymbolHostView: NSView {
    static let animKey = "leash.symbolPulse"
    static let pulsePeriod: CFTimeInterval = 2.0
    static let minOpacity: Double = 0.376
    private static let keyframeSteps = 32

    let imageView = NSImageView()
    private var currentName = ""
    private var currentSize: CGFloat = 12.5
    private var currentWeight: NSFont.Weight = .regular
    private var currentColor: Color = Theme.accent
    private var currentPulsing = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        imageView.wantsLayer = true
        imageView.imageScaling = .scaleNone
        imageView.imageAlignment = .alignCenter
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let s = imageView.intrinsicContentSize
        let font = NSFont.systemFont(ofSize: currentSize, weight: currentWeight)
        let h = max(s.height, ceil(font.ascender - font.descender))
        return NSSize(width: s.width, height: h)
    }

    /// Matches SwiftUI `Image(systemName:).font(.system(size:weight:))` inside `.firstTextBaseline` HStacks.
    override var firstBaselineOffsetFromTop: CGFloat {
        let font = NSFont.systemFont(ofSize: currentSize, weight: currentWeight)
        let total = intrinsicContentSize.height
        let lineH = font.ascender - font.descender
        return (total - lineH) * 0.5 + font.ascender
    }

    override var lastBaselineOffsetFromBottom: CGFloat {
        intrinsicContentSize.height - firstBaselineOffsetFromTop
    }

    override func layout() {
        super.layout()
        imageView.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    func configure(systemName: String, pointSize: CGFloat, weight: NSFont.Weight, color: Color, pulsing: Bool) {
        let imgChanged = currentName != systemName || abs(currentSize - pointSize) > 0.1 || currentWeight != weight
        let pulseChanged = currentPulsing != pulsing
        currentName = systemName
        currentSize = pointSize
        currentWeight = weight
        currentColor = color
        currentPulsing = pulsing

        if imgChanged {
            let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            imageView.image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            invalidateIntrinsicContentSize()
        }
        applyColor()
        applyPulse(forceRestart: pulseChanged)
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            imageView.contentTintColor = NSColor(currentColor)
        }
    }

    private func applyPulse(forceRestart: Bool) {
        guard let target = imageView.layer else { return }
        if !currentPulsing {
            target.removeAnimation(forKey: Self.animKey)
            target.opacity = 1.0
        } else if forceRestart || target.animation(forKey: Self.animKey) == nil {
            let steps = Self.keyframeSteps
            let vals = (0...steps).map { k -> NSNumber in
                let wave = 0.5 + 0.5 * cos(2.0 * .pi * Double(k) / Double(steps))
                return NSNumber(value: Self.minOpacity + (1.0 - Self.minOpacity) * wave)
            }
            let times = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
            let anim = CAKeyframeAnimation(keyPath: "opacity")
            anim.values = vals
            anim.keyTimes = times
            anim.calculationMode = .linear
            anim.duration = Self.pulsePeriod
            anim.beginTime = CACurrentMediaTime()
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            target.add(anim, forKey: Self.animKey)
        }
    }
}
#endif
