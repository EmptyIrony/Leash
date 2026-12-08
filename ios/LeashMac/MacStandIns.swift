import SwiftUI

// The iPhone-only parts the shared model talks to, as they are on a Mac: absent. There is no suspension to hold off
// and no Taptic Engine. Same names and calls as the iOS types (BackgroundAudio, Haptics), so the shared code reads the
// same on both.

@MainActor
final class BackgroundAudio {
    var isOn: Bool { false }
    var isPlaying: Bool { false }
    func set(_ on: Bool) {}
}

@MainActor
enum Haptics {
    enum Style { case light, medium, heavy, soft, rigid }

    static func impact(_ style: Style, intensity: CGFloat = 1) {}
    static func selection() {}
    static func success() {}
    static func warning() {}
    static func error() {}
}
