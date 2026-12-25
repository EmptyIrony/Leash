import SwiftUI
#if os(macOS)
import AppKit
#endif

extension EnvironmentValues {
    /// False on macOS while the hosting window is hidden, minimized, or completely covered by other windows.
    /// Defaults to `true` on iOS and in offscreen snapshot tests.
    @Entry var isWindowVisible = true
}

// MARK: - Motion

/// The app's only animation vocabulary. Every withAnimation / .animation / .transition uses these, so trays,
/// disclosures and small state changes move the same way everywhere. With Reduce Motion on, movement becomes
/// a short cross-fade (Apple HIG).
enum Motion {
    private static var reduced: Bool { Platform.reduceMotion }

    // The curves themselves are in `LeashMotionCurves` (SharedDesign), shared with the watch and the Live Activity.
    /// Things entering or leaving the layout: trays, banners, the scroll-to-bottom button.
    static var layout: Animation { LeashMotionCurves.layout(reduced: reduced) }
    /// Expanding and collapsing rows, checklists, details.
    static var disclose: Animation { LeashMotionCurves.disclose(reduced: reduced) }
    /// Small state feedback: enabled ↔ disabled, a label or symbol changing.
    static var quick: Animation { LeashMotionCurves.quick(reduced: reduced) }
    /// Touch-down feedback on custom buttons: in fast, settles without a bounce.
    static var press: Animation { LeashMotionCurves.press(reduced: reduced) }
    /// Data drawing itself in once: a ring's arcs, a timeline's bars, a graph's branches.
    static var draw: Animation { LeashMotionCurves.draw(reduced: reduced) }
    /// Rows arriving one after another, the `i`th a moment after the one before (together with Reduce Motion on).
    static func stagger(_ i: Int) -> Animation { layout.delay(reduced ? 0 : 0.05 * Double(min(i, 8))) }

    /// Glass docked above the composer (approval / question trays): the glass itself materializes through
    /// `glassEffectTransition(.materialize)`; this is only for its contents.
    static var tray: AnyTransition { reduced ? .opacity : AnyTransition(.blurReplace) }
    /// Under the navigation bar (other-conversation banner).
    static var banner: AnyTransition { reduced ? .opacity : .move(edge: .top).combined(with: .opacity) }
    /// Content revealed by a disclosure.
    static var reveal: AnyTransition { reduced ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity) }
    /// A control appearing in place (stop button, scroll button).
    static var pop: AnyTransition { reduced ? .opacity : .scale(scale: 0.9).combined(with: .opacity) }
    /// One line of text replaced by another (live status).
    static var swap: AnyTransition { reduced ? .opacity : AnyTransition(.blurReplace) }
    /// A message the user just sent rising from the composer into the transcript.
    static var sent: AnyTransition { reduced ? .opacity : .asymmetric(insertion: .offset(y: 24).combined(with: .opacity), removal: .opacity) }
    /// A secondary control sliding out from behind the control at its trailing side (stop next to send).
    static var trailingPop: AnyTransition { reduced ? .opacity : .scale(scale: 0.6, anchor: .trailing).combined(with: .opacity) }
}

// MARK: - Press feedback

/// Touch-down feedback for custom (otherwise `.plain`) buttons, so they answer a press the way system buttons do:
/// the label shrinks slightly and dims, then springs back on release. With Reduce Motion on, it only dims.
/// The label is used as is: its own `contentShape` still decides the hit area, and the disabled look is left to the
/// label (as with `.plain`).
///
/// - Compact controls (circles, chips, small icons): `.buttonStyle(.pressable)`.
/// - Full-width rows: `.buttonStyle(.pressable(scale: 0.98))`.
/// - Text links and disclosure headers, where scaling a block of text would wobble: `.pressable(scale: 1)` (dims only).
/// - Not for Menus, `.glassEffect(.interactive())` controls (glass has its own press response) or List rows.
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        PressableButtonLabel(label: configuration.label, pressed: configuration.isPressed, scale: scale)
    }
}

/// Reads Reduce Motion from the environment (a nested view, so the value is current inside the style).
private struct PressableButtonLabel: View {
    let label: ButtonStyleConfiguration.Label
    let pressed: Bool
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentScale: CGFloat { pressed && !reduceMotion ? scale : 1 }

