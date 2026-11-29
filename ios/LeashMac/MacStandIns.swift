import SwiftUI

// The iPhone-only parts the shared model talks to, as they are on a Mac: absent. There is no Lock Screen, Dynamic
// Island or watch to feed, no suspension to hold off, and no Taptic Engine. Same names and calls as the iOS types
// (LiveActivityController, WatchRelay, BackgroundAudio, Haptics), so the shared code reads the same on both.

@MainActor
final class LiveActivityController {
    enum Note { case allowed, denied, alreadyAnswered, unreachable, failed }

    init(model: AppModel) {}

    func turnStarted(_ s: ChatStore) {}
    func turnAborted(_ sid: String) {}
    func turnChanged(_ sid: String, running: Bool, stopReason: String?, startedAt: Date?) {}
    func follows(_ sid: String) -> Bool { false }
    func conversationOpened(_ sid: String) {}
    func requestArrived(_ req: PendingRequest, alerted: Bool = false) {}
    func setNeedsUpdate(immediate: Bool = false, force: Bool = false) {}
    func reconcile() {}
    func sessionsRefreshed() {}
    func show(_ note: Note) {}
    func flushNow() async {}
}

@MainActor
final class WatchRelay {
    static let shared = WatchRelay()
    func setNeedsPush() {}
}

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
