import Foundation
import XCTest
@testable import Leash

/// What is attached to a message not sent yet stays with its conversation (ChatStore.unsent).
@MainActor
final class UnsentAttachmentsTests: XCTestCase {
    private let picture = Data([1, 2, 3])
    private func file(_ name: String) -> PendingFile { PendingFile(name: name, data: Data(name.utf8)) }

    private func makeModel() -> AppModel {
        let model = AppModel(persisting: false)
        model.connection = .connected
        return model
    }

    func testEachConversationHasItsOwn() {
        let model = makeModel()
        let a = model.store(for: "a"), b = model.store(for: "b")
        a.unsent.images = [picture]
        a.unsent.files = [file("notes.txt")]
        XCTAssertTrue(b.unsent.isEmpty)
        b.unsent.files = [file("other.txt")]
        XCTAssertEqual(model.store(for: "a").unsent.images, [picture])
        XCTAssertEqual(model.store(for: "a").unsent.files.map(\.name), ["notes.txt"])
        XCTAssertEqual(model.store(for: "b").unsent.files.map(\.name), ["other.txt"])
        a.unsent.clear()
        XCTAssertTrue(a.unsent.isEmpty)
        XCTAssertFalse(b.unsent.isEmpty)
    }

    /// A conversation left long ago gives up its transcript (AppModel+Transcripts), not what the user put into it.
    func testTheyOutliveTheTranscript() {
        let model = makeModel()
        func visit(_ id: String) {
            let s = model.store(for: id)
            model.watch(s)
            s.reset(events: [["seq": 1, "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "answer"]]]])
            s.epoch = "e-\(id)"
            s.attached = true
            model.unwatch(s)
            model.detach(s)
        }
        visit("kept")
        model.store(for: "kept").unsent.images = [picture]
        for i in 0...AppModel.keptTranscripts { visit("other-\(i)") }
        XCTAssertFalse(model.store(for: "kept").hasTranscript)
        XCTAssertEqual(model.store(for: "kept").unsent.images, [picture])
    }

    /// The tap felt when something is attached: not when another conversation that has more comes on screen.
    func testOnlyOneMoreInTheSameConversationCounts() {
        let model = makeModel()
        let a = model.store(for: "a").unsent, b = model.store(for: "b").unsent
        let empty = a.tally
        a.images.append(picture)
        let one = a.tally
        a.files.append(file("notes.txt"))
        XCTAssertTrue(UnsentAttachments.Tally.grew(empty, one))
        XCTAssertTrue(UnsentAttachments.Tally.grew(one, a.tally))
        XCTAssertFalse(UnsentAttachments.Tally.grew(a.tally, one))
        XCTAssertFalse(UnsentAttachments.Tally.grew(b.tally, a.tally))
    }
}
