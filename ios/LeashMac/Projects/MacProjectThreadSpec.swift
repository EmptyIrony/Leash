import CoreGraphics
import Foundation
import SwiftUI

// =============================================================================
// Variant A ("微风") Thread Motion Spec — Single Source of Truth
// Ported directly from .claude/worktrees/_thread-motion/mock/thread.js & scene.js
// =============================================================================
//
// Coordinates: top-left origin (flipped Y, +Y downward), points, seconds.
//
// 1. Outgoing (coordinator -> new task row icon):
//    - Duration: T_base = 0.72 s, T = clamp(0.72 * (0.72 + len / 2600), 0.55, 0.75)
//    - Head: head(u) = 1 - (1 - clamp(u))^1.8, u = t / T
//    - Tail: lag = 0.12 s, after = 0.20 s (end = T + 0.20 s)
//      over = clamp((t - T) / 0.20), tail = mix(head((t - 0.12) / T), 1, smooth01(over))
//    - Width: w = 1.35 pt, grow = smooth01(t / 0.09), profile(q) = q^1.05 (q = 0 tail..1 head)
//    - Opacity: peak = 0.46 (* 0.95 portrait = 0.437), alpha = peak * smooth01(t / 0.07) * (1 - smooth01(over * 1.05))
//    - Wave: swing = 6 pt (* 0.8 portrait), turns = 0.9, decay = 3.2
//      side = (index % 2 == 1 ? -1 : 1), k = index - (count - 1) / 2
//      amp = swing * side * exp(-3.2 * t / T) * (1 + 0.12 * k), ph = 2.2 * t / T + k * 0.9
//      off(s) = amp * sin(pi * s) * sin(2 * pi * 0.9 * s - ph * pi * 0.5 + 0.6) * 2
//    - Control points (dx = p3.x - p0.x, dy = p3.y - p0.y):
//      Landscape: P1 = (p0.x + dx * (0.94 - 0.05 * k), p0.y), P2 = (p3.x - dx * (0.30 + 0.05 * k), p3.y)
//      Portrait:  P1 = (p0.x + k * 26, p0.y + dy * 0.46),      P2 = (p3.x - 118 - k * 14, p3.y - dy * 0.13)
//    - Multi-task stagger: 0.09 s (90 ms).
//
// 2. Return (task row icon -> 「任务动态」 card landing edge):
//    - Duration: T_base = 0.62 s, T = clamp(0.62 * (0.78 + len / 2400), 0.55, 0.75)
//    - Head: pull = bezier(0.52, 0.02, 0.22, 1.0)
//    - Tail: let_go = bezier(0.50, 0.0, 0.35, 1.0), hold = 0.29, after = 0.16 (end = T + 0.16 s)
//      tail = let_go((t - 0.29 * T) / (T + 0.16 - 0.29 * T)), over = clamp((t - T) / 0.16)
//    - Width: w = 1.25 pt, width(q) = 1.25 * smooth01(t / 0.09) * (0.30 + 0.70 * sin(pi * clamp(0.08 + 0.86 * q))^0.8)
//    - Opacity: peak = 0.42 (* 0.95 portrait = 0.399), alpha = peak * smooth01(t / 0.08) * (1 - smooth01(over))
//    - Sag: slack = 0.16, twang = 0, sag = min(92, chord * 0.16), dir = portrait ? 1 : (normal(0.5).y >= 0 ? 1 : -1)
//      tight = smooth01((u - 0.18) / 0.62), off(s) = dir * sag * (1 - tight) * sin(pi * s)^1.15
//    - Control points:
//      Landscape: P1 = (p0.x + dx * (0.45 - 0.04 * k), p0.y + dy * 0.06), P2 = (p3.x - dx * (0.45 + 0.04 * k), p3.y - dy * 0.06)
//      Portrait:  P1 = (p0.x - 150 - k * 16, p0.y + dy * 0.10),           P2 = (p3.x - 6 + k * 14, p3.y - dy * 0.52)
//    - Row icon tug at hold * T: -2.2 pt horizontal give over 0.24 s.
//
// 3. Row & Card Entrances + Limits:
//    - Row gap opens 0.22 s before landing (smooth 0.36 s) so target stands still on arrival.
//    - Row icon spring: scale 0.35 -> 1.0 (0.42 s, bounce 0.06), opacity 0 -> 1 in 0.10 s.
//    - Row text lines: slide -9 pt -> 0, opacity 0 -> 1 in 0.20 s, delay 0.04 + 0.035 * line.
//    - Return card: radial open from landing edge (0.50 s, bounce 0.021), scale 0.975 -> 1.0 (0.42 s, bounce 0.042).
//    - Reduce Motion: no flight; 0.22 s fades + subtle tint/wash at both ends.
//    - Hard waiting limit: 1.0 s; ribbon uses 44 segments (91 fixed vertices per keyframe); no glow, no particles, no overshoot.
// =============================================================================

enum MacProjectThreadSpec {
    enum Outgoing {
        static let baseDuration: Double = 0.72
        static let minDuration: Double = 0.55
        static let maxDuration: Double = 0.75
        static let lengthBase: Double = 0.72
        static let lengthDivisor: Double = 2600.0
        static let headPower: Double = 1.8
        static let lag: Double = 0.12
        static let width: CGFloat = 1.35
        static let peakAlpha: Double = 0.46
        static let swing: CGFloat = 6.0
        static let turns: Double = 0.9
        static let decay: Double = 3.2
        static let after: Double = 0.20
        static let profilePower: Double = 1.05
        static let growDuration: Double = 0.09
        static let fadeInDuration: Double = 0.07
        static let stagger: Double = 0.09
    }