    var body: some View {
        label
            .scaleEffect(currentScale)
            .opacity(pressed ? 0.85 : 1)
            .animation(Motion.press, value: pressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    /// Shrink-and-dim press feedback for a compact custom control.
    static var pressable: PressableButtonStyle { .init() }
    /// Press feedback with a custom shrink: 0.98 for full-width rows, 1 to only dim.
    static func pressable(scale: CGFloat) -> PressableButtonStyle { .init(scale: scale) }
}

// MARK: - Activity

/// Eight-spoke circular activity indicator drawn directly in SwiftUI so it never disappears when a List cell
/// is reused or returns after navigation (UIKit's `UIActivityIndicatorView` stops animating and hides itself).
struct ActivitySpinner: View {
    var size: CGFloat = 16
    var color: Color = Theme.textSecondary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowVisible) private var windowVisible

    private static let spokeCount = 8
    private static let stepInterval: TimeInterval = 0.1

    var body: some View {
        Group {
            if reduceMotion {
                spinner(step: 0)
            } else {
                #if os(macOS)
                MacActivitySpinnerLayerView(size: size, color: color, animate: windowVisible)
                #else
                TimelineView(.periodic(from: .now, by: Self.stepInterval)) { ctx in
                    let step = Int(floor(ctx.date.timeIntervalSinceReferenceDate / Self.stepInterval))
                    spinner(step: step)
                }
                #endif
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Working")
    }

    private func spinner(step: Int) -> some View {
        Canvas { ctx, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let spokeWidth = max(1.35, side * 0.145)
            let spokeLength = side * 0.28
            let innerRadius = side * 0.22
            let head = ((step % Self.spokeCount) + Self.spokeCount) % Self.spokeCount
            let rect = CGRect(x: -spokeWidth / 2, y: -(innerRadius + spokeLength), width: spokeWidth, height: spokeLength)
            let path = Path(roundedRect: rect, cornerRadius: spokeWidth / 2)
            for i in 0..<Self.spokeCount {
                let age = (head - i + Self.spokeCount) % Self.spokeCount
                let opacity = 1.0 - (Double(age) / Double(Self.spokeCount)) * 0.78
                ctx.drawLayer { layer in
                    layer.opacity = opacity
                    layer.translateBy(x: center.x, y: center.y)
                    layer.rotate(by: .degrees(Double(i) * (360.0 / Double(Self.spokeCount))))
                    layer.fill(path, with: .color(color))
                }
            }
        }
    }
}

/// A specular optical glint sweeping across live status text on the same clock as `LiveDots`.
/// Painted source-atop onto the content's own pixels so middle-truncated or transitioning lines never ghost.
struct Shimmer: ViewModifier {
    static let period: Double = 2.4
    private static let sweepStart: Double = 0.16
    private static let sweepEnd: Double = 0.88

    /// Normalized cycle phase in [0, 1) on the shared master clock.
    static func phase(at date: Date) -> Double {
        let raw = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        return raw < 0 ? raw + 1 : raw
    }

    /// Eased sweep progress in [0, 1] inside the active window (smoothstep with calm breathing pause).
    static func sweepProgress(phase t: Double) -> Double {
        if t <= sweepStart { return 0 }
        if t >= sweepEnd { return 1 }
        let u = (t - sweepStart) / (sweepEnd - sweepStart)
        return u * u * (3 - 2 * u)
    }

    /// The band at `phase` in a span `span` wide: its leading edge (0 = the span's leading edge) and its width.
    static func band(span: CGFloat, phase t: Double) -> (lead: CGFloat, width: CGFloat) {
        let p = sweepProgress(phase: t)
        let width = max(span * 0.56, 76)
        return (-width + (span + width * 2) * CGFloat(p), width)
    }

    static func band(span: CGFloat, at date: Date) -> (lead: CGFloat, width: CGFloat) {
        band(span: span, phase: phase(at: date))
    }

    var active = true
    /// Where this content starts inside the span the band crosses.
    var leadingInset: CGFloat = 0
    /// Optional fixed phase (0..<1) for previews and deterministic renders.
    var fixedPhase: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isWindowVisible) private var windowVisible

    private var stops: [Gradient.Stop] {
        if scheme == .dark {
            [
                .init(color: .clear, location: 0.0),
                .init(color: Theme.accent.opacity(0.42), location: 0.26),
                .init(color: Color(paletteHex: 0xF0FBFF, opacity: 0.98), location: 0.50),
                .init(color: Theme.running.opacity(0.62), location: 0.74),
                .init(color: .clear, location: 1.0),
            ]
        } else {
            [
                .init(color: .clear, location: 0.0),
                .init(color: Theme.accent.opacity(0.45), location: 0.24),
                .init(color: Color(paletteHex: 0x0EA5C6, opacity: 0.96), location: 0.50),
                .init(color: Theme.accent.opacity(0.50), location: 0.76),
                .init(color: .clear, location: 1.0),
            ]
        }
    }

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content.overlay {
                Group {
                    if let fixedPhase {
                        sweepLayer(phase: fixedPhase)
                    } else {
                        #if os(iOS)
                        let power = IOSPowerPolicy.shared
                        TimelineView(.animation(minimumInterval: power.ambientFrameInterval, paused: power.pauseAmbientAnimations)) { tl in
                            sweepLayer(phase: Shimmer.phase(at: tl.date))
                        }
                        #else
                        MacShimmerSweepView(leadingInset: leadingInset, dark: scheme == .dark, animate: windowVisible)
                        #endif
                    }
                }
                .blendMode(.sourceAtop)
                .allowsHitTesting(false)
            }
            .compositingGroup()
        } else {
            content
        }
    }

