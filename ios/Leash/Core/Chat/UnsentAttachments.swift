import Foundation
import Observation

/// Pictures and files of a message not sent yet. They belong to the conversation, not to a composer: every composer on it
/// shows these same ones, and what arrives late (a photo still loading, a drop) lands here wherever the user is by then.
/// Kept while the app runs (`ChatStore.unsent`); never written to disk.
@Observable
@MainActor
final class UnsentAttachments {
    #if os(iOS)
    typealias Picture = IOSDraftImage
    #else
    typealias Picture = Data
    #endif

    var images: [Picture] = []
    /// Stored on the agent's host when the message goes out.
    var files: [PendingFile] = []

    var isEmpty: Bool { images.isEmpty && files.isEmpty }

    /// They went out with the message.
    func clear() {
        images = []
        files = []
    }

    /// How many there are, and whose: another conversation that has more is not one more attached here.
    struct Tally: Equatable {
        let owner: ObjectIdentifier
        let count: Int

        static func grew(_ old: Tally, _ new: Tally) -> Bool { old.owner == new.owner && new.count > old.count }
    }

    var tally: Tally { Tally(owner: ObjectIdentifier(self), count: images.count + files.count) }
}
