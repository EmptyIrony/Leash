import Foundation

/// Pure composer visibility and draft rules shared by the iOS dock and unit tests.
enum ComposerLogic {
    static func hasText(_ draft: String) -> Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func hasDraft(_ draft: String, hasAttachments: Bool) -> Bool {
        hasText(draft) || hasAttachments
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
        guard !isShell && !isBtw else { return false }
        return !(running && hasText(draft)) || recording
    }
}
