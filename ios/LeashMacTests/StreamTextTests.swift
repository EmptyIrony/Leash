import XCTest
@testable import Leash

@MainActor
final class StreamTextTests: XCTestCase {
    // MARK: - Unit Tokenization (Section 2 & 9)

    func testWordTokenizationEnglishAndCJK() {
        let en = StreamUnitTokenizer.tokenize("Hello world", unit: .word, streaming: true)
        XCTAssertEqual(en.count, 2)
        XCTAssertEqual(en[0], StreamUnitSpan(start: 0, end: 6, isComplete: true))   // "Hello "
        XCTAssertEqual(en[1], StreamUnitSpan(start: 6, end: 11, isComplete: false)) // trailing "world" waits

        // Chinese has no spaces: reveals per character, keeping closing punctuation with the preceding char.
        let zh = StreamUnitTokenizer.tokenize("你好，世界。", unit: .word, streaming: true)
        let chars = Array("你好，世界。")
        let pieces = zh.map { String(chars[$0.start..<$0.end]) }
        XCTAssertEqual(pieces, ["你", "好，", "世", "界。"])
        XCTAssertTrue(zh.allSatisfy(\.isComplete))
    }

    func testPhraseTokenizationHoldsIncompleteTrailingPhrase() {
        let partial = StreamUnitTokenizer.tokenize("First clause, second clause in progress", unit: .phrase, streaming: true)
        XCTAssertEqual(partial.count, 2)
        XCTAssertTrue(partial[0].isComplete)
        XCTAssertFalse(partial[1].isComplete)

        let complete = StreamUnitTokenizer.tokenize("First clause, second clause done.", unit: .phrase, streaming: true)
        XCTAssertEqual(complete.count, 2)
        XCTAssertTrue(complete[0].isComplete)
        XCTAssertTrue(complete[1].isComplete)

        // When stream ends, even an unpunctuated final phrase becomes complete.
        let ended = StreamUnitTokenizer.tokenize("No trailing period", unit: .phrase, streaming: false)
        XCTAssertEqual(ended.count, 1)
        XCTAssertTrue(ended[0].isComplete)
    }

    func testMixedProseAndCodeSegmentsKeepCodeByLetter() {
        let segs = [
            StreamSegmentInput(text: "Value is ", unit: .word),
            StreamSegmentInput(text: "3.14", unit: .letter),
        ]
        let tokenized = StreamUnitTokenizer.tokenize(segments: segs, streaming: true)
        XCTAssertEqual(tokenized.totalChars, 13)
        // First segment is 2 word spans ("Value ", "is "), second is 4 single-letter spans ("3", ".", "1", "4").
        XCTAssertEqual(tokenized.spans.count, 6)
        XCTAssertTrue(tokenized.spans.allSatisfy(\.isComplete))
    }

    // MARK: - Backlog-Smoothed Pacing & Birth Time Stability (Section 2, 3, 9)

    func testUnevenStreamPacesSteadilyAndDrainsWithin300ms() {
        let pacer = StreamPacer(style: .chatProse)
        var t: CFTimeInterval = 100.0
        let dt = 1.0 / 60.0

        // Burst 1: 44 chars arrives (about 0.4s at 110 cps)
        let burst1 = "Here is a steady stream of words arriving! "
        pacer.update(text: burst1, streaming: true, reducedMotion: false, now: t)

        // Advance 200ms (~12 frames): should have revealed part of the burst, not all at once.
        for _ in 0..<12 {
            t += dt
            pacer.step(now: t, dt: dt)
        }
        XCTAssertGreaterThan(pacer.shownCount, 0)
        XCTAssertLessThan(pacer.shownCount, burst1.count)

        let firstWordBorn = pacer.birthTime(forCharOffset: 0)
        XCTAssertNotNil(firstWordBorn)

        // Burst 2 arrives: earlier birth time must never reset!
        let burst2 = burst1 + "And another sudden large chunk of text lands right after a pause."
        pacer.update(text: burst2, streaming: true, reducedMotion: false, now: t)
        XCTAssertEqual(pacer.birthTime(forCharOffset: 0), firstWordBorn)

        // End the stream: remaining characters must finish releasing within ~0.35s.
        pacer.update(text: burst2, streaming: false, reducedMotion: false, now: t)
        for _ in 0..<22 { // ~0.367s
            t += dt
            pacer.step(now: t, dt: dt)
        }
        XCTAssertEqual(pacer.shownCount, burst2.count)

        // After blurInDuration (0.40s) passes, pacer settles completely and stops the frame clock.
        for _ in 0..<30 {
            t += dt
            pacer.step(now: t, dt: dt)
        }
        XCTAssertTrue(pacer.isSettled)
        pacer.stop()
    }

