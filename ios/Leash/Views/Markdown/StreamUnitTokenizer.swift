import Foundation

/// One atomic reveal unit spanning character indices `[start, end)` in the rendered text.
struct StreamUnitSpan: Equatable, Sendable {
    let start: Int
    let end: Int
    /// False for the trailing unit while streaming when its closing boundary (space or phrase punctuation) has not arrived yet.
    let isComplete: Bool

    var length: Int { end - start }
}

/// Input segment allowing mixed unit granularities within one paced document (e.g. words for prose, letters for code).
struct StreamSegmentInput: Equatable, Sendable {
    let text: String
    let unit: StreamUnit
}

/// Splits drawn text into whole reveal units (`letter`, `word`, or `phrase`), handling CJK and closing punctuation.
enum StreamUnitTokenizer {
    private static let closingPunctuation: Set<Character> = Set(
        ".,;:!?)]}\"'\u{3001}\u{3002}\u{FF0C}\u{FF0E}\u{FF1B}\u{FF1A}\u{FF01}\u{FF1F}\u{3009}\u{300B}\u{300D}\u{300F}\u{3011}\u{FF09}\u{201D}\u{2019}\u{2026}"
    )
    private static let phraseDelimiters: Set<Character> = Set(
        ",.;:!?\u{FF0C}\u{3002}\u{FF1B}\u{FF1A}\u{FF01}\u{FF1F}\u{3001}"
    )

    static func tokenize(_ text: String, unit: StreamUnit, streaming: Bool) -> [StreamUnitSpan] {
        let chars = Array(text)
        guard !chars.isEmpty else { return [] }
        switch unit {
        case .letter:
            return (0..<chars.count).map { StreamUnitSpan(start: $0, end: $0 + 1, isComplete: true) }
        case .word:
            return tokenizeWords(chars, streaming: streaming)
        case .phrase:
            return tokenizePhrases(chars, streaming: streaming)
        }
    }

    /// Tokenizes multiple contiguous blocks (only the final block may still be open while streaming).
    static func tokenize(segments: [StreamSegmentInput], streaming: Bool) -> (spans: [StreamUnitSpan], totalChars: Int) {
        var all: [StreamUnitSpan] = []
        var offset = 0
        for (idx, seg) in segments.enumerated() {
            let isTail = streaming && idx == segments.count - 1
            let local = tokenize(seg.text, unit: seg.unit, streaming: isTail)
            all.reserveCapacity(all.count + local.count)
            for span in local {
                all.append(StreamUnitSpan(start: offset + span.start, end: offset + span.end, isComplete: span.isComplete))
            }
            offset += seg.text.count
        }
        return (all, offset)
    }

    private static func tokenizeWords(_ chars: [Character], streaming: Bool) -> [StreamUnitSpan] {
        var out: [StreamUnitSpan] = []
        let n = chars.count
        var i = 0
        while i < n {
            let start = i
            let ch = chars[i]
            if ch.isNewline {
                i += 1
                out.append(StreamUnitSpan(start: start, end: i, isComplete: true))
                continue
            }
            if ch.isWhitespace {
                while i < n && chars[i].isWhitespace && !chars[i].isNewline { i += 1 }
                out.append(StreamUnitSpan(start: start, end: i, isComplete: true))
                continue
            }
            if StreamColorMath.isCJK(ch) {
                i += 1
                // Keep closing punctuation attached to the CJK character before it.
                while i < n && closingPunctuation.contains(chars[i]) { i += 1 }
                while i < n && chars[i].isWhitespace && !chars[i].isNewline { i += 1 }
                out.append(StreamUnitSpan(start: start, end: i, isComplete: true))
                continue
            }
            // Non-CJK word: consume until whitespace, newline, or CJK.
            while i < n && !chars[i].isWhitespace && !chars[i].isNewline && !StreamColorMath.isCJK(chars[i]) {
                i += 1
            }
            let endedBySpaceOrBreak: Bool
            if i < n {
                if chars[i].isWhitespace && !chars[i].isNewline {
                    while i < n && chars[i].isWhitespace && !chars[i].isNewline { i += 1 }
                    endedBySpaceOrBreak = true
                } else {
                    endedBySpaceOrBreak = true
                }
            } else {
                endedBySpaceOrBreak = !streaming || (i > start && closingPunctuation.contains(chars[i - 1]))
            }
            out.append(StreamUnitSpan(start: start, end: i, isComplete: endedBySpaceOrBreak))
        }
        return out
    }

    private static func tokenizePhrases(_ chars: [Character], streaming: Bool) -> [StreamUnitSpan] {
        var out: [StreamUnitSpan] = []
        let n = chars.count
        var i = 0
        while i < n {
            let start = i
            var closed = false
            while i < n {
                let ch = chars[i]
                i += 1
                if ch.isNewline {
                    closed = true
                    break
                }
                if phraseDelimiters.contains(ch) {
                    // Absorb trailing closing quotes/brackets and spaces into the same phrase.
                    while i < n && (closingPunctuation.contains(chars[i]) || (chars[i].isWhitespace && !chars[i].isNewline)) {
                        i += 1
                    }
                    closed = true
                    break
                }
            }
            out.append(StreamUnitSpan(start: start, end: i, isComplete: closed || !streaming))
        }
        return out
    }
}
