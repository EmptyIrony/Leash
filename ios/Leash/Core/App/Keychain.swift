import Foundation
import OSLog
import Security

/// The app's secrets. A read can fail while the item is there: the user refuses it on a Mac, or an iPhone was not
/// unlocked since it started. That must never look like "there is none", and never lead to a write.
enum Keychain {
    enum Reading: Equatable {
        case value(String)
        case none
        case unreadable(OSStatus)
    }

    /// The Keychain itself, or a stand-in for it in tests.
    struct Items {
        var copy: (_ query: [String: Any]) -> (OSStatus, Data?) = { query in
            var out: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &out)
            return (status, out as? Data)
        }
        var add: (_ item: [String: Any]) -> OSStatus = { SecItemAdd($0 as CFDictionary, nil) }
        var update: (_ query: [String: Any], _ change: [String: Any]) -> OSStatus = { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) }
        var delete: (_ query: [String: Any]) -> OSStatus = { SecItemDelete($0 as CFDictionary) }
    }

    static var items = Items()
    static var defaults = UserDefaults.standard

    private static let disabledForTestHost = ProcessInfo.processInfo.arguments.contains("-leash-test-host")
    private static let log = Logger(subsystem: "Leash", category: "Keychain")

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key, kSecAttrService as String: "leash" + AppFolder.debugSuffix]
    }

    /// Call it for a change only. An empty value deletes the item.
    /// `fallback`: keep the value in UserDefaults when the Keychain refuses it (ad-hoc profiles without keychain
    /// entitlements). Not for secrets that can be typed in again.
    static func set(_ key: String, _ value: String, fallback: Bool = true) {
        guard !disabledForTestHost else { return }
        let item = query(key)
        guard !value.isEmpty else {
            _ = items.delete(item)
            defaults.removeObject(forKey: "kc." + key)
            return
        }
        let data = Data(value.utf8)
        func add() -> OSStatus {
            items.add(item.merging([kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]) { $1 })
        }
        var status = items.update(item, [kSecValueData as String: data])
        switch status {
        case errSecSuccess, errSecInteractionNotAllowed: break
        case errSecItemNotFound: status = add()
        default:
            // an item of another build that this one may not change: the new value takes its place
            _ = items.delete(item)
            status = add()
        }
        // Some ad-hoc profiles lack keychain entitlements; keep the app usable.
        if status != errSecSuccess, fallback { defaults.set(value, forKey: "kc." + key) }
        else { defaults.removeObject(forKey: "kc." + key) }
        if status != errSecSuccess { log.error("could not save \(key, privacy: .public): \(status)") }
    }

    static func read(_ key: String, fallback: Bool = true) -> Reading {
        guard !disabledForTestHost else { return .none }
        // there only since the Keychain refused it, so it is newer than what the Keychain may have
        if fallback, let kept = defaults.string(forKey: "kc." + key) { return .value(kept) }
        let (status, data) = items.copy(query(key).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 })
        switch status {
        case errSecSuccess: return data.flatMap { String(data: $0, encoding: .utf8) }.map(Reading.value) ?? .none
        case errSecItemNotFound, errSecMissingEntitlement: return .none
        default:
            log.error("could not read \(key, privacy: .public): \(status)")
            return .unreadable(status)
        }
    }

    /// Nil also when it cannot be read: only for a value that is not written back.
    static func get(_ key: String, fallback: Bool = true) -> String? {
        if case .value(let value) = read(key, fallback: fallback) { value } else { nil }
    }
}
