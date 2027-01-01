import Foundation
import XCTest
@testable import Leash

/// Fenced code blocks by CommonMark 4.5 (CodeFence), in the parser and while an answer streams. The cases are those of
/// Android's MarkdownParserTest.
@MainActor
final class CodeFenceTests: XCTestCase {
    private typealias Block = MarkdownView.Block
    private func lines(_ l: String...) -> String { l.joined(separator: "\n") }

    private let script = [
        "```powershell",
        "# Check build artifacts and print a line",
        "$msg = \"line1`nline2\"",
        "Get-ChildItem -Path /tmp/out.png -ErrorAction SilentlyContinue",
        "",
        "# Second section after blank line",
        "Write-Host -ForegroundColor Green $msg",
        "```",
        "",
        "# Trailing note still inside outer fence",
    ].joined(separator: "\n")
    private var nested: String { "Intro before script.\n\n````text\n\(script)\n````\n\nDone after block." }

    // MARK: the rules

    func testWhatOpensABlock() throws {
        let swift = try XCTUnwrap(CodeFence(opening: "  ```swift"))
        XCTAssertEqual(swift.marker, "`")
        XCTAssertEqual(swift.length, 3)
        XCTAssertEqual(swift.info, "swift")
        XCTAssertEqual(CodeFence(opening: "`````")?.length, 5)
        XCTAssertEqual(CodeFence(opening: "```")?.info, "")
        XCTAssertEqual(CodeFence(opening: "\t~~~ text `inline` ~~~")?.info, "text `inline` ~~~")
        XCTAssertEqual(CodeFence(opening: "```sh\r")?.info, "sh")
        for line in ["``", "~~", "", "text ```", "```inline```", "```inline``` and more", "```foo`bar", "``~"] {
            XCTAssertNil(CodeFence(opening: line), line)
        }
    }

    func testWhatClosesIt() throws {
        let fence = try XCTUnwrap(CodeFence(opening: "````text"))
        for line in ["````", "  `````  \t", "````\r"] { XCTAssertTrue(fence.isClosed(by: line), line) }
        for line in ["```", "````text", "```` `", "~~~~", "", "text"] { XCTAssertFalse(fence.isClosed(by: line), line) }
    }

    // MARK: whole messages

    func testOrdinaryBlocksAreAsBefore() {
        XCTAssertEqual(MarkdownView.parse("text\n```swift\nlet a = 1\n\n  let b = 2\n```\nmore"),
                       [.paragraph("text"), .code("let a = 1\n\n  let b = 2", lang: "swift"), .paragraph("more")])
        XCTAssertEqual(MarkdownView.parse("```\nplain\n```"), [.code("plain", lang: "")])
        // the bar over the code shows all that was written there, as it always did
        XCTAssertEqual(MarkdownView.parse("``` kotlin title=Main.kt\nval x = 1\n```"), [.code("val x = 1", lang: "kotlin title=Main.kt")])
        XCTAssertEqual(MarkdownView.parse("text\n```\nline1\nline2"), [.paragraph("text"), .code("line1\nline2", lang: "")])
    }

    func testABlockOfFourHoldsOneOfThree() {
        XCTAssertEqual(MarkdownView.parse(nested),
                       [.paragraph("Intro before script."), .code(script, lang: "text"), .paragraph("Done after block.")])
    }

    func testALanguageInsideAnOpenBlockDoesNotCloseIt() {
        XCTAssertEqual(MarkdownView.parse(lines("```text", "```powershell", "# still inside", "```")),
                       [.code("```powershell\n# still inside", lang: "text")])
        XCTAssertEqual(MarkdownView.parse(lines("````text", "````powershell", "# still inside", "````")),
                       [.code("````powershell\n# still inside", lang: "text")])
        XCTAssertEqual(MarkdownView.parse(lines("~~~text", "~~~powershell", "# still inside", "~~~")),
                       [.code("~~~powershell\n# still inside", lang: "text")])
    }