    func testPhrasePacerHoldsIncompletePhraseUntilPunctuationArrives() {
        let pacer = StreamPacer(style: StreamStyle(effect: .blurIn, unit: .phrase, speed: 110))
        var t: CFTimeInterval = 200.0
        let dt = 1.0 / 60.0

        pacer.update(text: "Nothing of this phrase should show yet", streaming: true, reducedMotion: false, now: t)
        for _ in 0..<30 {
            t += dt
            pacer.step(now: t, dt: dt)
        }
        XCTAssertEqual(pacer.shownCount, 0)

        pacer.update(text: "Nothing of this phrase should show yet.", streaming: true, reducedMotion: false, now: t)
        for _ in 0..<40 {
            t += dt
            pacer.step(now: t, dt: dt)
        }
        XCTAssertEqual(pacer.shownCount, "Nothing of this phrase should show yet.".count)
        pacer.stop()
    }

    // MARK: - In-Progress Markdown Sanitizer (Section 6)

    func testInlineSanitizerClosesOpenRunsAndHidesDanglingMarkers() {
        XCTAssertEqual(MarkdownStreamSanitizer.sanitizeStreamingInline("Hello **wor"), "Hello **wor**")
        XCTAssertEqual(MarkdownStreamSanitizer.sanitizeStreamingInline("Run `swift"), "Run `swift`")
        XCTAssertEqual(MarkdownStreamSanitizer.sanitizeStreamingInline("Some *ital"), "Some *ital*")
        XCTAssertEqual(MarkdownStreamSanitizer.sanitizeStreamingInline("Hello **"), "Hello ")
        XCTAssertEqual(MarkdownStreamSanitizer.sanitizeStreamingInline("Hello `"), "Hello ")
        XCTAssertEqual(MarkdownStreamSanitizer.sanitizeStreamingInline("Already **closed** text"), "Already **closed** text")
    }

    func testStreamingCodeBlockWaitsForFirstCompleteLine() {
        let openingOnly = "Intro\n```swift\n"
        let blocksOpening = MarkdownView.parse(openingOnly, streaming: true)
        XCTAssertFalse(blocksOpening.contains { if case .code = $0 { return true }; return false })

        let partialFirstLine = "Intro\n```swift\nlet x = 1"
        let blocksPartial = MarkdownView.parse(partialFirstLine, streaming: true)
        XCTAssertFalse(blocksPartial.contains { if case .code = $0 { return true }; return false })

        let firstLineComplete = "Intro\n```swift\nlet x = 1\n"
        let blocksReady = MarkdownView.parse(firstLineComplete, streaming: true)
        XCTAssertTrue(blocksReady.contains { if case .code = $0 { return true }; return false })
    }

    // MARK: - Color Math, Decode Stand-Ins, Pixel Glyphs, and Rose Geometry

    func testOKLabRoundtripAndEaseOut() {
        let sample = StreamColorMath.RGB(r: 0.25, g: 0.55, b: 0.85)
        let roundtrip = StreamColorMath.oklabToSRGB(StreamColorMath.srgbToOKLab(sample))
        XCTAssertEqual(roundtrip.r, sample.r, accuracy: 0.002)
        XCTAssertEqual(roundtrip.g, sample.g, accuracy: 0.002)
        XCTAssertEqual(roundtrip.b, sample.b, accuracy: 0.002)

        XCTAssertEqual(StreamColorMath.easeOut(0), 0, accuracy: 1e-6)
        XCTAssertEqual(StreamColorMath.easeOut(1), 1, accuracy: 1e-6)
        // Ease-out (0, 0, 0.2, 1) rises steeply past 0.5 well before x = 0.5.
        XCTAssertGreaterThan(StreamColorMath.easeOut(0.3), 0.5)
    }

