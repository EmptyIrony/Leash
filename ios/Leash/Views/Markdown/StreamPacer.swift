import Foundation
import Observation
import QuartzCore

/// Backlog-smoothed, unit-gated streaming pacer shared by Markdown blocks, thoughts, and tool outputs.
/// Tracks per-unit birth times keyed by character offset so re-renders never restart settled units.
@Observable
@MainActor
final class StreamPacer {
    /// Drawn character count released to the screen (always aligned to whole unit boundaries).
    private(set) var shownCount: Int = 0
    /// Continuous letter-front position for front-measured effects (`softEdge`, `decode`, `pixelTrail`).
    private(set) var front: Double = 0
    /// Current animation frame timestamp (`CACurrentMediaTime()`).
    private(set) var frameTime: CFTimeInterval = 0
    /// True once streaming has ended and all released units / tails have fully settled.
    private(set) var isSettled: Bool = true
    /// Current text length laid out safely (whole words/units so lines never rewrap mid-word).
    private(set) var layoutCount: Int = 0

    @ObservationIgnored private(set) var style: StreamStyle
    @ObservationIgnored private var clearTailOverride: Double?
    @ObservationIgnored private var settleDurationOverride: Double?
    @ObservationIgnored private var hasDecodeSegments: Bool = false
    @ObservationIgnored private(set) var isStreaming: Bool = false
    @ObservationIgnored private var reducedMotion: Bool = false
    @ObservationIgnored private var totalChars: Int = 0
    @ObservationIgnored private var units: [StreamUnitSpan] = []
    @ObservationIgnored private var releasedUnitCount: Int = 0
    @ObservationIgnored private var rate: Double
    @ObservationIgnored private var birthTimes: [Int: CFTimeInterval] = [:]
    @ObservationIgnored private var clockToken: UUID?
    @ObservationIgnored private var endDrainRate: Double?

    init(style: StreamStyle, secondaryStyle: StreamStyle? = nil) {
        self.style = style
        self.rate = style.speed * StreamTokens.minRateFactor
        if let sec = secondaryStyle {
            self.clearTailOverride = max(style.clearTailLetters, sec.clearTailLetters)
            self.settleDurationOverride = max(style.settleDuration(reducedMotion: false), sec.settleDuration(reducedMotion: false))
            self.hasDecodeSegments = (style.effect == .decode || sec.effect == .decode)
        } else {
            self.hasDecodeSegments = (style.effect == .decode)
        }
    }

    private var activeClearTail: Double {
        reducedMotion ? 0 : (clearTailOverride ?? style.clearTailLetters)
    }

    private var activeSettleDuration: Double {
        if reducedMotion { return StreamTokens.reducedMotionFadeDuration }
        return settleDurationOverride ?? style.settleDuration(reducedMotion: false)
    }

