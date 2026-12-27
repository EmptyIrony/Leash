import Foundation

/// Lightweight O(1)-derived flags summarizing a composer draft so SwiftUI views never observe
/// or diff the full draft string on every keystroke.
struct ComposerDraftSummary: Equatable {
    var isEmpty: Bool = true
    var hasText: Bool = false
    var isShell: Bool = false
    var hasShellCommand: Bool = false
    /// True when the draft starts with `/btw` (case-insensitive) followed by end-of-string or whitespace.
    var isBtwPrefix: Bool = false
    var hasBtwQuestion: Bool = false
    var startsWithSlash: Bool = false
    /// Non-nil only when the entire draft is a bare "/word" (no whitespace, <= 128 UTF-16 units), lowercased.
    var slashQuery: String? = nil
    /// Non-nil when the draft starts with "/name<whitespace>" (name <= 128 UTF-16 units).
    var slashCommandName: String? = nil
}

/// Pure composer visibility and draft rules shared by the Mac and iOS docks and unit tests.
enum ComposerLogic {
    /// Maximum UTF-16 length of a slash command token inspected for palette / hint matching.
    static let maxSlashTokenLength = 128

    /// Early-exit check equivalent to `!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`,
    /// without allocating a trimmed copy of the full string.
    static func hasText(_ draft: String) -> Bool {
        for scalar in draft.unicodeScalars {
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) { return true }
        }
        return false
    }

    /// Zero-copy early-exit non-whitespace check on an `NSString` starting at UTF-16 offset `start`.
    static func hasText(_ ns: NSString, from start: Int = 0) -> Bool {
        let len = ns.length
        guard start < len else { return false }
        var i = start
        while i < len {
            let unit = ns.character(at: i)
            if unit < 0x80 {
                if !isASCIIWhitespace(unit) { return true }
                i += 1
                continue
            }
            let range = ns.rangeOfComposedCharacterSequence(at: i)
            let sub = ns.substring(with: range)
            if sub.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) {
                return true
            }
            i = range.location + range.length
        }
        return false
    }

    static func hasDraft(_ draft: String, hasAttachments: Bool) -> Bool {
        hasAttachments || hasText(draft)
    }

    static func isShell(_ draft: String) -> Bool {
        draft.utf8.first == 0x21 // '!'
    }

    /// Case-insensitive `/btw` prefix check (O(1): inspects only the first 5 characters).
    static func isBtw(_ draft: String, supported: Bool = true) -> Bool {
        guard supported else { return false }
        return summarize(draft).isBtwPrefix
    }

    /// Summarizes a Swift `String` in O(1) for non-whitespace drafts without whole-string copies.
    static func summarize(_ draft: String) -> ComposerDraftSummary {
        guard !draft.isEmpty else { return ComposerDraftSummary() }
        return summarize(draft as NSString)
    }

    /// Summarizes an `NSString` (such as `NSTextStorage.string` or `UITextView.text`) in O(1) without
    /// bridging or copying the full string.
    static func summarize(_ ns: NSString) -> ComposerDraftSummary {
        let len = ns.length
        guard len > 0 else { return ComposerDraftSummary() }

        let first = ns.character(at: 0)
        var s = ComposerDraftSummary()
        s.isEmpty = false
        s.hasText = hasText(ns, from: 0)

        if first == 0x21 { // '!'
            s.isShell = true
            s.hasShellCommand = hasText(ns, from: 1)
            return s
        }

        if first == 0x2F { // '/'
            s.startsWithSlash = true

            // Check case-insensitive "/btw" + (end | whitespace)
            if len >= 4 {
                let c1 = ns.character(at: 1)
                let c2 = ns.character(at: 2)
                let c3 = ns.character(at: 3)
                if (c1 == 0x62 || c1 == 0x42), // b/B
                   (c2 == 0x74 || c2 == 0x54), // t/T
                   (c3 == 0x77 || c3 == 0x57)  // w/W
                {
                    if len == 4 || isWhitespaceAt(ns, index: 4) {
                        s.isBtwPrefix = true
                        s.hasBtwQuestion = hasText(ns, from: 4)
                    }
                }
            }

            // Scan at most `maxSlashTokenLength` UTF-16 units after '/' for whitespace.
            let scanLimit = min(len, 1 + maxSlashTokenLength)
            var spaceIndex: Int?
            var i = 1
            while i < scanLimit {
                let unit = ns.character(at: i)
                if unit < 0x80 {
                    if isASCIIWhitespace(unit) { spaceIndex = i; break }
                    i += 1
                } else {
                    let range = ns.rangeOfComposedCharacterSequence(at: i)
                    let sub = ns.substring(with: range)
                    if sub.first?.isWhitespace == true {
                        spaceIndex = i
                        break
                    }
                    i = range.location + range.length
                }
            }

            if let spaceIndex {
                if spaceIndex > 1 {
                    s.slashCommandName = ns.substring(with: NSRange(location: 1, length: spaceIndex - 1))
                }
            } else if len <= 1 + maxSlashTokenLength {
                // Entire draft is a bare "/word" with no whitespace within limit
                if len == 1 {
                    s.slashQuery = ""
                } else {
                    s.slashQuery = ns.substring(with: NSRange(location: 1, length: len - 1)).lowercased()
                }
            }
        }

        return s
    }

    /// Mobile composer mic: only plain messages take voice, and mid-turn it hides once typed text is waiting
    /// (attachments alone keep it visible so the user can dictate a caption; active capture keeps it visible to stop).
    static func showsVoiceButton(
        running: Bool,
        draft: String,
        isShell: Bool = false,
        isBtw: Bool = false,
        recording: Bool = false
    ) -> Bool {
        showsVoiceButton(running: running, hasText: hasText(draft), isShell: isShell, isBtw: isBtw, recording: recording)
    }

    static func showsVoiceButton(
        running: Bool,
        hasText: Bool,
        isShell: Bool = false,
        isBtw: Bool = false,
        recording: Bool = false
    ) -> Bool {
        guard !isShell && !isBtw else { return false }
        return !(running && hasText) || recording
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x0B || unit == 0x0C
    }

    private static func isWhitespaceAt(_ ns: NSString, index: Int) -> Bool {
        guard index < ns.length else { return false }
        let unit = ns.character(at: index)
        if unit < 0x80 { return isASCIIWhitespace(unit) }
        let range = ns.rangeOfComposedCharacterSequence(at: index)
        let sub = ns.substring(with: range)
        return sub.first?.isWhitespace == true
    }
}
