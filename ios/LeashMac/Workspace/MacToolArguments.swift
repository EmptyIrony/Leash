import Foundation

/// The arguments of a tool call, with the checks and messages of the Rust workspace.
struct MacToolArguments {
    private let raw: [String: Any]

    init(_ raw: [String: Any]) { self.raw = raw.filter { !($0.value is NSNull) } }

    func string(_ key: String) throws -> String {
        guard let value = raw[key] as? String else { throw MacWorkspaceError("missing or invalid string argument '\(key)'") }
        return value
    }

    func nonEmpty(_ key: String) throws -> String {
        let value = try string(key)
        guard !value.isEmpty else { throw MacWorkspaceError("argument '\(key)' must not be empty") }
        return value
    }

    func optionalNonEmpty(_ key: String) throws -> String? {
        guard let value = raw[key] else { return nil }
        guard let text = value as? String else { throw MacWorkspaceError("argument '\(key)' must be a string") }
        guard !text.isEmpty else { throw MacWorkspaceError("argument '\(key)' must not be empty") }
        return text
    }

    func optionalPath(_ key: String) throws -> String { try optionalNonEmpty(key) ?? "." }

    func flag(_ key: String) -> Bool { raw[key] as? Bool ?? false }

    func integer(_ key: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let value = raw[key] else { return fallback }
        // JSON's true is an NSNumber too
        guard let number = value as? NSNumber, String(cString: number.objCType) != "c" else {
            throw MacWorkspaceError("argument '\(key)' must be a number")
        }
        let double = number.doubleValue
        guard double.rounded() == double, double >= Double(range.lowerBound), double <= Double(range.upperBound) else {
            throw MacWorkspaceError("argument '\(key)' must be an integer between \(range.lowerBound) and \(range.upperBound)")
        }
        return Int(double)
    }
}

/// Replaces one exact piece of a file, byte for byte.
enum MacTextEdit {
    /// The new text and the line it starts in. The piece must be there exactly once.
    ///
    /// Read shows the lines of a CRLF file without their "\r", so an edit written from that has plain line breaks: those
    /// match "\r\n" as well, and the new text gets the file's line endings.
    static func replaceOnce(in text: [UInt8], _ old: [UInt8], with new: [UInt8], named name: String) throws -> ([UInt8], line: Int) {
        let crlf: [UInt8] = [13, 10]
        let fileHasCRLF = count(of: crlf, in: text).count > 0
        var found = count(of: old, in: text)
        var replacement = new
        if found.count == 0, fileHasCRLF, old.contains(10), count(of: crlf, in: old).count == 0 {
            found = count(of: old, in: text, anyNewline: true)
            replacement = withCRLF(new)
        } else if fileHasCRLF, count(of: crlf, in: new).count == 0 {
            replacement = withCRLF(new)
        }
        guard let first = found.first else { throw MacWorkspaceError("old_string not found in \(name)") }
        guard found.count == 1 else {
            throw MacWorkspaceError("old_string matched \(found.count) times in \(name); provide more surrounding context so it is unique")
        }
        let line = 1 + text[..<first.lowerBound].reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        return (Array(text[..<first.lowerBound]) + replacement + Array(text[first.upperBound...]), line)
    }

    private static func withCRLF(_ text: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(text.count)
        for byte in text {
            if byte == 10, out.last != 13 { out.append(13) }
            out.append(byte)
        }
        return out
    }

    /// How often `piece` is in `text` (no overlaps), and where first. `anyNewline`: its "\n" also stands for "\r\n".
    private static func count(of piece: [UInt8], in text: [UInt8], anyNewline: Bool = false) -> (count: Int, first: Range<Int>?) {
        guard !piece.isEmpty else { return (0, nil) }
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
                var count = 0
                var first: Range<Int>?
                var i = 0
                while i < text.count {
                    if let stop = end(from: i) {
                        count += 1
                        if first == nil { first = i..<stop }
                        i = stop
                    } else {
                        i += 1
                    }
                }
                return (count, first)
            }
        }
    }
}
