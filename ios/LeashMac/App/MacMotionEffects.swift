import AppKit
import SwiftUI

// MARK: - GPU-Accelerated Motion & Visual Polish Primitives for Leash Mac

/// Three fluidly pulsing vertical equalizer bars driven by pure Core Animation GPU layer transforms.
/// Zero SwiftUI AnimatableAttribute / NSHostingView CPU wakeups; silky 120fps on ProMotion displays.
struct MacLiveEqualizer: View {
    var tint: Color = Theme.running
    var height: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isWindowVisible) private var windowVisible

    var body: some View {
        MacLiveEqualizerLayerView(tint: tint, height: height, dark: colorScheme == .dark, animate: !reduceMotion && windowVisible)
            .frame(width: 10.6, height: height)
    }
}

private struct MacLiveEqualizerLayerView: NSViewRepresentable {
    let tint: Color
    let height: CGFloat
    let dark: Bool
    let animate: Bool

    final class BarsView: NSView {
        private struct Spec { let minScale: CGFloat; let maxScale: CGFloat; let duration: Double; let delay: Double }
        private static let specs = [
            Spec(minScale: 0.35, maxScale: 0.90, duration: 0.72, delay: 0.00),
            Spec(minScale: 0.45, maxScale: 1.00, duration: 0.64, delay: 0.16),
            Spec(minScale: 0.30, maxScale: 0.82, duration: 0.78, delay: 0.30),
        ]
        private struct Key: Equatable { let height: CGFloat; let dark: Bool; let animate: Bool; let tint: Color }

        private let bars: [CALayer] = (0..<3).map { _ in CALayer() }
        private var lastKey: Key?
        var tint: Color = Theme.running
        var barHeight: CGFloat = 12
        var dark = true
        var animate = true

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for bar in bars {
                bar.cornerRadius = 1.1
                bar.anchorPoint = CGPoint(x: 0.5, y: 0)
                layer?.addSublayer(bar)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            lastKey = nil
            sync()
        }

        override func layout() {
            super.layout()
            sync()
        }

        func sync() {
            let key = Key(height: barHeight, dark: dark, animate: animate, tint: tint)
            guard key != lastKey else { return }
            lastKey = key

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            var resolvedCG = NSColor.controlAccentColor.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                resolvedCG = NSColor(tint).cgColor
            }

            let barW: CGFloat = 2.2
            let spacing: CGFloat = 2.0
            let now = CACurrentMediaTime()
            for (i, bar) in bars.enumerated() {
                let spec = Self.specs[i]
                bar.backgroundColor = resolvedCG
                bar.bounds = CGRect(x: 0, y: 0, width: barW, height: barHeight)
                bar.position = CGPoint(x: CGFloat(i) * (barW + spacing) + barW / 2, y: 0)
                bar.removeAnimation(forKey: "leash.eq")
                if animate {
                    bar.transform = CATransform3DMakeScale(1, spec.minScale, 1)
                    let anim = CABasicAnimation(keyPath: "transform.scale.y")
                    anim.fromValue = spec.minScale
                    anim.toValue = spec.maxScale
                    anim.duration = spec.duration
                    anim.autoreverses = true
                    anim.repeatCount = .infinity
                    anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    anim.beginTime = now - spec.delay
                    anim.isRemovedOnCompletion = false
                    bar.add(anim, forKey: "leash.eq")
                } else {
                    bar.transform = CATransform3DMakeScale(1, 0.65, 1)
                }
            }
        }
    }

    func makeNSView(context: Context) -> BarsView {
        let v = BarsView(frame: .zero)
        v.tint = tint; v.barHeight = height; v.dark = dark; v.animate = animate
        return v
    }

    func updateNSView(_ nsView: BarsView, context: Context) {
        nsView.tint = tint; nsView.barHeight = height; nsView.dark = dark; nsView.animate = animate
        nsView.sync()
    }
}

/// Subtle animated aurora light beam drawn along an active streaming header or focused composer edge.
struct MacAuroraBeam: View {
    let primary: Color
    let secondary: Color
    var height: CGFloat = 2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -0.6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(primary.opacity(0.14))
                if !reduceMotion {
                    LinearGradient(
                        colors: [.clear, primary.opacity(0.85), secondary, primary.opacity(0.85), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: max(geo.size.width * 0.48, 120))
                    .offset(x: phase * geo.size.width)
                } else {
                    LinearGradient(colors: [primary, secondary], startPoint: .leading, endPoint: .trailing)
                        .opacity(0.75)
                }
            }
            .clipped()
        }
        .frame(height: height)
        .onAppear {
            guard !reduceMotion else { return }
            phase = -0.55
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false)) {
                phase = 1.15
            }
        }
    }
}

