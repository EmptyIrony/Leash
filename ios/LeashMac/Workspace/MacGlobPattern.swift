import Foundation

/// Which files a search takes, as ripgrep has it: one of the patterns must fit, and none of those with a "!" before them. A
/// pattern without a "/" is about the name alone. `*` and `?` stop at "/", `**` does not, `**/` also stands for no folder at
/// all, and `{a,b}` for either.
struct MacGlob {
    private let take: [MacGlobPattern]
    private let leave: [MacGlobPattern]

    init(_ patterns: [String]) throws {
        take = try patterns.filter { !$0.hasPrefix("!") }.map(MacGlobPattern.init)
        leave = try patterns.filter { $0.hasPrefix("!") }.map { try MacGlobPattern(String($0.dropFirst())) }
    }

    func takes(_ relative: String) -> Bool {
        (take.isEmpty || take.contains { $0.fits(relative) }) && !leave.contains { $0.fits(relative) }
    }
}

struct MacGlobPattern {
    private enum Token {
        case literal(Unicode.Scalar)
        case one, segment, depth, folders
        case oneOf(negated: Bool, ranges: [ClosedRange<Unicode.Scalar>])
    }

    /// One for each way to choose from the braces.
    private let ways: [[Token]]
    private let isWholePath: Bool

    init(_ pattern: String) throws {
        let invalid = MacWorkspaceError("invalid glob '\(pattern.prefix(200))'")
        guard pattern.utf8.count <= 1024 else { throw invalid }
        // a name can be stored with its accents apart
        var plain = pattern.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\\", with: "/")
        if plain.hasPrefix("./") { plain.removeFirst(2) }
        if plain.hasPrefix("/") { plain.removeFirst() }
        isWholePath = plain.contains("/")
        guard let choices = Self.choices(Array(plain.unicodeScalars)) else { throw invalid }
        ways = try choices.map { chars in
            guard let tokens = Self.tokens(chars) else { throw invalid }
            return tokens
        }
    }

    /// The pattern without braces, in all the ways it can be read. Nil when a brace is not closed or there are too many.
    private static func choices(_ chars: [Unicode.Scalar]) -> [[Unicode.Scalar]]? {
        guard let start = chars.firstIndex(of: "{") else { return [chars] }
        var depth = 0
        var parts: [[Unicode.Scalar]] = [[]]
        for i in start..<chars.count {
            switch chars[i] {
            case "{":
                depth += 1
                if depth == 1 { continue }
            case "}":
                depth -= 1
                if depth == 0 {
                    guard let rests = choices(Array(chars[(i + 1)...])) else { return nil }
                    var all: [[Unicode.Scalar]] = []
                    for part in parts {
                        guard let inner = choices(part), all.count + inner.count * rests.count <= 100 else { return nil }
                        for one in inner { all += rests.map { chars[..<start] + one + $0 } }
                    }
                    return all
                }
            case "," where depth == 1:
                parts.append([])
                continue
            default: break
            }
            parts[parts.count - 1].append(chars[i])
        }
        return nil
    }

    private static func tokens(_ chars: [Unicode.Scalar]) -> [Token]? {
        var tokens: [Token] = []
        var i = 0
        while i < chars.count {
            switch chars[i] {
            case "*":
                let start = i
                while i < chars.count, chars[i] == "*" { i += 1 }
                if i - start == 1 {
                    tokens.append(.segment)
                } else if i < chars.count, chars[i] == "/", start == 0 || chars[start - 1] == "/" {
                    tokens.append(.folders)
                    i += 1
                } else {
                    tokens.append(.depth)
                }
            case "?":
                tokens.append(.one)
                i += 1
            case "[":
                guard let (token, next) = oneOf(chars, from: i + 1) else { return nil }
                tokens.append(token)
                i = next
            default:
                tokens.append(.literal(chars[i]))
                i += 1
            }
        }
        return tokens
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

    func fits(_ relative: String) -> Bool {
        guard relative.utf8.count <= 4096 else { return false }
        let path = relative.precomposedStringWithCanonicalMapping
        let text = Array((isWholePath ? Substring(path) : path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...]).unicodeScalars)
        return ways.contains { Self.matches($0, text) }
    }

    private static func matches(_ tokens: [Token], _ text: [Unicode.Scalar]) -> Bool {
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
