import CoreGraphics
import Foundation

/// One sampled frame of a thread flight.
struct MacProjectThreadSample {
    let path: CGPath
    let alpha: Double
    let head: Double
    let tail: Double
    let centerline: [CGPoint]
    let outlinePoints: [CGPoint]
}

/// Complete keyframe bundle ready to feed directly into one `CAShapeLayer`.
struct MacProjectThreadKeyframes {
    let paths: [CGPath]
    let alphas: [NSNumber]
    let keyTimes: [NSNumber]
    let duration: CFTimeInterval
    let landingTime: CFTimeInterval
}

/// Pure Variant A flight model (outgoing or returning) that evaluates exact ribbon paths at any time `t`.
struct MacProjectThreadFlight: Sendable {
    enum Direction: Sendable { case outgoing, returning }

    let direction: Direction
    let curve: MacProjectThreadCurve
    let portrait: Bool
    let index: Int
    let count: Int
    let landingTime: Double
    let duration: Double

    private let sagMagnitude: CGFloat
    private let sagDirection: CGFloat

    static func outgoing(from p0: CGPoint, to p3: CGPoint, portrait: Bool, index: Int = 0, count: Int = 1) -> MacProjectThreadFlight {
        let dx = p3.x - p0.x
        let dy = p3.y - p0.y
        let k = CGFloat(Double(index) - Double(count - 1) / 2.0)
        let c: MacProjectThreadCurve = portrait
            ? MacProjectThreadCurve(
                p0: p0,
                p1: CGPoint(x: p0.x + k * 26, y: p0.y + dy * 0.46),
                p2: CGPoint(x: p3.x - 118 - k * 14, y: p3.y - dy * 0.13),
                p3: p3
            )
            : MacProjectThreadCurve(
                p0: p0,
                p1: CGPoint(x: p0.x + dx * (0.94 - 0.05 * k), y: p0.y),
                p2: CGPoint(x: p3.x - dx * (0.30 + 0.05 * k), y: p3.y),
                p3: p3
            )
        let o = MacProjectThreadSpec.Outgoing.self
        let tLand = Self.clamp(o.baseDuration * (o.lengthBase + Double(c.length) / o.lengthDivisor), o.minDuration, o.maxDuration)
        return MacProjectThreadFlight(
            direction: .outgoing,
            curve: c,
            portrait: portrait,
            index: index,
            count: count,
            landingTime: tLand,
            duration: tLand + o.after,
            sagMagnitude: 0,
            sagDirection: 1
        )
    }

    static func returning(from p0: CGPoint, to p3: CGPoint, portrait: Bool, index: Int = 0, count: Int = 1) -> MacProjectThreadFlight {
        let dx = p3.x - p0.x
        let dy = p3.y - p0.y
        let k = CGFloat(Double(index) - Double(count - 1) / 2.0)
        let c: MacProjectThreadCurve = portrait
            ? MacProjectThreadCurve(
                p0: p0,
                p1: CGPoint(x: p0.x - 150 - k * 16, y: p0.y + dy * 0.10),
                p2: CGPoint(x: p3.x - 6 + k * 14, y: p3.y - dy * 0.52),
                p3: p3
            )
            : MacProjectThreadCurve(
                p0: p0,
                p1: CGPoint(x: p0.x + dx * (0.45 - 0.04 * k), y: p0.y + dy * 0.06),
                p2: CGPoint(x: p3.x - dx * (0.45 + 0.04 * k), y: p3.y - dy * 0.06),
                p3: p3
            )
        let r = MacProjectThreadSpec.Returning.self
        let tLand = Self.clamp(r.baseDuration * (r.lengthBase + Double(c.length) / r.lengthDivisor), r.minDuration, r.maxDuration)
        let chord = hypot(dx, dy)
        let sag = min(r.maxSag, chord * r.slack) * (1.0 + 0.08 * k)
        let midNormal = c.normal(at: 0.5)
        let dir: CGFloat = portrait ? 1.0 : (midNormal.y >= 0 ? 1.0 : -1.0)
        return MacProjectThreadFlight(
            direction: .returning,
            curve: c,
            portrait: portrait,
            index: index,
            count: count,
            landingTime: tLand,
            duration: tLand + r.after,
            sagMagnitude: sag,
            sagDirection: dir
        )
    }