    /// Pure GPU Canvas sweep: zero per-frame GeometryReader or SwiftUI layout diff at 120-144Hz.
    private func sweepLayer(phase: Double) -> some View {
        let gradientStops = stops
        return Canvas { ctx, size in
            guard phase > Self.sweepStart && phase < Self.sweepEnd, size.width > 0, size.height > 0 else { return }
            let band = Shimmer.band(span: leadingInset + size.width, phase: phase)
            let x0 = band.lead - leadingInset
            let rect = CGRect(x: x0, y: 0, width: band.width, height: size.height)
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(stops: gradientStops),
                    startPoint: CGPoint(x: x0, y: 0),
                    endPoint: CGPoint(x: x0 + band.width, y: 0)
                )
            )
        }
    }
}

extension View {
    func shimmer(_ active: Bool = true, leadingInset: CGFloat = 0, fixedPhase: Double? = nil) -> some View {
        modifier(Shimmer(active: active, leadingInset: leadingInset, fixedPhase: fixedPhase))
    }
}

#if os(macOS)
/// Pure Core Animation gradient sweep for macOS: animates on WindowServer GPU with zero SwiftUI per-frame layout or
/// TimelineView CPU wakeups, and pauses completely when the hosting window is hidden or occluded.
private struct MacShimmerSweepView: NSViewRepresentable {
    let leadingInset: CGFloat
    let dark: Bool
    let animate: Bool

    final class SweepView: NSView {
        private let gradient = CAGradientLayer()
        private var lastKey: Key?

        private struct Key: Equatable {
            let width: CGFloat
            let height: CGFloat
            let leadingInset: CGFloat
            let dark: Bool
            let animate: Bool
        }

        var leadingInset: CGFloat = 0
        var dark = true
        var animate = true

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.addSublayer(gradient)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            sync()
        }

        func sync() {
            let key = Key(width: bounds.width, height: bounds.height, leadingInset: leadingInset, dark: dark, animate: animate)
            guard key != lastKey else { return }
            lastKey = key

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            guard animate, bounds.width > 0, bounds.height > 0 else {
                gradient.removeAnimation(forKey: "leash.shimmer")
                gradient.isHidden = true
                return
            }

            let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
            if dark {
                gradient.colors = [
                    clear,
                    srgb(LeashPalette.accent.dark, alpha: 0.42),
                    srgb(0xF0FBFF, alpha: 0.98),
                    srgb(LeashPalette.running.dark, alpha: 0.62),
                    clear,
                ]
                gradient.locations = [0.0, 0.26, 0.50, 0.74, 1.0]
            } else {
                gradient.colors = [
                    clear,
                    srgb(LeashPalette.accent.light, alpha: 0.45),
                    srgb(0x0EA5C6, alpha: 0.96),
                    srgb(LeashPalette.accent.light, alpha: 0.50),
                    clear,
                ]
                gradient.locations = [0.0, 0.24, 0.50, 0.76, 1.0]
            }

            let span = leadingInset + bounds.width
            let bandWidth = max(span * 0.56, 76)
            let startCenter = (-bandWidth - leadingInset) + bandWidth / 2
            let endCenter = (span + bandWidth - leadingInset) + bandWidth / 2
            gradient.isHidden = false
            gradient.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: bounds.height)
            gradient.position = CGPoint(x: startCenter, y: bounds.height / 2)

