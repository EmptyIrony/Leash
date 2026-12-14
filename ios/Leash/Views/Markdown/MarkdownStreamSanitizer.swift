import Foundation

/// Stabilizes partial inline and block Markdown while an AI answer is still streaming:
/// - Treats unclosed `**bold**`, `*italic*`, `` `code` ``, and `~~strike~~` runs as closed.
/// - Hides half-written trailing markers (e.g. a lone `*`, `**`, `` ` ``, or `~~` with no content yet).
/// - Holds fenced code blocks until their first complete line arrives.
enum MarkdownStreamSanitizer {
    /// Returns an inline Markdown string safe to parse mid-stream without flashing raw delimiters.
    static func sanitizeStreamingInline(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        let chars = Array(raw)
        let n = chars.count
        var i = 0

        // Stack of open inline markers: ("`", index), ("**", index), ("*", index), ("~~", index)
        struct Marker {
            let token: String
            let startIdx: Int
        }
        var stack: [Marker] = []
        var inCode = false
        var codeTickCount = 0

        while i < n {
            let ch = chars[i]
            if ch == "\\" && !inCode && i + 1 < n {
                i += 2
                continue
            }
            if ch == "`" {
                var count = 0
                let start = i
                while i < n && chars[i] == "`" { count += 1; i += 1 }
                if !inCode {
                    inCode = true
                    codeTickCount = count
                    stack.append(Marker(token: String(repeating: "`", count: count), startIdx: start))
                } else if count == codeTickCount {
                    inCode = false
                    codeTickCount = 0
                    if let idx = stack.lastIndex(where: { $0.token.first == "`" }) {
                        stack.remove(at: idx)
                    }
                }
                continue
            }
            if inCode {
                i += 1
                continue
            }
            if ch == "*" {
                let start = i
                if i + 1 < n && chars[i + 1] == "*" {
                    i += 2
                    if let idx = stack.lastIndex(where: { $0.token == "**" }) {
                        stack.remove(at: idx)
                    } else {
                        stack.append(Marker(token: "**", startIdx: start))
                    }
                    continue
                } else {
                    i += 1
                    if let idx = stack.lastIndex(where: { $0.token == "*" }) {
                        stack.remove(at: idx)
                    } else {
                        stack.append(Marker(token: "*", startIdx: start))
                    }
                    continue
                }
            }
            if ch == "~" && i + 1 < n && chars[i + 1] == "~" {
                let start = i
                i += 2
                if let idx = stack.lastIndex(where: { $0.token == "~~" }) {
                    stack.remove(at: idx)
                } else {
                    stack.append(Marker(token: "~~", startIdx: start))
                }
                continue
            }
            i += 1
        }

        if stack.isEmpty {
            return raw
        }

        // Strip trailing half-written markers that have no content after them yet.
        var trimmedEnd = n
        while let last = stack.last {
            let afterMarker = last.startIdx + last.token.count
            if afterMarker >= trimmedEnd {
                trimmedEnd = last.startIdx
                stack.removeLast()
            } else {
                // Also drop if only whitespace follows the opener and nothing else is there yet.
                let slice = chars[afterMarker..<trimmedEnd]
                if slice.allSatisfy({ $0.isWhitespace }) {
                    trimmedEnd = last.startIdx
                    stack.removeLast()
                } else {
                    break
                }
            }
        }

        var result = trimmedEnd == n ? raw : String(chars[0..<trimmedEnd])
        // Close remaining open runs in LIFO order.
        for marker in stack.reversed() {
            result += marker.token
        }
        return result
    }

    /// True once a streaming fenced code block has either closed or received its first complete line
    /// (i.e. at least one newline inside the code body, represented by `lines.count >= 2`).
    static func shouldShowCodeBlock(lines: [String], closed: Bool) -> Bool {
        if closed { return true }
        // `components(separatedBy: "\n")` yields `[firstLine, ""]` as soon as the first complete line ends with `\n`.
        return lines.count >= 2 && lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
    }
}
