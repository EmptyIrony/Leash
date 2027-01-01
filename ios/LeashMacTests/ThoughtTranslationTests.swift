import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

@MainActor
final class ThoughtTranslationTests: XCTestCase {
    private var savedEnabled = true

    override func setUp() async throws {
        savedEnabled = ThoughtTranslator.shared.enabled
        ThoughtTranslator.shared.resetForTesting()
        ThoughtTranslator.shared.enabled = true
    }

    override func tearDown() async throws {
        ThoughtTranslator.shared.resetForTesting()
        ThoughtTranslator.shared.enabled = savedEnabled
    }

    private func waitUntil(timeout: TimeInterval = 2.0, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func makeGeminiStore(_ id: String = "gemini-test") -> ChatStore {
        let store = ChatStore(sessionId: id)
        store.agent = "agy"
        store.setConfigOptions(JSON.array([
            [
                "id": "model",
                "name": "Model",
                "category": "model",
                "type": "select",
                "currentValue": "gemini-4-neon",
                "options": [
                    ["value": "gemini-4-neon", "name": "Gemini 4 Neon"],
                ],
            ],
        ]))
        return store
    }

    // MARK: - Paragraph boundary & display helpers

    func testCompletedParagraphPrefixHandlesStreamingAndCodeFences() {
        XCTAssertNil(ThoughtTranslator.completedParagraphPrefix(of: "Streaming first paragraph without break"))
        XCTAssertNil(ThoughtTranslator.completedParagraphPrefix(of: "**Checking files**\nStill streaming first paragraph"))
        XCTAssertEqual(
            ThoughtTranslator.completedParagraphPrefix(of: "First paragraph.\n\n"),
            "First paragraph."
        )
        XCTAssertEqual(
            ThoughtTranslator.completedParagraphPrefix(of: "  \nFirst paragraph.\n\nSecond paragraph streaming"),
            "First paragraph."
        )
        XCTAssertEqual(
            ThoughtTranslator.completedParagraphPrefix(of: "Para one.\n\nPara two.\n\nPara three streaming"),
            "Para one.\n\nPara two."
        )
        // Must not split inside an unclosed fenced code block that contains a blank line.
        let unclosedFence = "Para one.\n\n```swift\nlet a = 1\n\nlet b = 2"
        XCTAssertEqual(
            ThoughtTranslator.completedParagraphPrefix(of: unclosedFence),
            "Para one."
        )
        // Once the fence closes and a blank line follows, include the complete block.
        let closedFence = "Para one.\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nPara three"
        XCTAssertEqual(
            ThoughtTranslator.completedParagraphPrefix(of: closedFence),
            "Para one.\n\n```swift\nlet a = 1\n\nlet b = 2\n```"
        )
        // A block inside a longer one does not end it.
        let nested = "````text\n```powershell\n# comment\n\nWrite-Host hi\n```\n\nstill inside"
        XCTAssertNil(ThoughtTranslator.completedParagraphPrefix(of: nested))
        XCTAssertEqual(ThoughtTranslator.completedParagraphPrefix(of: nested + "\n````\n\nAfter"), nested + "\n````")
        XCTAssertNil(ThoughtTranslator.completedParagraphPrefix(of: "~~~sh\necho a\n\necho b\n~~~"))
        XCTAssertEqual(ThoughtTranslator.completedParagraphPrefix(of: "~~~sh\necho a\n\necho b\n~~~~\n\nAfter"), "~~~sh\necho a\n\necho b\n~~~~")
        XCTAssertEqual(ThoughtTranslator.completedParagraphPrefix(of: "```inline```\n\nNext paragraph"), "```inline```")
    }

    func testCodeInsideNestedFencesIsNotTranslated() async {
        ThoughtTranslator.shared.testTranslateSegment = { "ZH[\($0)]" }
        let code = [
            "````text", "```powershell", "# Checking deployment status in the script.", "```", "This line is still inside the outer fence.", "````",
            "~~~sh", "# Another English comment inside a tilde fence.", "~~~",
        ]
        let source = ["Inspecting the wrapper script now."] + code + ["Finished checking the output now."]
        let item = MessageItem(role: .thought, text: source.joined(separator: "\n"), messageId: nil)
        ThoughtTranslator.shared.translateIfNeeded(item, live: false)
        await waitUntil { item.translatedText != nil }
        let expected = ["ZH[Inspecting the wrapper script now.]"] + code + ["ZH[Finished checking the output now.]"]
        XCTAssertEqual(item.translatedText, expected.joined(separator: "\n"))
    }

    func testDisplayedThoughtTextPreservesTranslatedPrefixAndAppendsStreamingSuffix() {
        let item = MessageItem(role: .thought, text: "First paragraph.\n\nSecond paragraph streaming", messageId: nil)
        item.translatedSource = "First paragraph."
        item.translatedText = "第一段。"

        XCTAssertEqual(
            item.displayedThoughtText(translate: true),
            "第一段。\n\nSecond paragraph streaming"
        )
        XCTAssertEqual(
            item.displayedThoughtText(translate: false),
            "First paragraph.\n\nSecond paragraph streaming"
        )

        item.translatedSource = "First paragraph.\n\nSecond paragraph streaming"
        item.translatedText = "第一段。\n\n第二段流式输出"
        XCTAssertEqual(
            item.displayedThoughtText(translate: true),
            "第一段。\n\n第二段流式输出"
        )
    }

    // MARK: - Incremental paragraph translation + line cache

    func testIncrementalParagraphTranslationTranslatesEachParagraphOnceOnBoundary() async {
        var calls: [String] = []
        ThoughtTranslator.shared.testTranslateSegment = { seg in
            calls.append(seg)
            return "ZH[\(seg)]"
        }

        let store = makeGeminiStore()
        store.thoughtIdleDelay = .seconds(10) // isolate paragraph trigger from idle timer
        store.running = true

        // Paragraph 1 still streaming (no blank line): should not translate yet.
        store.ingest(seq: 1, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "Inspecting the transcript coordinator first."],
        ], live: true)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(calls.isEmpty)

