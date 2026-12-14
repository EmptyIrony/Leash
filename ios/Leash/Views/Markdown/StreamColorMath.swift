import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// sRGB / OKLab / OKLCH math, cubic-bezier ease-out, deterministic hashing, and width-matched Decode stand-ins.
enum StreamColorMath {
    struct RGB: Equatable, Sendable {
        var r: Double
        var g: Double
        var b: Double
    }

    struct OKLab: Equatable, Sendable {
        var l: Double
        var a: Double
        var b: Double
    }

    // MARK: - Ease-out: cubic-bezier(0, 0, 0.2, 1)

    /// Exact evaluation of CSS `cubic-bezier(0, 0, 0.2, 1)` via 4 Newton-Raphson steps.
    static func easeOut(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        // P0=(0,0), P1=(0,0), P2=(0.2,1), P3=(1,1)
        // x(t) = 3*(1-t)*t^2*0.2 + t^3 = 0.6*t^2 + 0.4*t^3
        // y(t) = 3*(1-t)*t^2*1.0 + t^3 = 3*t^2 - 2*t^3
        var t = pow(x, 0.45)
        for _ in 0..<5 {
            let fx = (0.6 + 0.4 * t) * t * t - x
            let dfx = (1.2 + 1.2 * t) * t
            if abs(dfx) < 1e-6 { break }
            t = min(1, max(0, t - fx / dfx))
        }
        return t * t * (3.0 - 2.0 * t)
    }

    // MARK: - sRGB <-> Linear <-> OKLab <-> OKLCH

    @inline(__always)
    private static func srgbToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func linearToSRGB(_ c: Double) -> Double {
        let clamped = min(1.0, max(0.0, c))
        return clamped <= 0.0031308 ? (12.92 * clamped) : (1.055 * pow(clamped, 1.0 / 2.4) - 0.055)
    }

    static func srgbToOKLab(_ c: RGB) -> OKLab {
        let r = srgbToLinear(c.r)
        let g = srgbToLinear(c.g)
        let b = srgbToLinear(c.b)

        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

        let l_ = cbrt(max(0, l))
        let m_ = cbrt(max(0, m))
        let s_ = cbrt(max(0, s))

        return OKLab(
            l: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    static func oklabToSRGB(_ lab: OKLab) -> RGB {
        let l_ = lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b
        let m_ = lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b
        let s_ = lab.l - 0.0894841775 * lab.a - 1.2914855480 * lab.b

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        let r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        return RGB(r: linearToSRGB(r), g: linearToSRGB(g), b: linearToSRGB(b))
    }

    static func oklchToOKLab(l: Double, c: Double, hDegrees: Double) -> OKLab {
        let rad = hDegrees * .pi / 180.0
        return OKLab(l: l, a: c * cos(rad), b: c * sin(rad))
    }

    static func oklchColor(l: Double, c: Double, hDegrees: Double, opacity: Double = 1.0) -> Color {
        let rgb = oklabToSRGB(oklchToOKLab(l: l, c: c, hDegrees: hDegrees))
        return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: opacity)
    }

    /// Mixes `base` toward `oklch(l, c, hDegrees)` in OKLab space by `amount` in `[0, 1]`.
    static func mixInOKLab(base: RGB, oklchL: Double, oklchC: Double, hDegrees: Double, amount: Double, opacity: Double = 1.0) -> Color {
        let k = min(1.0, max(0.0, amount))
        let lab0 = srgbToOKLab(base)
        let lab1 = oklchToOKLab(l: oklchL, c: oklchC, hDegrees: hDegrees)
        let mixed = OKLab(
            l: lab0.l + (lab1.l - lab0.l) * k,
            a: lab0.a + (lab1.a - lab0.a) * k,
            b: lab0.b + (lab1.b - lab0.b) * k
        )
        let rgb = oklabToSRGB(mixed)
        return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: opacity)
    }

    /// Resolves a dynamic SwiftUI `Color` to concrete sRGB components for the active light/dark scheme.
    static func resolveRGB(_ color: Color, isDark: Bool) -> RGB {
        #if os(iOS)
        let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolved = UIColor(color).resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return RGB(r: Double(r), g: Double(g), b: Double(b))
        }
        return isDark ? RGB(r: 0.95, g: 0.95, b: 0.97) : RGB(r: 0.08, g: 0.08, b: 0.08)
        #else
        var result = isDark ? RGB(r: 0.95, g: 0.95, b: 0.97) : RGB(r: 0.08, g: 0.08, b: 0.08)
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        appearance?.performAsCurrentDrawingAppearance {
            if let srgb = NSColor(color).usingColorSpace(.sRGB) {
                result = RGB(r: Double(srgb.redComponent), g: Double(srgb.greenComponent), b: Double(srgb.blueComponent))
            }
        }
        return result
        #endif
    }

    // MARK: - Deterministic Hash & Decode Stand-Ins

    /// Fast, deterministic SplitMix64-style hash of `(position, tick)`.
    static func hash(position: Int, tick: Int) -> UInt64 {
        var z = UInt64(bitPattern: Int64(position &* 0x9E37_79B9) ^ Int64(tick &* 0x517C_C1B7))
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private static let wideAlphabet: [Character] = Array("acenorsuvxz0235689=+*")
    private static let narrowAlphabet: [Character] = Array("il1!:;|.")
    private static let narrowSet: Set<Character> = Set("ijlftrI1!.,;:'\"|()[]-")
    private static let cjkAlphabet: [Character] = Array("的一是不了人我在有他这为之大来以个中上们到说国和地也子时道出而要于就下得可你年生自会那后能对着事其里所去行过家十用发天如然作方成者多日都三小军二无同么经法当起与好看学进种将还分此心前面又定见只主没公从")

    /// True if `ch` is a CJK ideograph, Kana, Hangul, or fullwidth glyph.
    static func isCJK(_ ch: Character) -> Bool {
        guard let v = ch.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFF00...0xFFEF).contains(v)
    }

    /// Picks a width-matched Decode stand-in glyph so neighbours never crowd or shift.
    static func decodeStandIn(for ch: Character, position: Int, tick: Int) -> Character? {
        if ch.isWhitespace || ch.isNewline { return nil }
        let h = hash(position: position, tick: tick)
        if isCJK(ch) {
            return cjkAlphabet[Int(h % UInt64(cjkAlphabet.count))]
        }
        if narrowSet.contains(ch) {
            return narrowAlphabet[Int(h % UInt64(narrowAlphabet.count))]
        }
        return wideAlphabet[Int(h % UInt64(wideAlphabet.count))]
    }
}