    enum Returning {
        static let baseDuration: Double = 0.62
        static let minDuration: Double = 0.55
        static let maxDuration: Double = 0.75
        static let lengthBase: Double = 0.78
        static let lengthDivisor: Double = 2400.0
        static let width: CGFloat = 1.25
        static let peakAlpha: Double = 0.42
        static let slack: CGFloat = 0.16
        static let maxSag: CGFloat = 92.0
        static let hold: Double = 0.29
        static let after: Double = 0.16
        static let growDuration: Double = 0.09
        static let fadeInDuration: Double = 0.08
        static let stagger: Double = 0.09
        static let tugOffset: CGFloat = -2.2
        static let tugDuration: Double = 0.24
    }

    enum Entrance {
        static let rowSpringDuration: Double = 0.42
        static let rowSpringBounce: Double = 0.06
        static let iconStartScale: CGFloat = 0.35
        static let iconFadeDuration: Double = 0.10
        static let textSlideX: CGFloat = -9.0
        static let textFadeDuration: Double = 0.20
        static let textBaseDelay: Double = 0.04
        static let textLineStagger: Double = 0.035
        static let gapEarly: Double = 0.22
        static let gapRoomDuration: Double = 0.36
        static let cardClipDuration: Double = 0.50
        static let cardClipBounce: Double = 0.021
        static let cardScaleFrom: CGFloat = 0.975
        static let cardScaleBounce: Double = 0.042
        static let cardFadeDuration: Double = 0.12
        static let reduceMotionFade: Double = 0.22
        static let hardTimeout: Double = 1.0
        static let anchorWaitLimit: Double = 0.14
    }

    static let portraitWaveScale: Double = 0.8
    /// Slightly gentler reduction than 0.8 for Variant A's hair-thin ribbon so portrait threads match mock B-portrait
    /// readability behind chat text (~0.44 out / ~0.40 back) without becoming loud.
    static let portraitAlphaScale: Double = 0.95
    static let ribbonSegments: Int = 44
    static let arcSamples: Int = 240
    static let keyframeFPS: Double = 60.0

    /// Return thread colour: the task agent's theme colour normally; failed or waiting tasks use their status colour.
    static func returnColor(event: ProjectEvent, task: ProjectTask?) -> Color {
        if event.status == .waitingOnYou || event.reason == .failed || event.reason == .agentDown {
            return ProjectStatusStyle(event.status, reason: event.reason).color
        }
        if let task {
            return AgentAura.color(for: task.agent)
        }
        return ProjectStatusStyle(event.status, reason: event.reason).color
    }

    /// Outgoing thread colour: the dispatched task agent's theme colour.
    static func outgoingColor(agent: String) -> Color {
        AgentAura.color(for: agent)
    }

    /// Target anchor offset from task icon center (matches scene.js `left(p)`).
    static func iconEdge(fromCenter p: CGPoint, portrait: Bool) -> CGPoint {
        portrait ? CGPoint(x: p.x - 10, y: p.y + 4) : CGPoint(x: p.x - 10, y: p.y)
    }

    /// Outgoing origin from live capsule rect (matches scene.js `pill`).
    static func capsuleOrigin(from rect: CGRect, portrait: Bool) -> CGPoint {
        portrait ? CGPoint(x: rect.midX, y: rect.minY - 1) : CGPoint(x: rect.maxX + 1, y: rect.midY)
    }
}

/// Pure cubic Bézier parameterized by arc length with unit normals.
struct MacProjectThreadCurve: Sendable {
    let p0: CGPoint
    let p1: CGPoint
    let p2: CGPoint
    let p3: CGPoint
    let length: CGFloat
    private let arcTable: [CGFloat]

    init(p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint) {
        self.p0 = p0
        self.p1 = p1
        self.p2 = p2
        self.p3 = p3
        let n = MacProjectThreadSpec.arcSamples
        var table = [CGFloat](repeating: 0, count: n + 1)
        var prev = Self.eval(p0: p0, p1: p1, p2: p2, p3: p3, t: 0)
        for i in 1...n {
            let cur = Self.eval(p0: p0, p1: p1, p2: p2, p3: p3, t: CGFloat(i) / CGFloat(n))
            table[i] = table[i - 1] + hypot(cur.x - prev.x, cur.y - prev.y)
            prev = cur
        }
        self.arcTable = table
        self.length = table[n]
    }

    func point(at s: Double) -> CGPoint {
        let clamped = min(1.0, max(0.0, s))
        let n = arcTable.count - 1
        let want = CGFloat(clamped) * length
        var lo = 0
        var hi = n
        while hi - lo > 1 {
            let mid = (lo + hi) >> 1
            if arcTable[mid] < want { lo = mid } else { hi = mid }
        }
        let span = max(CGFloat(1e-6), arcTable[hi] - arcTable[lo])
        let t = (CGFloat(lo) + (want - arcTable[lo]) / span) / CGFloat(n)
        return Self.eval(p0: p0, p1: p1, p2: p2, p3: p3, t: t)
    }

    func normal(at s: Double) -> CGPoint {
        let a = point(at: max(0.0, s - 0.004))
        let b = point(at: min(1.0, s + 0.004))
        let dx = b.x - a.x
        let dy = b.y - a.y
        let l = hypot(dx, dy)
        let denom = l > 1e-6 ? l : 1.0
        return CGPoint(x: -dy / denom, y: dx / denom)
    }

    private static func eval(p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint, t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u
        let b = 3 * u * u * t
        let c = 3 * u * t * t
        let d = t * t * t
        return CGPoint(
            x: a * p0.x + b * p1.x + c * p2.x + d * p3.x,
            y: a * p0.y + b * p1.y + c * p2.y + d * p3.y
        )
    }
}
