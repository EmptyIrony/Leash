import Foundation

/// A glob over "/"-separated paths, as bridge-rs/src/workspace/glob.rs has it: `*` and `?` stop at "/", `**` does not, and
/// `**/` also stands for no folder at all.
struct MacGlobPattern {
    private enum Token {
        case literal(Unicode.Scalar)
        case one, segment, depth, folders
        case oneOf(negated: Bool, ranges: [ClosedRange<Unicode.Scalar>])
    }

    private let tokens: [Token]?

    init(_ pattern: String) {
        guard pattern.utf8.count <= 1024 else { tokens = nil; return }
        let chars = Array(pattern.replacingOccurrences(of: "\\", with: "/").unicodeScalars)
        var tokens: [Token] = []
        var i = 0
        while i < chars.count {
            switch chars[i] {
            case "*":
                var stars = 0
                while i < chars.count, chars[i] == "*" { stars += 1; i += 1 }
                if stars == 1 {
                    tokens.append(.segment)
                } else if i < chars.count, chars[i] == "/" {
                    tokens.append(.folders)
                    i += 1
                } else {
                    tokens.append(.depth)
                }
            case "?":
                tokens.append(.one)
                i += 1
            case "[":
                if let (token, next) = Self.oneOf(chars, from: i + 1) {
                    tokens.append(token)
                    i = next
                } else {
                    tokens.append(.literal("["))
                    i += 1
                }
            default:
                tokens.append(.literal(chars[i]))
                i += 1
            }
        }
        self.tokens = tokens
    }

    private static func oneOf(_ chars: [Unicode.Scalar], from start: Int) -> (Token, Int)? {
        var i = start
        let negated = i < chars.count && (chars[i] == "!" || chars[i] == "^")
        if negated { i += 1 }
        var ranges: [ClosedRange<Unicode.Scalar>] = []
        var first = true
        while i < chars.count {
            let c = chars[i]
            if c == "]", !first { return (.oneOf(negated: negated, ranges: ranges), i + 1) }
            first = false
            if i + 2 < chars.count, chars[i + 1] == "-", chars[i + 2] != "]" {
                ranges.append(min(c, chars[i + 2])...max(c, chars[i + 2]))
                i += 3
            } else {
                ranges.append(c...c)
                i += 1
            }
        }
        return nil
    }

    func matches(_ path: String) -> Bool {
        guard let tokens, path.utf8.count <= 4096 else { return false }
        let text = Array(path.unicodeScalars)
        let n = text.count
        // after[s]: the tokens behind the current one match text[s...]
        var after = [Bool](repeating: false, count: n + 1)
        after[n] = true
        for token in tokens.reversed() {
            var row = [Bool](repeating: false, count: n + 1)
            // for `folders`: whether it matches from just behind the next "/"
            var behindSlash = false
            for s in stride(from: n, through: 0, by: -1) {
                let c = s < n ? text[s] : nil
                switch token {
                case .literal(let wanted): row[s] = c == wanted && after[s + 1]
                case .one: row[s] = c != nil && c != "/" && after[s + 1]
                case .segment: row[s] = after[s] || (c != nil && c != "/" && row[s + 1])
                case .depth: row[s] = after[s] || (c != nil && row[s + 1])
                case .folders:
                    if c == "/" { behindSlash = row[s + 1] }
                    row[s] = after[s] || behindSlash
                case .oneOf(let negated, let ranges):
                    row[s] = c.map { x in x != "/" && ranges.contains { $0.contains(x) } != negated && after[s + 1] } ?? false
                }
            }
            after = row
        }
        return after[0]
    }
}
