import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Leash's Orbit telemetry micro-matrix: 21 micro-squircle LED cells (a concentric 5×5 circular aperture with a center
/// nucleus, 8-cell inner ring, and 12-cell outer rim). A clockwise orbital comet with phosphor trail, a counter-rotating
/// inner harmonic, and a periodic core-to-rim radial ping run continuously on `Shimmer.period`, handing energy directly
/// into the synchronized text shimmer. With Reduce Motion, the aperture holds a calm concentric glow that breathes softly.
struct LiveDots: View {
    var textWidth: CGFloat = 0
    var textInset: CGFloat = 0
    var columnWidth: CGFloat = 18
    /// Explicit square dimension when used inside `OrbitLivePill`; nil sizes to the environment font.
    var size: CGFloat? = nil
    /// Optional fixed phase (0..<1) for deterministic renders and previews.
    var fixedPhase: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isWindowVisible) private var windowVisible

    var body: some View {
        Group {
            if let size {
                matrixCanvas.frame(width: size, height: size)
            } else {
                Image(systemName: "smallcircle.filled.circle")
                    .hidden()
                    .overlay { matrixCanvas }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var matrixCanvas: some View {
        if let fixedPhase {
            Canvas { ctx, sz in draw(&ctx, size: sz, phase: fixedPhase) }
        } else {
            #if os(iOS)
            let power = IOSPowerPolicy.shared
            TimelineView(.animation(minimumInterval: power.ambientFrameInterval, paused: power.pauseAmbientAnimations)) { tl in
                Canvas { ctx, sz in draw(&ctx, size: sz, phase: Shimmer.phase(at: tl.date)) }
            }
            #else
            MacLiveDotsLayerView(
                dark: scheme == .dark,
                highContrast: contrast == .increased,
                reduceMotion: reduceMotion,
                animate: windowVisible
            )
            #endif
        }
    }

    private struct CellGeo {
        let row: Int
        let col: Int
        let r: Double
        let angle: Double
        let outerMask: Double
        let innerMask: Double
        let reduceRadial: Double
        let isCore: Bool
    }

    /// Static geometry for the 21 circular-aperture cells: eliminates per-frame hypot, atan2, and static exp calls.
    private static let cells: [CellGeo] = {
        var list: [CellGeo] = []
        list.reserveCapacity(21)
        for row in 0..<5 {
            for col in 0..<5 where !((row == 0 || row == 4) && (col == 0 || col == 4)) {
                let dx = Double(col) - 2.0
                let dy = Double(row) - 2.0
                let r = hypot(dx, dy)
                let angle = atan2(dy, dx)
                let outerMask = exp(-pow((r - 2.08) / 0.52, 2))
                let innerMask = exp(-pow((r - 1.18) / 0.50, 2))
                let reduceRadial = exp(-pow(r / 1.85, 2))
                list.append(CellGeo(row: row, col: col, r: r, angle: angle, outerMask: outerMask, innerMask: innerMask, reduceRadial: reduceRadial, isCore: r < 0.1))
            }
        }
        return list
    }()

    /// Evaluates one cell's normalized energy [0, 1] and cyan-vs-indigo temperature [0, 1].
    static func cellState(row: Int, col: Int, phase t: Double, reduceMotion: Bool) -> (energy: Double, temp: Double) {
        if let geo = cells.first(where: { $0.row == row && $0.col == col }) {
            return evaluate(geo, phase: t, reduceMotion: reduceMotion)
        }
        let dx = Double(col) - 2.0
        let dy = Double(row) - 2.0
        let r = hypot(dx, dy)
        let geo = CellGeo(
            row: row,
            col: col,
            r: r,
            angle: atan2(dy, dx),
            outerMask: exp(-pow((r - 2.08) / 0.52, 2)),
            innerMask: exp(-pow((r - 1.18) / 0.50, 2)),
            reduceRadial: exp(-pow(r / 1.85, 2)),
            isCore: r < 0.1
        )
        return evaluate(geo, phase: t, reduceMotion: reduceMotion)
    }

    /// Fast angle wrap into (-π, π], avoiding per-cell sin/cos/atan2 calls at 120-144Hz.
    @inline(__always)
    private static func wrapAngle(_ raw: Double) -> Double {
        let twoPi = 2.0 * Double.pi
        var a = raw.truncatingRemainder(dividingBy: twoPi)
        if a <= -Double.pi { a += twoPi }
        else if a > Double.pi { a -= twoPi }
        return a
    }

    private static func evaluate(_ cell: CellGeo, phase t: Double, reduceMotion: Bool) -> (energy: Double, temp: Double) {
        if reduceMotion {
            let breath = 0.5 + 0.5 * sin(2 * .pi * t - .pi / 2)
            let energy = min(1.0, (0.28 + 0.62 * cell.reduceRadial) * (0.68 + 0.32 * breath))
            return (energy, 0.35 + 0.45 * cell.reduceRadial)
        }

        // 1. Outer orbital comet (clockwise, passes 3 o'clock at t = 0.25 to launch the shimmer)
        let alpha1 = 2 * .pi * t - .pi / 2
        let signed1 = wrapAngle(alpha1 - cell.angle)
        let comet1 = signed1 >= 0 ? exp(-signed1 / 1.05) : exp(-pow(signed1 / 0.28, 2))
        let outerEnergy = cell.outerMask * comet1 * 0.94

        // 2. Inner counter-rotating harmonic (gentle intelligent interference)
        let alpha2 = -2 * .pi * t + .pi / 4
        let signed2 = wrapAngle(alpha2 - cell.angle)
        let comet2 = signed2 >= 0 ? exp(-signed2 / 1.15) : exp(-pow(signed2 / 0.35, 2))
        let innerEnergy = cell.innerMask * comet2 * 0.72

        // 3. Center nucleus pulse & outward radial ping (t = 0.05..0.48)
        let coreGather = cell.isCore ? (0.42 + 0.54 * (0.5 + 0.5 * cos(2 * .pi * (t - 0.14)))) : 0.0
        var ping = 0.0
        if t >= 0.05 && t <= 0.49 {
            let u = (t - 0.05) / 0.44
            let waveR = u * 2.75
            let env = sin(.pi * u)
            ping = 0.80 * env * exp(-pow((cell.r - waveR) / 0.52, 2))
        }

        let energy = min(1.0, max(outerEnergy, max(innerEnergy, max(ping, coreGather))))
        let cyanSignal = max(outerEnergy, ping)
        let indigoSignal = max(innerEnergy, coreGather * 0.5)
        let temp = (cyanSignal + indigoSignal) > 0.001
            ? min(1.0, max(0.0, cyanSignal / (cyanSignal + indigoSignal * 0.85)))
            : 0.5
        return (energy, temp)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, phase t: Double) {
        let pitch = min(size.width, size.height) / 5
        let origin = CGPoint(x: (size.width - pitch * 5) / 2, y: (size.height - pitch * 5) / 2)
        let isDark = scheme == .dark
        let substrateColor = Theme.accent.opacity((isDark ? 0.14 : 0.12) + (contrast == .increased ? 0.08 : 0))

        for cell in Self.cells {
            let cx = origin.x + (CGFloat(cell.col) + 0.5) * pitch
            let cy = origin.y + (CGFloat(cell.row) + 0.5) * pitch
            let (energy, temp) = Self.evaluate(cell, phase: t, reduceMotion: reduceMotion)

            // Soft emissive bloom behind active cells (zero blur-filter cost)
            if energy > 0.28 {
                let haloStrength = (energy - 0.28) / 0.72
                let haloAlpha = (isDark ? 0.32 : 0.14) * haloStrength * haloStrength
                let haloRadius = pitch * (0.82 + 0.56 * CGFloat(energy))
                let haloColor = cellColor(energy: energy, temp: temp, isDark: isDark)
                let haloRect = CGRect(x: cx - haloRadius, y: cy - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
                ctx.fill(
                    Path(ellipseIn: haloRect),
                    with: .radialGradient(
                        Gradient(colors: [haloColor.opacity(haloAlpha), haloColor.opacity(0)]),
                        center: CGPoint(x: cx, y: cy),
                        startRadius: 0,
                        endRadius: haloRadius
                    )
                )
            }

            // Precision micro-squircle cell: substrate always present, active light scales cleanly on top
            let d = pitch * (0.48 + 0.29 * CGFloat(energy))
            let rect = CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d)
            let corner = d * 0.34
            let cellPath = Path(roundedRect: rect, cornerRadius: corner, style: .continuous)

            ctx.fill(cellPath, with: .color(substrateColor))

            if energy > 0.02 {
                let activeAlpha = min(1.0, (isDark ? 0.20 : 0.26) + (isDark ? 0.80 : 0.74) * pow(energy, 0.84))
                ctx.fill(cellPath, with: .color(cellColor(energy: energy, temp: temp, isDark: isDark).opacity(activeAlpha)))
            }
        }
    }

    private func cellColor(energy: Double, temp: Double, isDark: Bool) -> Color {
        if isDark {
            // Orbit Indigo (#8088FF) → Orbit Cyan (#4FD8EE) → Starlight Ice (#EFFAFF)
            let base = lerpRGB(r0: 0.502, g0: 0.533, b0: 1.000, r1: 0.310, g1: 0.847, b1: 0.933, t: temp)
            let hot = max(0, (energy - 0.62) / 0.38)
            return lerpColor(base, r1: 0.937, g1: 0.980, b1: 1.000, t: hot * 0.88)
        } else {
            // Jewel Indigo (#4B50E6) → Orbit Cyan (#0A9CB8) → Backlit Cyan Core (#22C1DC)
            let base = lerpRGB(r0: 0.294, g0: 0.314, b0: 0.902, r1: 0.039, g1: 0.612, b1: 0.722, t: temp)
            let hot = max(0, (energy - 0.66) / 0.34)
            return lerpColor(base, r1: 0.133, g1: 0.757, b1: 0.863, t: hot * 0.65)
        }
    }

    private func lerpRGB(r0: Double, g0: Double, b0: Double, r1: Double, g1: Double, b1: Double, t: Double) -> (Double, Double, Double) {
        let c = min(1, max(0, t))
        return (r0 + (r1 - r0) * c, g0 + (g1 - g0) * c, b0 + (b1 - b0) * c)
    }

    private func lerpColor(_ c0: (Double, Double, Double), r1: Double, g1: Double, b1: Double, t: Double) -> Color {
        let k = min(1, max(0, t))
        return Color(.sRGB, red: c0.0 + (r1 - c0.0) * k, green: c0.1 + (g1 - c0.1) * k, blue: c0.2 + (b1 - c0.2) * k, opacity: 1)
    }
}

/// Delicate breathing cyan-indigo beacon dot aligned on the left rail for active mid-turn segment rows.
/// Runs purely on Core Animation GPU transforms (zero TimelineView CPU wakeups; 120fps on ProMotion).
struct OrbitLiveBeacon: View {
    var size: CGFloat = 4.5
    var fixedPhase: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isWindowVisible) private var windowVisible
    @State private var pulsing = false

    var body: some View {
        if reduceMotion {
            Circle()
                .fill(Theme.running.opacity(0.85))
                .frame(width: size, height: size)
        } else if let fixedPhase {
            beacon(wave: 0.5 + 0.5 * sin(2 * .pi * fixedPhase - .pi / 2))
        } else {
            #if os(macOS)
            MacOrbitLiveBeaconLayer(size: size, dark: scheme == .dark, animate: windowVisible)
                .frame(width: size * 2.1, height: size * 2.1)
            #else
            let isDark = scheme == .dark
            ZStack {
                Circle()
                    .fill(Theme.running.opacity(isDark ? 0.28 : 0.16))
                    .frame(width: size * 2.0, height: size * 2.0)
                    .scaleEffect(pulsing ? 1.0 : 0.72)
                    .opacity(pulsing ? 1.0 : 0.15)
                Circle()
                    .fill(Theme.running)
                    .frame(width: size, height: size)
                    .scaleEffect(pulsing ? 1.06 : 0.92)
            }
            .frame(width: size * 2.1, height: size * 2.1)
            .onAppear {
                withAnimation(.easeInOut(duration: Shimmer.period / 2).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            #endif
        }
    }

    private func beacon(wave: Double) -> some View {
        let isDark = scheme == .dark
        return ZStack {
            Circle()
                .fill(Theme.running.opacity((isDark ? 0.28 : 0.16) * wave))
                .frame(width: size * (1.5 + 0.5 * wave), height: size * (1.5 + 0.5 * wave))
            Circle()
                .fill(Theme.accent.mix(with: Theme.running, by: 0.35 + 0.55 * wave))
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.1, height: size * 2.1)
    }
}

/// Small progress ring (quota, context, steps).
struct RingGauge: View {
    var fraction: Double?        // nil = unknown (dashed)
    var size: CGFloat = 14
    var lineWidth: CGFloat = 2
    var tint: Color = Theme.accent

    var body: some View {
        ZStack {
            Circle().stroke(Theme.textTertiary.opacity(0.35), style: StrokeStyle(lineWidth: lineWidth, dash: fraction == nil ? [2, 2] : []))
            if let f = fraction {
                Circle().trim(from: 0, to: max(0.02, min(1, f)))
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
    }
}

#if os(macOS)
private struct MacOrbitLiveBeaconLayer: NSViewRepresentable {
    let size: CGFloat
    let dark: Bool
    let animate: Bool

    final class BeaconView: NSView {
        private let halo = CALayer()
        private let core = CALayer()
        private var lastKey: Key?

        private struct Key: Equatable { let size: CGFloat; let dark: Bool; let animate: Bool }
        var dotSize: CGFloat = 4.5
        var dark = true
        var animate = true

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(halo)
            layer?.addSublayer(core)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            sync()
        }

        func sync() {
            let key = Key(size: dotSize, dark: dark, animate: animate)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            halo.position = center
            core.position = center
            guard key != lastKey else { return }
            lastKey = key

            let hex = dark ? LeashPalette.running.dark : LeashPalette.running.light
            let r = CGFloat((hex >> 16) & 0xFF) / 255
            let g = CGFloat((hex >> 8) & 0xFF) / 255
            let b = CGFloat(hex & 0xFF) / 255

            let haloD = dotSize * 2.0
            halo.bounds = CGRect(x: 0, y: 0, width: haloD, height: haloD)
            halo.cornerRadius = haloD / 2
            halo.backgroundColor = CGColor(srgbRed: r, green: g, blue: b, alpha: dark ? 0.28 : 0.16)

            core.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
            core.cornerRadius = dotSize / 2
            core.backgroundColor = CGColor(srgbRed: r, green: g, blue: b, alpha: 1)

            halo.removeAllAnimations()
            core.removeAllAnimations()
            if animate {
                let dur = Shimmer.period / 2
                let timing = CAMediaTimingFunction(name: .easeInEaseOut)
                let hScale = CABasicAnimation(keyPath: "transform.scale")
                hScale.fromValue = 0.72; hScale.toValue = 1.0; hScale.duration = dur
                hScale.autoreverses = true; hScale.repeatCount = .infinity; hScale.timingFunction = timing
                hScale.isRemovedOnCompletion = false
                halo.add(hScale, forKey: "scale")

                let hOp = CABasicAnimation(keyPath: "opacity")
                hOp.fromValue = 0.15; hOp.toValue = 1.0; hOp.duration = dur
                hOp.autoreverses = true; hOp.repeatCount = .infinity; hOp.timingFunction = timing
                hOp.isRemovedOnCompletion = false
                halo.add(hOp, forKey: "opacity")

                let cScale = CABasicAnimation(keyPath: "transform.scale")
                cScale.fromValue = 0.92; cScale.toValue = 1.06; cScale.duration = dur
                cScale.autoreverses = true; cScale.repeatCount = .infinity; cScale.timingFunction = timing
                cScale.isRemovedOnCompletion = false
                core.add(cScale, forKey: "scale")
            } else {
                halo.opacity = 1.0
                halo.transform = CATransform3DIdentity
                core.transform = CATransform3DIdentity
            }
        }
    }

    func makeNSView(context: Context) -> BeaconView {
        let v = BeaconView(frame: .zero)
        v.dotSize = size; v.dark = dark; v.animate = animate
        return v
    }

    func updateNSView(_ nsView: BeaconView, context: Context) {
        nsView.dotSize = size; nsView.dark = dark; nsView.animate = animate
        nsView.sync()
    }
}
#endif