    func testDecodeStandInsRespectWidthClasses() {
        let narrowAllowed = Set("il1!:;|.")
        let wideAllowed = Set("acenorsuvxz0235689=+*")

        for pos in 0..<20 {
            let narrow = StreamColorMath.decodeStandIn(for: "i", position: pos, tick: 3)
            XCTAssertNotNil(narrow)
            XCTAssertTrue(narrowAllowed.contains(narrow!))

            let wide = StreamColorMath.decodeStandIn(for: "w", position: pos, tick: 3)
            XCTAssertNotNil(wide)
            XCTAssertTrue(wideAllowed.contains(wide!))

            let cjk = StreamColorMath.decodeStandIn(for: "猫", position: pos, tick: 3)
            XCTAssertNotNil(cjk)
            XCTAssertTrue(StreamColorMath.isCJK(cjk!))
        }
        XCTAssertNil(StreamColorMath.decodeStandIn(for: " ", position: 0, tick: 0))
    }

    func testPixelGlyphMaskProducesSolidBlocks() {
        let mask = StreamPixelGlyphs.mask(for: "A", fontSize: 16, monospaced: false, blockPoints: 3)
        XCTAssertFalse(mask.blocks.isEmpty)
    }

    func testRoseCurveCoordinates() {
        let center = CGPoint(x: 32, y: 32)
        let p0 = RoseWaitView.rosePoint(theta: 0, center: center, radius: 26)
        XCTAssertEqual(p0.x, 58, accuracy: 0.01)
        XCTAssertEqual(p0.y, 32, accuracy: 0.01)

        // At θ = π/6, cos(3θ) = cos(π/2) = 0 -> origin.
        let pZero = RoseWaitView.rosePoint(theta: .pi / 6, center: center, radius: 26)
        XCTAssertEqual(pZero.x, 32, accuracy: 0.01)
        XCTAssertEqual(pZero.y, 32, accuracy: 0.01)
    }

    func testSoftEdgeThoughtSettlesDuringMidTurnPauseAndAfterTranslation() {
        let pacer = StreamPacer(style: .thought)
        var t: CFTimeInterval = 300.0
        let dt = 1.0 / 60.0

        // Stream an English Gemini thought while turn is still running (`streaming: true`).
        let english = "Parsing logic needs robust handling for nested response structures before falling back."
        pacer.update(text: english, streaming: true, reducedMotion: false, now: t)

        // Advance ~1.5s while the stream pauses before the next tool call.
        for _ in 0..<90 {
            t += dt
            pacer.step(now: t, dt: dt)
        }
        XCTAssertEqual(pacer.shownCount, english.count)
        // Trailing characters must NOT freeze faded while waiting for the next tool call.
        XCTAssertTrue(pacer.isRangeSettled(start: 0, count: english.count, effect: .softEdge, now: t))

        // On-device translation replaces the English text with shorter Chinese while `streaming` is still true.
        let chinese = "解析逻辑需要对嵌套响应结构进行稳健处理，确保准确跟踪活动任务与终止任务。"
        t += 0.1
        pacer.update(text: chinese, streaming: true, reducedMotion: false, now: t)
        for _ in 0..<30 {
            t += dt
            pacer.step(now: t, dt: dt)
        }
        XCTAssertEqual(pacer.shownCount, chinese.count)
        XCTAssertTrue(pacer.isRangeSettled(start: 0, count: chinese.count, effect: .softEdge, now: t))

        // Appending a brand new paragraph later must give the new suffix fresh birth times without re-animating the prefix.
        let extended = chinese + "\n继续检查剩余边界条件。"
        let appendTime = t + 0.5
        t = appendTime
        pacer.update(text: extended, streaming: true, reducedMotion: false, now: t)
        t += dt
        pacer.step(now: t, dt: dt)
        XCTAssertTrue(pacer.isRangeSettled(start: 0, count: chinese.count, effect: .softEdge, now: t))
        if let newBorn = pacer.birthTime(forCharOffset: chinese.count) {
            XCTAssertGreaterThanOrEqual(newBorn, appendTime)
        }
        pacer.stop()
    }
}
