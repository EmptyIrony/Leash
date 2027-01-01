import Foundation

/// The line that opens a fenced code block (CommonMark 4.5), and which line closes it. Every place that has to know where
/// code starts and ends asks here, so the Markdown view, its streaming splitter and the thought translation agree
/// (Android: MarkdownCodeFence.kt). Any indentation is taken, not just three spaces, so fences inside lists work.
struct CodeFence: Equatable {
    let marker: Character
    /// At least as many of the marker close it.
    let length: Int
    /// What follows the marker, trimmed: the language, and whatever else was written there.
    let info: String

    /// Nil when this line opens no block. Backticks may not come again after the marker: ```code``` is inline code.
    init?(opening line: some StringProtocol) {
        let rest = line.drop(while: \.isWhitespace)
        guard let marker = rest.first, marker == "`" || marker == "~" else { return nil }
        let info = rest.drop { $0 == marker }
        let length = rest.distance(from: rest.startIndex, to: info.startIndex)
        guard length >= 3, marker == "~" || !info.contains("`") else { return nil }
        self.marker = marker
        self.length = length
        self.info = info.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same marker, at least as long, and nothing after it.
    func isClosed(by line: some StringProtocol) -> Bool {
        let rest = line.drop(while: \.isWhitespace)
        guard rest.first == marker else { return false }
        let tail = rest.drop { $0 == marker }
        return rest.distance(from: rest.startIndex, to: tail.startIndex) >= length && tail.allSatisfy(\.isWhitespace)
    }

    /// The block that is open after this line, given the one open before it.
    static func after(_ line: some StringProtocol, open: CodeFence?) -> CodeFence? {
        guard let open else { return CodeFence(opening: line) }
        return open.isClosed(by: line) ? nil : open
    }
}
