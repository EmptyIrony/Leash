#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Core Animation layer-backed pulsing SF Symbol for macOS.
/// Replaces `.symbolEffect(.pulse, options: .repeating)` inside transcript rows so pulsing runs purely
/// on GPU `CABasicAnimation(keyPath: "opacity")` with zero SwiftUI `ViewGraph` or hosting-view layout wakeups.
struct MacPulsingSymbolView: NSViewRepresentable {
    let systemName: String
    let pointSize: CGFloat
    var weight: NSFont.Weight = .regular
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

final class MacPulsingSymbolHostView: NSView {
    private static let animKey = "leash.symbolPulse"
    private let imageView = NSImageView()
    private var currentName = ""
    private var currentSize: CGFloat = 12.5
    private var currentWeight: NSFont.Weight = .regular
    private var currentColor: Color = Theme.accent
    private var currentPulsing = false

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
        imageView.intrinsicContentSize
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
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 1.0
            anim.toValue = 0.34
            anim.duration = 0.72
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            anim.isRemovedOnCompletion = false
            target.add(anim, forKey: Self.animKey)
        }
    }
}
#endif
