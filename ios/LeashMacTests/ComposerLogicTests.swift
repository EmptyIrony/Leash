import XCTest
@testable import Leash

final class ComposerLogicTests: XCTestCase {
    func testVoiceButtonWhileIdle() {
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: false, draft: ""))
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: false, draft: "  \n "))
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: false, draft: "hello"))
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: false, draft: "", recording: true))
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: false, draft: "hello", recording: true))
    }

    func testVoiceButtonWhileRunning() {
        // Empty or whitespace-only text (including with a picture or file attached): voice button stays visible.
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: true, draft: ""))
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: true, draft: "  \t\n"))
        XCTAssertTrue(ComposerLogic.hasDraft("", hasAttachments: true))

        // Typed non-blank text (alone or with attachments): voice button hides when not recording.
        XCTAssertFalse(ComposerLogic.showsVoiceButton(running: true, draft: "caption"))
        XCTAssertTrue(ComposerLogic.hasDraft("caption", hasAttachments: true))

        // Active capture keeps the voice button visible even once spoken text enters the draft.
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: true, draft: "", recording: true))
        XCTAssertTrue(ComposerLogic.showsVoiceButton(running: true, draft: "caption", recording: true))
    }

    func testVoiceButtonHiddenInShellAndSideQuestionModes() {
        XCTAssertFalse(ComposerLogic.showsVoiceButton(running: false, draft: "!ls", isShell: true))
        XCTAssertFalse(ComposerLogic.showsVoiceButton(running: true, draft: "!ls", isShell: true, recording: true))
        XCTAssertFalse(ComposerLogic.showsVoiceButton(running: false, draft: "/btw hi", isBtw: true))
        XCTAssertFalse(ComposerLogic.showsVoiceButton(running: true, draft: "/btw hi", isBtw: true, recording: true))
    }

    func testHasDraftCountsTextOrAttachments() {
        XCTAssertFalse(ComposerLogic.hasDraft("", hasAttachments: false))
        XCTAssertFalse(ComposerLogic.hasDraft(" \n ", hasAttachments: false))
        XCTAssertTrue(ComposerLogic.hasDraft("hi", hasAttachments: false))
        XCTAssertTrue(ComposerLogic.hasDraft("", hasAttachments: true))
        XCTAssertTrue(ComposerLogic.hasDraft("hi", hasAttachments: true))
    }
}
