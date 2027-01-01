import Foundation
import Translation

extension ThoughtTranslator {
    /// Marks `` `inline code` `` spans with Apple's native `skipsTranslation` attribute so identifiers stay intact.
    @available(iOS 26.4, macOS 26.4, *)
    static func attributedSkippingInlineCode(_ text: String) -> AttributedString {
        var result = AttributedString()
        var idx = text.startIndex
        while idx < text.endIndex {
            if let open = text[idx...].firstIndex(of: "`"),
               let close = text[text.index(after: open)...].firstIndex(of: "`") {
                if open > idx {
                    result.append(AttributedString(text[idx..<open]))
                }
                let end = text.index(after: close)
                var codeAttr = AttributedString(text[open..<end])
                codeAttr.translation.skipsTranslation = true
                result.append(codeAttr)
                idx = end
            } else {
                result.append(AttributedString(text[idx...]))
                break
            }
        }
        return result
    }

    /// Extracts the completed paragraph prefix (everything before the last blank-line paragraph break
    /// outside a fenced code block) from a streaming thought, or `nil` if no paragraph has closed yet.
    nonisolated static func completedParagraphPrefix(of rawText: String) -> String? {
        guard let firstNonWS = rawText.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }) else {
            return nil
        }
        let body = rawText[firstNonWS...]
        var fence: CodeFence?
        var lastClosedBreak: String.Index? = nil
        var idx = body.startIndex
        var sawContentBeforeBreak = false

        while idx < body.endIndex {
            let lineStart = idx
            let nl = body[idx...].firstIndex(of: "\n")
            let lineEnd = nl ?? body.endIndex
            let line = body[lineStart..<lineEnd]
            let nextFence = CodeFence.after(line, open: fence)

            if nextFence != fence {
                fence = nextFence
                sawContentBeforeBreak = true
            } else if line.allSatisfy(\.isWhitespace) {
                if fence == nil && sawContentBeforeBreak && nl != nil {
                    lastClosedBreak = lineStart
                }
            } else {
                sawContentBeforeBreak = true
            }

            if let nl {
                idx = body.index(after: nl)
            } else {
                break
            }
        }

        guard let cut = lastClosedBreak else { return nil }
        let prefix = body[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? nil : prefix
    }

    /// True when the prose (excluding `` `inline code` `` and URLs) is predominantly English rather than Chinese.
    nonisolated static func needsEnglishToChinese(_ text: String) -> Bool {
        var stripped = ""
        stripped.reserveCapacity(text.count)
        var inCode = false
        for ch in text {
            if ch == "`" { inCode.toggle(); continue }
            if !inCode { stripped.append(ch) }
        }

        var latin = 0
        var cjk = 0
        for scalar in stripped.unicodeScalars {
            let v = scalar.value
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                latin += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
            }
        }
        guard latin >= 6 else { return false }
        if cjk == 0 { return true }
        return cjk * 3 < latin
    }
}