/// Crisp agent emblem with restrained tint halo (calm at rest; subtle breath only while actively working).
struct MacAgentOrb: View {
    let agent: String
    var size: CGFloat = 48
    var pulsing: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    private var primary: Color { AgentAura.color(for: agent) }
    private var secondary: Color { AgentAura.secondary(for: agent) }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [primary.opacity(pulsing ? 0.22 : 0.12), .clear],
                        center: .center,
                        startRadius: size * 0.2,
                        endRadius: size * 0.78
                    )
                )
                .frame(width: size * 1.45, height: size * 1.45)
                .scaleEffect(pulsing && breathe && !reduceMotion ? 1.05 : 0.98)

            Circle()
                .fill(Theme.bgRaised)
                .frame(width: size, height: size)
                .shadow(color: primary.opacity(0.10), radius: 8, y: 3)
                .overlay {
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [primary.opacity(0.45), secondary.opacity(0.22)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.25
                        )
                }

            AgentIcon(agent: agent, size: size * 0.5)
        }
        .onAppear {
            guard pulsing, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
    }
}

/// Smooth spring-animated circular progress ring for Context Window and Quota telemetry in the Inspector.
struct MacTelemetryRing: View {
    let fraction: Double
    let tint: Color
    var size: CGFloat = 56
    var lineWidth: CGFloat = 5.5
    var label: String
    var sublabel: String? = nil

    private var clamped: Double { min(max(fraction, 0), 1) }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.macHairline, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(
                    AngularGradient(
                        colors: [tint.opacity(0.7), tint],
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360 * max(clamped, 0.05))
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.spring(duration: 0.55, bounce: 0.15), value: clamped)

            VStack(spacing: 0) {
                Text(verbatim: label)
                    .font(.system(size: size * 0.24, weight: .bold).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                if let sublabel {
                    Text(verbatim: sublabel)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// Compact keycap badge for teaching shortcuts subtly across the workspace.
struct MacKeycap: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(Theme.bgRaised.opacity(0.75), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Theme.macHairline, lineWidth: 0.75)
            }
    }
}

/// Hardware-friendly exterior drop shadow for Liquid Glass cards.
/// Decouples shadow rendering from dynamic inner content (text cursors, list rows, typing) so CoreAnimation never
/// re-rasterizes the entire glass subtree's alpha channel on every frame, while keeping glass refraction clear.
struct MacGlassShadowBackdrop: View, Equatable {
    let cornerRadius: CGFloat
    let color: Color
    let radius: CGFloat
    let y: CGFloat

    private var pad: CGFloat { ceil(radius * 3) + ceil(abs(y)) + 2 }

    var body: some View {
        let inset = pad
        Canvas { ctx, size in
            let cardRect = CGRect(
                x: inset,
                y: inset,
                width: size.width - inset * 2,
                height: size.height - inset * 2
            )
            guard cardRect.width > 0, cardRect.height > 0 else { return }
            let cardPath = Path(roundedRect: cardRect, cornerRadius: cornerRadius, style: .continuous)
            var exterior = Path()
            exterior.addRect(CGRect(origin: .zero, size: size))
            exterior.addPath(cardPath)
            ctx.clip(to: exterior, style: FillStyle(eoFill: true))
            ctx.drawLayer { layer in
                layer.addFilter(.shadow(color: color, radius: radius, x: 0, y: y, options: .shadowOnly))
                layer.fill(cardPath, with: .color(.black))
            }
        }
        .padding(-inset)
        .allowsHitTesting(false)
    }
}

extension View {
    /// Renders a soft exterior drop shadow behind a Liquid Glass surface without rasterizing its dynamic contents.
    func macGlassShadow(cornerRadius: CGFloat, color: Color, radius: CGFloat, y: CGFloat = 0) -> some View {
        background {
            MacGlassShadowBackdrop(cornerRadius: cornerRadius, color: color, radius: radius, y: y)
                .equatable()
        }
    }
}
