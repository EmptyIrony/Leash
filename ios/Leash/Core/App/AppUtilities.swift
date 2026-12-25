import Foundation
import Security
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

enum Keychain {
    private static let disabledForTestHost = ProcessInfo.processInfo.arguments.contains("-leash-test-host")

    /// `fallback`: keep the value in UserDefaults when the Keychain refuses it (ad-hoc profiles without keychain
    /// entitlements). Not for secrets that can be typed in again.
    static func set(_ key: String, _ value: String, fallback: Bool = true) {
        guard !disabledForTestHost else { return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key, kSecAttrService as String: "leash"]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { UserDefaults.standard.removeObject(forKey: "kc." + key); return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        // Some ad-hoc profiles lack keychain entitlements; keep the app usable.
        if status != errSecSuccess, fallback { UserDefaults.standard.set(value, forKey: "kc." + key) }
        else { UserDefaults.standard.removeObject(forKey: "kc." + key) }
    }
    static func get(_ key: String, fallback: Bool = true) -> String? {
        guard !disabledForTestHost else { return nil }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key, kSecAttrService as String: "leash",
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else {
            return fallback ? UserDefaults.standard.string(forKey: "kc." + key) : nil
        }
        return String(data: d, encoding: .utf8)
    }
}