    /// Evaluates the exact ribbon sample at `t` (seconds since flight start).
    func sample(at t: Double) -> MacProjectThreadSample {
        switch direction {
        case .outgoing: sampleOutgoing(at: t)
        case .returning: sampleReturning(at: t)
        }
    }

    /// Samples the full flight into fixed-topology keyframes for a single `CAShapeLayer`.
    func makeKeyframes(fps: Double = MacProjectThreadSpec.keyframeFPS) -> MacProjectThreadKeyframes {
        let steps = max(24, Int(ceil(duration * fps)))
        var paths: [CGPath] = []
        var alphas: [NSNumber] = []
        var keyTimes: [NSNumber] = []
        paths.reserveCapacity(steps + 1)
        alphas.reserveCapacity(steps + 1)
        keyTimes.reserveCapacity(steps + 1)
        for i in 0...steps {
            let frac = Double(i) / Double(steps)
            let s = sample(at: frac * duration)
            paths.append(s.path)
            alphas.append(NSNumber(value: s.alpha))
            keyTimes.append(NSNumber(value: frac))
        }
        return MacProjectThreadKeyframes(
            paths: paths,
            alphas: alphas,
            keyTimes: keyTimes,
            duration: duration,
            landingTime: landingTime
        )
    }

    private func sampleOutgoing(at t: Double) -> MacProjectThreadSample {
        let o = MacProjectThreadSpec.Outgoing.self
        if t <= 0 || t >= duration {
            let at = t <= 0 ? curve.point(at: 0) : curve.point(at: 1)
            return Self.collapsedSample(at: at, s: t <= 0 ? 0 : 1)
        }
        let head = 1.0 - pow(1.0 - Self.clamp(t / landingTime), o.headPower)
        let over = Self.clamp((t - landingTime) / o.after)
        let laggedHead = 1.0 - pow(1.0 - Self.clamp((t - o.lag) / landingTime), o.headPower)
        let tail = Self.mix(laggedHead, 1.0, Self.smooth01(over))

        let k = Double(index) - Double(count - 1) / 2.0
        let side: Double = (index % 2 == 1) ? -1.0 : 1.0
        let waveMul = portrait ? MacProjectThreadSpec.portraitWaveScale : 1.0
        let alphaMul = portrait ? MacProjectThreadSpec.portraitAlphaScale : 1.0
        let swing = Double(o.swing) * waveMul * side * exp(-o.decay * t / landingTime) * (1.0 + 0.12 * k)
        let phase = 2.2 * t / landingTime + k * 0.9
        let grow = Self.smooth01(t / o.growDuration)
        let alpha = o.peakAlpha * alphaMul * Self.smooth01(t / o.fadeInDuration) * (1.0 - Self.smooth01(over * 1.05))

        return Self.buildRibbon(
            curve: curve,
            tail: tail,
            head: head,
            alpha: alpha,
            offset: { s in
                CGFloat(swing * sin(.pi * s) * sin(2.0 * .pi * o.turns * s - phase * .pi * 0.5 + 0.6) * 2.0)
            },
            width: { q in
                o.width * CGFloat(grow * pow(q, o.profilePower))
            }
        )
    }

    private func sampleReturning(at t: Double) -> MacProjectThreadSample {
        let r = MacProjectThreadSpec.Returning.self
        if t <= 0 || t >= duration {
            let at = t <= 0 ? curve.point(at: 0) : curve.point(at: 1)
            return Self.collapsedSample(at: at, s: t <= 0 ? 0 : 1)
        }
        let u = t / landingTime
        let head = Self.cubicBezier(u, x1: 0.52, y1: 0.02, x2: 0.22, y2: 1.0)
        let tailSpan = max(1e-6, landingTime + r.after - r.hold * landingTime)
        let tail = Self.cubicBezier((t - r.hold * landingTime) / tailSpan, x1: 0.50, y1: 0.0, x2: 0.35, y2: 1.0)
        let over = Self.clamp((t - landingTime) / r.after)

        let tight = Self.smooth01((u - 0.18) / 0.62)
        let alphaMul = portrait ? MacProjectThreadSpec.portraitAlphaScale : 1.0
        let grow = Self.smooth01(t / r.growDuration)
        let alpha = r.peakAlpha * alphaMul * Self.smooth01(t / r.fadeInDuration) * (1.0 - Self.smooth01(over))

        return Self.buildRibbon(
            curve: curve,
            tail: tail,
            head: head,
            alpha: alpha,
            offset: { s in
                sagDirection * sagMagnitude * CGFloat(1.0 - tight) * CGFloat(pow(max(0.0, sin(.pi * s)), 1.15))
            },
            width: { q in
                let shape = 0.30 + 0.70 * pow(max(0.0, sin(.pi * Self.clamp(0.08 + 0.86 * q))), 0.8)
                return r.width * CGFloat(grow * shape)
            }
        )
    }