    /// Returns per-character birth timestamps for `[start, start + count)` (`-1` if not yet released).
    func blockBirthTimes(start: Int, count: Int) -> [CFTimeInterval] {
        guard count > 0 else { return [] }
        var result = [CFTimeInterval](repeating: -1, count: count)
        let end = min(start + count, shownCount)
        guard end > start else { return result }
        let limit = min(releasedUnitCount, units.count)
        guard limit > 0 else { return result }
        var lo = 0
        var hi = limit - 1
        var firstIdx = limit
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if units[mid].end > start {
                firstIdx = mid
                hi = mid - 1
            } else {
                lo = mid + 1
            }
        }
        var idx = firstIdx
        while idx < limit {
            let u = units[idx]
            if u.start >= end { break }
            if let born = birthTimes[u.start] {
                let fillStart = max(start, u.start) - start
                let fillEnd = min(end, u.end) - start
                if fillStart < fillEnd {
                    for k in fillStart..<fillEnd {
                        result[k] = born
                    }
                }
            }
            idx += 1
        }
        return result
    }

    /// True when every character in `[start, start + count)` has been released and finished animating under `effect`.
    func isRangeSettled(start: Int, count: Int, effect: StreamEffect, now: CFTimeInterval) -> Bool {
        let end = start + count
        guard count > 0 else { return shownCount >= start }
        guard shownCount >= end else { return false }
        guard let lastBorn = birthTime(forCharOffset: end - 1) else { return false }
        let age = max(0, now - lastBorn)
        if reducedMotion {
            return age >= StreamTokens.reducedMotionFadeDuration
        }
        let coast = coastSpeed(for: effect)
        let effectiveDist = max(front - Double(end - 1), age * coast)
        switch effect {
        case .softEdge:
            return effectiveDist >= StreamTokens.softEdgeWidth * StreamTokens.softEdgeColorMultiplier
        case .decode:
            return effectiveDist >= StreamTokens.decodeTail
        case .pixelTrail:
            return effectiveDist >= (StreamTokens.pixelCoarseLetters + StreamTokens.pixelFineLetters)
                && age >= StreamTokens.pixelParticleDuration
        case .blurIn:
            return age >= StreamTokens.blurInDuration
        case .rise:
            return age >= StreamTokens.riseDuration
        }
    }

    private func coastSpeed(for effect: StreamEffect) -> Double {
        switch effect {
        case .softEdge: return max(80.0, style.speed * 0.8)
        case .decode: return 35.0
        case .pixelTrail: return 55.0
        case .blurIn, .rise: return style.speed
        }
    }

    /// Looks up the birth timestamp of the unit containing `charOffset` (or nil if not yet released).
    func birthTime(forCharOffset offset: Int) -> CFTimeInterval? {
        guard offset < shownCount else { return nil }
        if let direct = birthTimes[offset] { return direct }
        var lo = 0
        var hi = min(releasedUnitCount, units.count) - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let u = units[mid]
            if offset < u.start {
                hi = mid - 1
            } else if offset >= u.end {
                lo = mid + 1
            } else {
                return birthTimes[u.start]
            }
        }
        return nil
    }

    // MARK: - Single-string convenience

    func seedSettled(text: String, streaming: Bool, reducedMotion: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        seedSettled(segments: [StreamSegmentInput(text: text, unit: style.unit)], streaming: streaming, reducedMotion: reducedMotion, now: now)
    }

    func startEntrance(text: String, reducedMotion: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        startEntrance(segments: [StreamSegmentInput(text: text, unit: style.unit)], reducedMotion: reducedMotion, now: now)
    }

    func update(text: String, streaming: Bool, reducedMotion: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        update(segments: [StreamSegmentInput(text: text, unit: style.unit)], streaming: streaming, reducedMotion: reducedMotion, now: now)
    }

    // MARK: - Multi-segment core

    /// Seeds the pacer immediately without animating any already-present text (history / scroll-back).
    func seedSettled(segments: [StreamSegmentInput], streaming: Bool, reducedMotion: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        self.reducedMotion = reducedMotion
        self.isStreaming = streaming
        self.frameTime = now
        let tokenized = StreamUnitTokenizer.tokenize(segments: segments, streaming: streaming)
        self.units = tokenized.spans
        self.totalChars = tokenized.totalChars
        let completeCount = completeUnitPrefixCount()
        let endChars = completeCount > 0 ? units[completeCount - 1].end : 0
        self.releasedUnitCount = completeCount
        self.shownCount = endChars
        self.layoutCount = max(endChars, totalChars)
        self.front = Double(endChars) + (streaming ? 0 : activeClearTail)
        self.rate = style.speed * StreamTokens.minRateFactor
        self.endDrainRate = nil
        let past = now - 10.0
        self.birthTimes.removeAll(keepingCapacity: true)
        for idx in 0..<completeCount {
            self.birthTimes[units[idx].start] = past
        }
        self.isSettled = !streaming
        if streaming {
            ensureClockRunning()
        } else {
            stopClock()
        }
    }

    /// Starts a fresh animated entrance from 0 for already-complete short text (e.g., `/btw` side reply).
    func startEntrance(segments: [StreamSegmentInput], reducedMotion: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        self.reducedMotion = reducedMotion
        self.isStreaming = false
        self.frameTime = now
        let tokenized = StreamUnitTokenizer.tokenize(segments: segments, streaming: false)
        self.units = tokenized.spans
        self.totalChars = tokenized.totalChars
        self.releasedUnitCount = 0
        self.shownCount = 0
        self.layoutCount = totalChars
        self.front = 0
        self.rate = style.speed
        self.endDrainRate = max(style.speed, Double(totalChars) / 0.65)
        self.birthTimes.removeAll(keepingCapacity: true)
        self.isSettled = totalChars == 0
        if totalChars > 0 {
            ensureClockRunning()
        } else {
            stopClock()
        }
    }

    /// Updates buffered source segments as chunks arrive or when the stream finishes.
    func update(segments: [StreamSegmentInput], streaming: Bool, reducedMotion: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        self.reducedMotion = reducedMotion
        let wasStreaming = self.isStreaming
        self.isStreaming = streaming
        self.frameTime = now
        let tokenized = StreamUnitTokenizer.tokenize(segments: segments, streaming: streaming)
        self.units = tokenized.spans
        let newTotal = tokenized.totalChars

        if newTotal < totalChars {
            shownCount = min(shownCount, newTotal)
            front = min(front, Double(newTotal))
            releasedUnitCount = units.prefix(while: { $0.end <= shownCount }).count
            birthTimes = birthTimes.filter { $0.key < newTotal }
        }
        totalChars = newTotal

        let releasableChars = releasableCharCount()
        if releasableChars - shownCount > StreamTokens.snapBacklogLimit {
            seedSettled(segments: segments, streaming: streaming, reducedMotion: reducedMotion, now: now)
            return
        }

        if wasStreaming && !streaming {
            let targetEnd = Double(totalChars) + activeClearTail
            let remaining = max(0, targetEnd - front)
            endDrainRate = max(rate, remaining / StreamTokens.endDrainSeconds)
        } else if streaming {
            endDrainRate = nil
        }

        layoutCount = totalChars

        if needsMoreFrames(now: now) {
            isSettled = false
            ensureClockRunning()
        } else {
            if !streaming {
                isSettled = true
            }
            stopClock()
        }
    }

    /// Advances pacing by one animation frame. Exposed for deterministic unit testing.
    func step(now: CFTimeInterval, dt: Double) {
        frameTime = now
        let releasableCount = completeUnitPrefixCount()
        let releasableChars = releasableCount > 0 ? units[releasableCount - 1].end : 0
        let clearTail = activeClearTail

        if isStreaming {
            let backlog = max(0, Double(releasableChars) - front)
            let target = max(StreamTokens.minRateFactor * style.speed, backlog / StreamTokens.targetLagSeconds)
            rate += (target - rate) * min(1.0, dt * StreamTokens.rateSmoothing)
            if backlog > 0 {
                front = min(Double(releasableChars), front + rate * dt)
            }
        } else {
            let targetEnd = Double(totalChars) + clearTail
            let remaining = max(0, targetEnd - front)
            if remaining > 0 {
                let drain = endDrainRate ?? max(rate, remaining / StreamTokens.endDrainSeconds)
                endDrainRate = drain
                rate = drain
                front = min(targetEnd, front + drain * dt)
            }
        }

        var newlyReleased = releasedUnitCount
        while newlyReleased < releasableCount {
            let u = units[newlyReleased]
            let threshold = Double(u.start) + 0.001
            if front >= threshold || (!isStreaming && front >= Double(totalChars)) {
                if birthTimes[u.start] == nil {
                    birthTimes[u.start] = now
                }
                newlyReleased += 1
            } else {
                break
            }
        }

        if newlyReleased != releasedUnitCount {
            releasedUnitCount = newlyReleased
            shownCount = newlyReleased > 0 ? units[newlyReleased - 1].end : 0
            layoutCount = totalChars
        }

        if !needsMoreFrames(now: now) {
            if !isStreaming {
                shownCount = totalChars
                layoutCount = totalChars
                front = Double(totalChars) + clearTail
                isSettled = true
            }
            stopClock()
        }
    }

    func stop() {
        stopClock()
    }

    private func completeUnitPrefixCount() -> Int {
        var count = units.count
        while count > 0 && !units[count - 1].isComplete {
            count -= 1
        }
        return count
    }

    private func releasableCharCount() -> Int {
        let c = completeUnitPrefixCount()
        return c > 0 ? units[c - 1].end : 0
    }

    private func needsMoreFrames(now: CFTimeInterval) -> Bool {
        if isStreaming {
            let releasableChars = releasableCharCount()
            if shownCount < releasableChars || front < Double(releasableChars) - 0.01 { return true }
            if hasUnsettledFrontTail(now: now) { return true }
            return hasUnsettledBirths(now: now)
        }
        if shownCount < totalChars { return true }
        if hasUnsettledFrontTail(now: now) { return true }
        let targetEnd = Double(totalChars) + activeClearTail
        if front < targetEnd - 0.01 && hasUnsettledFrontTail(now: now) { return true }
        return hasUnsettledBirths(now: now)
    }

    /// True if the last released character still has an active front-measured tail (Soft edge, Decode, Pixel trail).
    private func hasUnsettledFrontTail(now: CFTimeInterval) -> Bool {
        let clearTail = activeClearTail
        guard clearTail > 0, !reducedMotion, shownCount > 0 else { return false }
        let lastOffset = shownCount - 1
        guard let born = birthTime(forCharOffset: lastOffset) else { return true }
        let minCoast = hasDecodeSegments ? 35.0 : coastSpeed(for: style.effect)
        let effectiveDist = max(front - Double(lastOffset), max(0, now - born) * minCoast)
        return effectiveDist < clearTail
    }

    private func hasUnsettledBirths(now: CFTimeInterval) -> Bool {
        let dur = activeSettleDuration
        guard dur > 0, releasedUnitCount > 0 else { return false }
        let lastStart = units[min(releasedUnitCount, units.count) - 1].start
        guard let born = birthTimes[lastStart] else { return false }
        return (now - born) < dur
    }

    private func ensureClockRunning() {
        guard clockToken == nil else { return }
        clockToken = StreamFrameClock.shared.addObserver { [weak self] now, dt in
            self?.step(now: now, dt: dt)
        }
    }

    private func stopClock() {
        if let token = clockToken {
            StreamFrameClock.shared.removeObserver(token)
            clockToken = nil
        }
    }
}
