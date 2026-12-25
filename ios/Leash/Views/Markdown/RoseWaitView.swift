import QuartzCore
import SwiftUI

/// Section 1 waiting figure: polar rose `r = cos(3θ)` drawn in the text ink alone beside a shimmering
/// "Thinking" label. Skips appearing if the first chunk arrives within 300ms; otherwise fades in over
/// 280ms from scale 0.9 and fades out over 200ms when streaming begins. Driven by `StreamFrameClock`.
struct RoseWaitView: View {
    var label: String = String(localized: "status.thinking", defaultValue: "Thinking", comment: "Waiting status label beside the rose figure while the agent is thinking")
    var labelSize: CGFloat = 13
    /// When the turn started (used to honour the 300ms fast-chunk grace period accurately).
    var startedAt: Date? = nil
    var skipGraceSeconds: Double = StreamTokens.waitSkipGraceSeconds
    var ink: Color = Theme.textPrimary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isWindowVisible) private var windowVisible
    @State private var shown = false
    @State private var elapsed: Double = 0
    @State private var anchorTime: CFTimeInterval = CACurrentMediaTime()
    @State private var clockToken: UUID?
    @State private var graceTask: Task<Void, Never>?

    private var figureSize: CGFloat { (labelSize * 1.5).rounded() }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            roseCanvas
                .frame(width: figureSize, height: figureSize)
                .accessibilityHidden(true)

            shimmeringLabel
        }
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown || reduceMotion ? 1.0 : StreamTokens.waitInitialScale, anchor: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .onAppear(perform: start)
        .onDisappear(perform: stop)
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                detachClock()
            } else if shown {
                attachClock()
            }
        }
    }

    private var roseCanvas: some View {
        #if os(macOS)
        MacRoseCanvasLayerView(ink: ink, dark: scheme == .dark, animate: shown && windowVisible && !reduceMotion, reduceMotion: reduceMotion)
        #else
        Canvas { ctx, size in
            Self.drawRose(&ctx, size: size, ink: ink, elapsed: elapsed, reducedMotion: reduceMotion)
        }
        #endif
    }

    private var shimmeringLabel: some View {
        let baseOpacity = scheme == .dark ? 0.56 : 0.54
        return Text(label)
            .font(.system(size: labelSize, weight: .medium))
            .foregroundStyle(ink.opacity(baseOpacity))
            .overlay {
                if !reduceMotion {
                    #if os(macOS)
                    MacRoseSheenLayerView(ink: ink, dark: scheme == .dark, animate: shown && windowVisible)
                        .blendMode(.sourceAtop)
                        .allowsHitTesting(false)
                    #else
                    Canvas { ctx, size in
                        guard size.width > 0, size.height > 0 else { return }
                        let period = StreamTokens.waitSheenPeriod
                        let phase = elapsed.truncatingRemainder(dividingBy: period) / period
                        let bandWidth = max(size.width * 0.55, 42)
                        let lead = -bandWidth + (size.width + bandWidth * 2) * CGFloat(phase)
                        let rect = CGRect(x: lead, y: 0, width: bandWidth, height: size.height)
                        ctx.fill(
                            Path(rect),
                            with: .linearGradient(
                                Gradient(stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: ink.opacity(0.95), location: 0.5),
                                    .init(color: .clear, location: 1.0),
                                ]),
                                startPoint: CGPoint(x: lead, y: 0),
                                endPoint: CGPoint(x: lead + bandWidth, y: 0)
                            )
                        )
                    }
                    .blendMode(.sourceAtop)
                    .allowsHitTesting(false)
                    #endif
                }
            }
            .compositingGroup()
    }

    // MARK: - Lifecycle

    private func start() {
        anchorTime = CACurrentMediaTime()
        let alreadyWaited = startedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0
        let remainingGrace = max(0, skipGraceSeconds - alreadyWaited)

        if remainingGrace <= 0.01 {
            revealNow()
        } else {
            shown = false
            graceTask?.cancel()
            graceTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(remainingGrace))
                guard !Task.isCancelled else { return }
                revealNow()
            }
        }
    }

    private func revealNow() {
        let anim: Animation = reduceMotion
            ? .easeOut(duration: StreamTokens.reducedMotionFadeDuration)
            : .timingCurve(0, 0, 0.2, 1, duration: StreamTokens.waitFadeInSeconds)
        withAnimation(anim) {
            shown = true
        }
        if !reduceMotion {
            attachClock()
        }
    }

    private func stop() {
        graceTask?.cancel()
        graceTask = nil
        detachClock()
    }

    private func attachClock() {
        #if os(macOS)
        // macOS renders via GPU Core Animation layers (MacRoseCanvasLayerView & MacRoseSheenLayerView).
        #else
        guard clockToken == nil else { return }
        clockToken = StreamFrameClock.shared.addObserver { now, _ in
            elapsed = max(0, now - anchorTime)
        }
        #endif
    }

    private func detachClock() {
        if let token = clockToken {
            StreamFrameClock.shared.removeObserver(token)
            clockToken = nil
        }
    }

    // MARK: - Rose Geometry: r = cos(3θ) in a 64-unit square

    static func rosePoint(theta: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let r = cos(3.0 * theta)
        return CGPoint(
            x: center.x + radius * CGFloat(r * cos(theta)),
            y: center.y + radius * CGFloat(r * sin(theta))
        )
    }

    static func drawRose(
        _ ctx: inout GraphicsContext,
        size: CGSize,
        ink: Color,
        elapsed: Double,
        reducedMotion: Bool
    ) {
        let side = min(size.width, size.height)
        guard side > 0 else { return }
        let unit = side / 64.0
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let radius = 26.0 * unit

        // Full 3-petal guide curve: θ in [0, π] traces r = cos(3θ) completely.
        var guide = Path()
        let guideSteps = 120
        for i in 0...guideSteps {
            let theta = Double(i) / Double(guideSteps) * Double.pi
            let pt = rosePoint(theta: theta, center: center, radius: radius)
            if i == 0 { guide.move(to: pt) } else { guide.addLine(to: pt) }
        }
        guide.closeSubpath()
        ctx.stroke(
            guide,
            with: .color(ink.opacity(StreamTokens.waitGuideOpacity)),
            style: StrokeStyle(lineWidth: 2.4 * unit, lineCap: .round, lineJoin: .round)
        )

        if reducedMotion {
            // Still rose for Reduce Motion: crisp static outline in ink without motion.
            ctx.stroke(
                guide,
                with: .color(ink.opacity(0.45)),
                style: StrokeStyle(lineWidth: 1.6 * unit, lineCap: .round, lineJoin: .round)
            )
            return
        }

        // Single continuous tapered stroke from tail (s = 0) to head (s = 1).
        let headTheta = elapsed * StreamTokens.waitAngularSpeed
        let trailLen = StreamTokens.waitTrailRadians
        let segments = 28
        for i in 0..<segments {
            let s0 = Double(i) / Double(segments)
            let s1 = Double(i + 1) / Double(segments)
            let sMid = (s0 + s1) * 0.5
            let t0 = headTheta - trailLen * (1.0 - s0)
            let t1 = headTheta - trailLen * (1.0 - s1)
            let tMid = (t0 + t1) * 0.5

            var seg = Path()
            seg.move(to: rosePoint(theta: t0, center: center, radius: radius))
            seg.addLine(to: rosePoint(theta: tMid, center: center, radius: radius))
            seg.addLine(to: rosePoint(theta: t1, center: center, radius: radius))

            let opacity = pow(sMid, 1.8)
            let width = (0.4 + 7.0 * pow(sMid, 0.9)) * unit
            ctx.stroke(
                seg,
                with: .color(ink.opacity(opacity)),
                style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
            )
        }
    }
}