    private static func buildRibbon(
        curve: MacProjectThreadCurve,
        tail: Double,
        head: Double,
        alpha: Double,
        offset: (Double) -> CGFloat,
        width: (Double) -> CGFloat
    ) -> MacProjectThreadSample {
        let n = MacProjectThreadSpec.ribbonSegments
        guard head - tail >= 0.0008 else {
            return collapsedSample(at: curve.point(at: head), s: head)
        }
        var center = [CGPoint]()
        center.reserveCapacity(n + 1)
        for i in 0...n {
            let s = mix(tail, head, Double(i) / Double(n))
            let p = curve.point(at: s)
            let m = curve.normal(at: s)
            let o = offset(s)
            center.append(CGPoint(x: p.x + m.x * o, y: p.y + m.y * o))
        }
        var left = [CGPoint]()
        var right = [CGPoint]()
        left.reserveCapacity(n + 1)
        right.reserveCapacity(n + 1)
        for i in 0...n {
            let a = center[max(0, i - 1)]
            let b = center[min(n, i + 1)]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let l = hypot(dx, dy)
            let denom = l > 1e-6 ? l : 1.0
            let halfW = width(Double(i) / Double(n)) * 0.5
            let nx = -dy / denom * halfW
            let ny = dx / denom * halfW
            left.append(CGPoint(x: center[i].x + nx, y: center[i].y + ny))
            right.append(CGPoint(x: center[i].x - nx, y: center[i].y - ny))
        }
        let h = center[n]
        let g = center[n - 1]
        let tdx = h.x - g.x
        let tdy = h.y - g.y
        let tl = hypot(tdx, tdy)
        let tDenom = tl > 1e-6 ? tl : 1.0
        let r = width(1.0) * 0.5
        let tip = CGPoint(x: h.x + tdx / tDenom * r, y: h.y + tdy / tDenom * r)

        let path = CGMutablePath()
        var outline = [CGPoint]()
        outline.reserveCapacity(2 * (n + 1) + 1)
        path.move(to: left[0])
        outline.append(left[0])
        for i in 1...n {
            path.addLine(to: left[i])
            outline.append(left[i])
        }
        path.addLine(to: tip)
        outline.append(tip)
        for i in stride(from: n, through: 0, by: -1) {
            path.addLine(to: right[i])
            outline.append(right[i])
        }
        path.closeSubpath()
        return MacProjectThreadSample(path: path, alpha: alpha, head: head, tail: tail, centerline: center, outlinePoints: outline)
    }

    private static func collapsedSample(at point: CGPoint, s: Double) -> MacProjectThreadSample {
        let n = MacProjectThreadSpec.ribbonSegments
        let total = 2 * (n + 1) + 1
        let path = CGMutablePath()
        path.move(to: point)
        for _ in 1..<total {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return MacProjectThreadSample(path: path, alpha: 0, head: s, tail: s, centerline: [point], outlinePoints: [point])
    }

    static func clamp(_ x: Double, _ a: Double = 0.0, _ b: Double = 1.0) -> Double {
        min(b, max(a, x))
    }

    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    static func smooth01(_ t: Double) -> Double {
        let c = clamp(t)
        return c * c * (3.0 - 2.0 * c)
    }

    static func cubicBezier(_ x: Double, x1: Double, y1: Double, x2: Double, y2: Double) -> Double {
        let cx = clamp(x)
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) * 0.5
            if bezierComponent(x1, x2, mid) < cx { lo = mid } else { hi = mid }
        }
        return bezierComponent(y1, y2, (lo + hi) * 0.5)
    }

    private static func bezierComponent(_ a: Double, _ b: Double, _ t: Double) -> Double {
        let u = 1.0 - t
        return 3.0 * a * t * u * u + 3.0 * b * t * t * u + t * t * t
    }
}