        // Paragraph 1 closes with `\n\n` and Paragraph 2 begins streaming.
        store.ingest(seq: 2, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "\n\nVerifying the append fast path next."],
        ], live: true)

        guard let thought = store.trailingThought else { return XCTFail("Expected trailing thought") }
        await waitUntil { thought.translatedSource == "Inspecting the transcript coordinator first." }

        XCTAssertEqual(thought.translatedText, "ZH[Inspecting the transcript coordinator first.]")
        XCTAssertEqual(
            thought.displayedThoughtText(translate: true),
            "ZH[Inspecting the transcript coordinator first.]\n\nVerifying the append fast path next."
        )
        XCTAssertEqual(calls, ["Inspecting the transcript coordinator first."])

        // Paragraph 2 closes and Paragraph 3 begins: Paragraph 1 must hit lineCache and NOT be re-translated.
        store.ingest(seq: 3, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "\n\nPreparing the tool invocation now."],
        ], live: true)

        await waitUntil {
            thought.translatedSource == "Inspecting the transcript coordinator first.\n\nVerifying the append fast path next."
        }
        XCTAssertEqual(
            calls,
            ["Inspecting the transcript coordinator first.", "Verifying the append fast path next."]
        )
        XCTAssertEqual(
            thought.displayedThoughtText(translate: true),
            "ZH[Inspecting the transcript coordinator first.]\n\nZH[Verifying the append fast path next.]\n\nPreparing the tool invocation now."
        )

        // Tool call arrives: Paragraph 3 immediately translates without waiting for idle timeout or view refresh.
        store.ingest(seq: 4, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "tc-1",
            "name": "read_file",
            "kind": "read",
            "title": "Read MacTranscriptCoordinator.swift",
            "status": "in_progress",
        ], live: true)

        await waitUntil { thought.translatedSource == thought.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertEqual(
            calls,
            [
                "Inspecting the transcript coordinator first.",
                "Verifying the append fast path next.",
                "Preparing the tool invocation now.",
            ]
        )
        XCTAssertEqual(
            thought.displayedThoughtText(translate: true),
            "ZH[Inspecting the transcript coordinator first.]\n\nZH[Verifying the append fast path next.]\n\nZH[Preparing the tool invocation now.]"
        )
    }

    // MARK: - Idle debounce & non-Gemini gating

    func testIdleDebounceTranslatesPausedLiveThoughtAndHandlesLateChunks() async {
        var calls: [String] = []
        ThoughtTranslator.shared.testTranslateSegment = { seg in
            calls.append(seg)
            return "ZH[\(seg)]"
        }

        let store = makeGeminiStore()
        store.thoughtIdleDelay = .milliseconds(80)
        store.running = true

        store.ingest(seq: 1, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "Waiting silently before emitting a large edit payload."],
        ], live: true)

        guard let thought = store.trailingThought else { return XCTFail("Expected trailing thought") }
        await waitUntil { thought.translatedText == "ZH[Waiting silently before emitting a large edit payload.]" }
        XCTAssertEqual(thought.translatedText, "ZH[Waiting silently before emitting a large edit payload.]")

        // A late second paragraph arrives into the same MessageItem after idle translation already completed.
        store.ingest(seq: 2, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "\n\nAdding one more detail before running tests."],
        ], live: true)

        // Immediately visible without flickering the first paragraph back to English.
        XCTAssertEqual(
            thought.displayedThoughtText(translate: true),
            "ZH[Waiting silently before emitting a large edit payload.]\n\nAdding one more detail before running tests."
        )

        // After the debounce window (or turn end), the new paragraph translates too, hitting lineCache for paragraph 1.
        await waitUntil {
            thought.translatedText == "ZH[Waiting silently before emitting a large edit payload.]\n\nZH[Adding one more detail before running tests.]"
        }
        XCTAssertEqual(
            calls,
            [
                "Waiting silently before emitting a large edit payload.",
                "Adding one more detail before running tests.",
            ]
        )
    }

    func testTurnEndImmediatelyFinalizesTrailingThought() async {
        ThoughtTranslator.shared.testTranslateSegment = { seg in "ZH[\(seg)]" }

        let store = makeGeminiStore()
        store.thoughtIdleDelay = .seconds(10)
        store.running = true

        store.ingest(seq: 1, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "Final thought right before turn ends."],
        ], live: true)
        guard let thought = store.trailingThought else { return XCTFail("Expected trailing thought") }
        XCTAssertNil(thought.translatedText)

        store.running = false
        await waitUntil { thought.translatedText == "ZH[Final thought right before turn ends.]" }
        XCTAssertEqual(thought.translatedText, "ZH[Final thought right before turn ends.]")
    }

    func testNonGeminiConversationDoesNotTriggerStoreThoughtTranslation() async {
        var calls: [String] = []
        ThoughtTranslator.shared.testTranslateSegment = { seg in
            calls.append(seg)
            return "ZH[\(seg)]"
        }

        let store = ChatStore(sessionId: "claude-test")
        store.agent = "claude"
        store.thoughtIdleDelay = .milliseconds(40)
        store.running = true

        store.ingest(seq: 1, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "Claude reasoning paragraph one.\n\nParagraph two."],
        ], live: true)
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "tc-c1",
            "kind": "read",
            "title": "Read file",
            "status": "in_progress",
        ], live: true)
        store.running = false

        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(calls.isEmpty)
    }

    // MARK: - In-flight text growth race

    func testInFlightTranslationRetranslatesWhenToolCallArrivesWithNewText() async {
        var firstGate: CheckedContinuation<Void, Never>?
        var startedFirst = false
        ThoughtTranslator.shared.testTranslateSegment = { seg in
            if !startedFirst {
                startedFirst = true
                await withCheckedContinuation { cont in firstGate = cont }
            }
            return "ZH[\(seg)]"
        }

        let store = makeGeminiStore()
        store.thoughtIdleDelay = .seconds(10)
        store.running = true

        // Paragraph 1 closes -> starts an in-flight translation for Para 1.
        store.ingest(seq: 1, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "First paragraph done.\n\nSecond paragraph arriving."],
        ], live: true)

        guard let thought = store.trailingThought else { return XCTFail("Expected trailing thought") }
        await waitUntil { firstGate != nil }

        // While Para 1 is still in flight, tool_call arrives -> requests full translation.
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "tc-race",
            "kind": "execute",
            "title": "Run tests",
            "status": "in_progress",
        ], live: true)

        // Release the in-flight translation; retranslateAfterFlight must automatically pick up Para 2.
        firstGate?.resume()
        firstGate = nil

        await waitUntil {
            thought.translatedText == "ZH[First paragraph done.]\n\nZH[Second paragraph arriving.]"
        }
        XCTAssertEqual(
            thought.translatedText,
            "ZH[First paragraph done.]\n\nZH[Second paragraph arriving.]"
        )
    }

    // MARK: - MacTranscriptCoordinator appendedAtEnd refresh regression

    func testMacTranscriptAppendRefreshesPreviousLastRowAndActiveHeaderOnly() {
        let coord = MacTranscriptCoordinator()
        let scroll = coord.build()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = scroll
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        window.layoutIfNeeded()

        let id0 = AnyHashable("old-user")
        let id1 = AnyHashable("live-activity")
        let id2 = AnyHashable("live-thought")
        let id3 = AnyHashable("new-segment")

        var buildCounts: [AnyHashable: Int] = [:]
        func makeContent(_ ids: [AnyHashable]) -> (Int) -> AnyView {
            { idx in
                let id = ids[idx]
                buildCounts[id, default: 0] += 1
                return AnyView(Text(String(describing: id)).frame(height: 30))
            }
        }

        let initial = [id0, id1, id2]
        coord.activeRowIDs = [id1]
        coord.update(ids: initial, content: makeContent(initial), contentVersion: 1)
        window.layoutIfNeeded()
        coord.tableView?.layoutSubtreeIfNeeded()
        // Materialize initial visible cells as AppKit does on draw pass.
        for r in 0..<initial.count {
            XCTAssertNotNil(coord.tableView?.view(atColumn: 0, row: r, makeIfNecessary: true))
        }

        // Reset counters after initial load has materialized all 3 visible rows.
        buildCounts.removeAll()

        // Pure end-append of `id3` (e.g. tool segment appended after thought):
        // must refresh `id2` (previous last row) and `id1` (activeRowIDs), without rebuilding `id0`.
        let next = [id0, id1, id2, id3]
        coord.activeRowIDs = [id1]
        coord.update(ids: next, content: makeContent(next), contentVersion: 2)

        XCTAssertEqual(buildCounts[id0] ?? 0, 0, "Historical row above should not be rebuilt on end-append")
        XCTAssertGreaterThanOrEqual(buildCounts[id1] ?? 0, 1, "Active ActivityRow header must refresh on end-append")
        XCTAssertGreaterThanOrEqual(buildCounts[id2] ?? 0, 1, "Previous last row (e.g. ThoughtRow) must refresh on end-append so live flips to false")
        XCTAssertGreaterThanOrEqual(buildCounts[id3] ?? 0, 1, "Newly appended row must be built")

        coord.teardown()
        window.contentView = nil
    }
}
