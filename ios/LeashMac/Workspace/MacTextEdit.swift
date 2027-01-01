import Foundation

/// Replaces exact pieces of a file, byte for byte.
enum MacTextEdit {
    /// Where `old` is in `text`, without overlaps. Read shows the lines of a CRLF file without their "\r", so an edit written
    /// from that has plain line breaks: when `old` is not there as it is written, those match "\r\n" as well.
    static func places(of old: [UInt8], in text: [UInt8]) -> [Range<Int>] {
        let exact = places(of: old, in: text, anyNewline: false)
        guard exact.isEmpty, old.contains(10), hasCRLF(text) else { return exact }
        return places(of: withoutCR(old), in: text, anyNewline: true)
    }

    /// `new` at each of the places, with the line ends the file has.
    static func replace(_ places: [Range<Int>], in text: [UInt8], with new: [UInt8]) -> [UInt8] {
        let new = hasCRLF(text) ? withoutCR(new).flatMap { $0 == 10 ? [13, 10] : [$0] } : new
        var out: [UInt8] = []
        out.reserveCapacity(text.count + places.count * new.count)
        var from = 0
        for place in places {
            out += text[from..<place.lowerBound]
            out += new
            from = place.upperBound
        }
        return out + text[from...]
    }

    static func hasCRLF(_ text: [UInt8]) -> Bool { zip(text, text.dropFirst()).contains { $0 == 13 && $1 == 10 } }

    /// "\r\n" as "\n".
    static func withoutCR(_ text: [UInt8]) -> [UInt8] {
        text.indices.filter { text[$0] != 13 || $0 + 1 == text.count || text[$0 + 1] != 10 }.map { text[$0] }
    }

    private static func places(of piece: [UInt8], in text: [UInt8], anyNewline: Bool) -> [Range<Int>] {
        guard !piece.isEmpty else { return [] }
        return text.withUnsafeBufferPointer { text in
            piece.withUnsafeBufferPointer { piece in
                /// Where a match that starts at `start` ends.
                func end(from start: Int) -> Int? {
                    var at = start
                    for byte in piece {
                        if anyNewline, byte == 10, at + 1 < text.count, text[at] == 13, text[at + 1] == 10 { at += 2; continue }
                        guard at < text.count, text[at] == byte else { return nil }
                        at += 1
                    }
                    return at
                }
                var found: [Range<Int>] = []
                var i = 0
                while i < text.count {
                    if let stop = end(from: i) {
                        found.append(i..<stop)
                        i = stop
                    } else {
                        i += 1
                    }
                }
                return found
            }
        }
    }
}