            let anim = CAKeyframeAnimation(keyPath: "position.x")
            anim.values = [startCenter, startCenter, endCenter, endCenter]
            anim.keyTimes = [0.0, 0.16, 0.88, 1.0]
            anim.timingFunctions = [
                CAMediaTimingFunction(name: .linear),
                CAMediaTimingFunction(name: .easeInEaseOut),
                CAMediaTimingFunction(name: .linear),
            ]
            anim.duration = Shimmer.period
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            anim.beginTime = CACurrentMediaTime() - Shimmer.phase(at: Date()) * Shimmer.period
            gradient.add(anim, forKey: "leash.shimmer")
        }

        private func srgb(_ hex: UInt32, alpha: CGFloat) -> CGColor {
            CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                    green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
    }

    func makeNSView(context: Context) -> SweepView {
        let v = SweepView(frame: .zero)
        v.leadingInset = leadingInset
        v.dark = dark
        v.animate = animate
        return v
    }

    func updateNSView(_ nsView: SweepView, context: Context) {
        nsView.leadingInset = leadingInset
        nsView.dark = dark
        nsView.animate = animate
        nsView.sync()
    }
}

/// Core Animation layer-backed 8-spoke `ActivitySpinner` for macOS: rotates in crisp 45° steps on the GPU
/// with zero `TimelineView` or SwiftUI `ViewGraph` wakeups, pausing completely when hidden or occluded.
struct MacActivitySpinnerLayerView: NSViewRepresentable {
    let size: CGFloat
    let color: Color
    let animate: Bool

    final class SpinnerView: NSView {
        private static let spokeCount = 8
        private static let animKey = "leash.spinner"
        private let wheel = CALayer()
        private var spokes: [CALayer] = []
        private var currentSize: CGFloat = 16
        private var currentColor: Color = Theme.textSecondary
        private var currentAnimate = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            wheel.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
            layer?.addSublayer(wheel)
            for i in 0..<Self.spokeCount {
                let s = CALayer()
                s.actions = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(), "backgroundColor": NSNull(), "transform": NSNull()]
                let age = (Self.spokeCount - i) % Self.spokeCount
                s.opacity = Float(1.0 - (Double(age) / Double(Self.spokeCount)) * 0.78)
                wheel.addSublayer(s)
                spokes.append(s)
            }
        }

        required init?(coder: NSCoder) { nil }

        func configure(size: CGFloat, color: Color, animate: Bool) {
            let geomChanged = abs(currentSize - size) > 0.25
            let animChanged = currentAnimate != animate
            currentSize = size
            currentColor = color
            currentAnimate = animate
            if geomChanged { layoutSpokes() }
            applyColorAndAnimation(forceRestart: animChanged)
        }

        override func layout() {
            super.layout()
            layoutSpokes()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyColorAndAnimation(forceRestart: false)
        }

        private func layoutSpokes() {
            let side = min(bounds.width > 0 ? bounds.width : currentSize, bounds.height > 0 ? bounds.height : currentSize)
            let spokeW = max(1.35, side * 0.145)
            let spokeH = side * 0.28
            let innerR = side * 0.22
            let radius = innerR + spokeH * 0.5
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            wheel.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            wheel.position = CGPoint(x: bounds.midX, y: bounds.midY)
            for (i, s) in spokes.enumerated() {
                let angle = Double(i) * (2.0 * .pi / Double(Self.spokeCount))
                s.bounds = CGRect(x: 0, y: 0, width: spokeW, height: spokeH)
                s.cornerRadius = spokeW * 0.5
                s.position = CGPoint(x: side * 0.5 + CGFloat(sin(angle)) * radius,
                                     y: side * 0.5 - CGFloat(cos(angle)) * radius)
                s.transform = CATransform3DMakeRotation(CGFloat(angle), 0, 0, 1)
            }
            CATransaction.commit()
        }

        private func applyColorAndAnimation(forceRestart: Bool) {
            var cg = NSColor.secondaryLabelColor.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                cg = NSColor(currentColor).cgColor
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for s in spokes { s.backgroundColor = cg }
            if !currentAnimate {
                wheel.removeAnimation(forKey: Self.animKey)
                wheel.transform = CATransform3DIdentity
            } else if forceRestart || wheel.animation(forKey: Self.animKey) == nil {
                let anim = CAKeyframeAnimation(keyPath: "transform.rotation.z")
                anim.values = (0..<Self.spokeCount).map { Double($0) * (2.0 * .pi / Double(Self.spokeCount)) }
                anim.keyTimes = (0...Self.spokeCount).map { NSNumber(value: Double($0) / Double(Self.spokeCount)) }
                anim.calculationMode = .discrete
                anim.duration = Double(Self.spokeCount) * 0.1
                anim.repeatCount = .infinity
                anim.isRemovedOnCompletion = false
                wheel.add(anim, forKey: Self.animKey)
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> SpinnerView {
        let v = SpinnerView(frame: .zero)
        v.configure(size: size, color: color, animate: animate)
        return v
    }

    func updateNSView(_ view: SpinnerView, context: Context) {
        view.configure(size: size, color: color, animate: animate)
    }
}
#endif