    func testTildesAndBackticksDoNotCloseEachOther() {
        XCTAssertEqual(MarkdownView.parse("~~~python\nprint('hi')\n~~~"), [.code("print('hi')", lang: "python")])
        let inner = lines("~~~sh", "echo hi", "~~~", "```kotlin", "val x = 1", "```")
        XCTAssertEqual(MarkdownView.parse("~~~~markdown\n\(inner)\n~~~~"), [.code(inner, lang: "markdown")])
        XCTAssertEqual(MarkdownView.parse("~~~text\n```\nstill code\n~~~\n\n```text\n~~~\nstill code\n```"),
                       [.code("```\nstill code", lang: "text"), .code("~~~\nstill code", lang: "text")])
    }

    func testALongerLineCloses() {
        XCTAssertEqual(MarkdownView.parse("```kotlin\nval x = 1\n`````   \n\nAfter"), [.code("val x = 1", lang: "kotlin"), .paragraph("After")])
        XCTAssertEqual(MarkdownView.parse("~~~sh\necho 1\n~~~~~\t\n\nAfter"), [.code("echo 1", lang: "sh"), .paragraph("After")])
    }

    func testAnUnclosedBlockRunsToTheEnd() {
        XCTAssertEqual(MarkdownView.parse(lines("````text", "```powershell", "# comment", "```", "trailing line")),
                       [.code("```powershell\n# comment\n```\ntrailing line", lang: "text")])
    }

    func testABlockInAListKeepsItsIndentation() {
        let doc = lines("- Step 1:", "    ````text", "    ```powershell", "      Write-Host 'hi'", "    ```", "    ````", "- Step 2")
        XCTAssertEqual(MarkdownView.parse(doc), [
            .bullet("Step 1:", indent: 0),
            .code("    ```powershell\n      Write-Host 'hi'\n    ```", lang: "text"),
            .bullet("Step 2", indent: 0),
        ])
    }

    func testInlineCodeInThreeBackticksIsText() {
        for text in ["```inline```", "```inline``` and more", "```foo`bar\nnext line"] {
            XCTAssertEqual(MarkdownView.parse(text), [.paragraph(text)])
        }
    }

    // MARK: while it streams

    private func streamed(_ text: String) -> [Block] { MarkdownView.cachedPlan(text, streaming: true).pieces.map(\.block) }

    /// Long enough for the splitter that freezes what is finished (`safeStreamSplitIndex`), and every blank line inside the
    /// block is a place it must not take.
    func testEveryPrefixOfAStreamHasOneBlock() {
        let intro = String(repeating: "A line of the answer that comes before. ", count: 20)
        let doc = intro + "\n\n" + nested
        let fence = "````text\n"
        let codeFrom = doc.range(of: fence)!.upperBound
        for n in 1...doc.count {
            let soFar = String(doc.prefix(n))
            let blocks = streamed(soFar)
            var code: [String] = []
            for b in blocks {
                switch b {
                case .code(let c, let lang):
                    code.append(c)
                    XCTAssertEqual(lang, "text", "after \(n) characters")
                case .paragraph: break
                default: XCTFail("\(b) after \(n) characters")
                }
            }
            XCTAssertLessThanOrEqual(code.count, 1, "after \(n) characters")
            // open: all of it that has come, in the block
            if let c = code.first, soFar.endIndex > codeFrom, !soFar.contains("\n````\n"), !soFar.hasSuffix("\n````") {
                XCTAssertEqual(c, String(soFar[codeFrom...]), "after \(n) characters")
            }
        }
        XCTAssertEqual(streamed(doc), MarkdownView.parse(doc))
    }

    func testAStreamEndsAsTheWholeMessageReads() {
        let intro = String(repeating: "A line of the answer that comes before. ", count: 20)
        let messages = [
            "~~~~markdown\n~~~sh\necho hi\n\n~~~\n```kotlin\nval x = 1\n```\n~~~~\n\nOutro",
            "```kotlin\nval x = 1\n`````\n\nAfter",
            "```text\n```powershell\n\n# hi\n```\n\nAfter",
            "- One\n    ````text\n    ```powershell\n\n    # hi\n    ```\n    ````\n- Two",
            "Check:\n\n```inline```\n\nDone",
            "Header\n\n```swift\nlet x = 1\n\nlet y = 2\n```\n\nFooter\n\n```\nmore\n```\n\nEnd",
        ]
        for message in messages {
            let doc = intro + "\n\n" + message
            for n in 1...doc.count { _ = streamed(String(doc.prefix(n))) }
            XCTAssertEqual(streamed(doc), MarkdownView.parse(doc), message)
        }
    }
}
