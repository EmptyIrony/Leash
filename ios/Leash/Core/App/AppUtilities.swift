import Foundation
#if os(iOS)
import UIKit
#endif

#if os(iOS)
/// Cached low-overhead haptics engine for iOS. Reuses persistent UIFeedbackGenerator instances to avoid
/// per-tap allocation/XPC overhead without calling speculative post-fire `.prepare()` (which would keep
/// the Taptic Engine LRA energized in standby for 1-2s after every tap).
@MainActor
enum Haptics {
    private static var cachedEnabled: Bool = {
        let initial = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                cachedEnabled = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true
            }
        }
        return initial
    }()

    private static let lightGen = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGen = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyGen = UIImpactFeedbackGenerator(style: .heavy)
    private static let softGen = UIImpactFeedbackGenerator(style: .soft)
    private static let rigidGen = UIImpactFeedbackGenerator(style: .rigid)
    private static let selectionGen = UISelectionFeedbackGenerator()
    private static let notificationGen = UINotificationFeedbackGenerator()

    static var enabled: Bool { cachedEnabled }

    private static func generator(for style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator {
        switch style {
        case .light: return lightGen
        case .medium: return mediumGen
        case .heavy: return heavyGen
        case .soft: return softGen
        case .rigid: return rigidGen
        @unknown default: return lightGen
        }
    }

    static func prepare(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard enabled, !IOSPowerPolicy.shared.isEcoMode else { return }
        generator(for: style).prepare()
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat = 1) {
        guard enabled else { return }
        generator(for: style).impactOccurred(intensity: intensity)
    }

    static func selection() {
        guard enabled else { return }
        selectionGen.selectionChanged()
    }

    static func success() {
        guard enabled else { return }
        notificationGen.notificationOccurred(.success)
    }

    static func warning() {
        guard enabled else { return }
        notificationGen.notificationOccurred(.warning)
    }

    static func error() {
        guard enabled else { return }
        notificationGen.notificationOccurred(.error)
    }
}
#endif
