import SwiftUI

/// Visual transition applied to newly paced streaming units.
enum StreamEffect: Hashable, Sendable {
    case softEdge
    case decode
    case pixelTrail
    case blurIn
    case rise

    /// Whether the effect is measured by distance behind a continuously moving letter front
    /// rather than per-unit birth age.
    var isFrontMeasured: Bool {
        switch self {
        case .softEdge, .decode, .pixelTrail: return true
        case .blurIn, .rise: return false
        }
    }
}

/// Granularity at which buffered text releases to the screen.
enum StreamUnit: Hashable, Sendable {
    case letter
    case word
    case phrase
}

/// Named default constants for streamed AI text pacing, effects, and waiting.
enum StreamTokens {
    // Pace (section 2)
    static let defaultSpeed: Double = 110          // characters per second
    static let minRateFactor: Double = 0.4         // floor = 0.4 * speed
    static let targetLagSeconds: Double = 0.4      // stay ~0.4s behind incoming buffer
    static let rateSmoothing: Double = 5.0         // rate += (target - rate) * min(1, dt * 5)
    static let endDrainSeconds: Double = 0.3       // finish remaining buffer within ~0.3s
    static let snapBacklogLimit: Int = 2400        // huge reconnect catch-up bursts snap cleanly

    // Soft edge (section 4)
    static let softEdgeWidth: Double = 18
    static let softEdgeTint: Double = 0.85
    static let softEdgeHueSpan: Double = 140
    static let softEdgeHueCenter: Double = 300
    static let softEdgeColorMultiplier: Double = 2.4

    // Decode (section 4)
    static let decodeTail: Double = 7
    static let decodeFlickerSeconds: Double = 0.055
    static let decodeStrength: Double = 0.55
    static let decodeHueSpan: Double = 120
    static let decodeHueCenter: Double = 300

    // Pixel trail (section 4)
    static let pixelCoarseLetters: Double = 8
    static let pixelFineLetters: Double = 4
    static let pixelSizeEm: CGFloat = 0.19         // 3px at 16px text
    static let pixelLayerOpacity: Double = 0.45
    static let pixelParticlesPerLetter: Int = 2
    static let pixelParticleDuration: Double = 0.24

    // Blur in (section 4)
    static let blurInDuration: Double = 0.40
    static let blurInRadiusEm: CGFloat = 0.09      // 1.5px at 16px text
    static let blurInSharpAtFraction: Double = 0.60

    // Rise (section 4)
    static let riseDuration: Double = 0.50
    static let riseDistanceEm: CGFloat = 0.13      // 2px at 16px text
    static let riseBlurEm: CGFloat = 0.06          // 1px at 16px text

    // Reduced motion (section 5)
    static let reducedMotionFadeDuration: Double = 0.15

    // OKLCH chroma/lightness targets (section 5)
    static let lightOklchL: Double = 0.62
    static let lightOklchC: Double = 0.21
    static let darkOklchL: Double = 0.80
    static let darkOklchC: Double = 0.15

    // Wait indicator (section 1)
    static let waitSkipGraceSeconds: Double = 0.30
    static let waitFadeInSeconds: Double = 0.28
    static let waitFadeOutSeconds: Double = 0.20
    static let waitInitialScale: CGFloat = 0.9
    static let waitSheenPeriod: Double = 1.6
    static let waitAngularSpeed: Double = 2.0      // rad/s
    static let waitTrailRadians: Double = 1.6
    static let waitGuideOpacity: Double = 0.18
    static let waitRoseRadiusRatio: CGFloat = 26.0 / 64.0
    static let waitGuideWidthRatio: CGFloat = 2.4 / 64.0

    // Non-text block reveal (tables, images, embeds, rules)
    static let blockFadeDuration: Double = 0.28
}

/// Complete configuration for one streaming surface.
struct StreamStyle: Hashable, Sendable {
    var effect: StreamEffect
    var unit: StreamUnit
    var speed: Double = StreamTokens.defaultSpeed

    /// Extra letter distance the front must travel past the final character for a front-measured effect to clear.
    var clearTailLetters: Double {
        switch effect {
        case .softEdge: return StreamTokens.softEdgeWidth * StreamTokens.softEdgeColorMultiplier
        case .decode: return StreamTokens.decodeTail
        case .pixelTrail: return StreamTokens.pixelCoarseLetters + StreamTokens.pixelFineLetters + 6
        case .blurIn, .rise: return 0
        }
    }

    /// Age-based clearing speed (letters/s) used by front-measured effects so trailing text finishes settling
    /// cleanly during mid-turn pauses or translations instead of freezing half-faded.
    var coastSpeed: Double {
        switch effect {
        case .softEdge: return max(80.0, speed * 0.8)
        case .decode: return 35.0
        case .pixelTrail: return 55.0
        case .blurIn, .rise: return speed
        }
    }

    /// Time a newly born unit needs before becoming plain settled text.
    func settleDuration(reducedMotion: Bool) -> Double {
        if reducedMotion { return StreamTokens.reducedMotionFadeDuration }
        switch effect {
        case .blurIn: return StreamTokens.blurInDuration
        case .rise: return StreamTokens.riseDuration
        case .pixelTrail: return StreamTokens.pixelParticleDuration
        case .softEdge, .decode: return 0
        }
    }

    /// Everyday conversational prose: speech-paced word reveal with clean blur-in.
    static let chatProse = StreamStyle(effect: .blurIn, unit: .word, speed: StreamTokens.defaultSpeed)

    /// Code blocks and live tool output: character-by-character decode (never breaks on `.` or `,`).
    static let code = StreamStyle(effect: .decode, unit: .letter, speed: 150)

    /// Agent reasoning / thoughts: luminous soft edge by letter into muted thought ink.
    static let thought = StreamStyle(effect: .softEdge, unit: .letter, speed: 135)

    /// Short side replies (`/btw`): calm upward phrase rise.
    static let shortReply = StreamStyle(effect: .rise, unit: .phrase, speed: 160)

    /// Pixel trail preset (available for testing or data surfaces).
    static let pixel = StreamStyle(effect: .pixelTrail, unit: .letter, speed: StreamTokens.defaultSpeed)
}
