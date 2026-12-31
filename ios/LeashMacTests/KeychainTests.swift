import Security
import XCTest
@testable import Leash

/// Secrets survive a Keychain that does not answer. The Keychain here is a stand-in: the user's own is never touched.
@MainActor
final class KeychainTests: XCTestCase {
    private let fake = FakeKeychain()
    private let suite = AppFolder.name + ".keychain-tests"

    override func setUp() {
        super.setUp()
        Keychain.defaults = UserDefaults(suiteName: suite)!
        Keychain.defaults.removePersistentDomain(forName: suite)
        Keychain.items = fake.items
    }

    override func tearDown() {
        Keychain.items = Keychain.Items()
        Keychain.defaults.removePersistentDomain(forName: suite)
        Keychain.defaults = .standard
        super.tearDown()
    }

    func testNoItemIsNotAnItemThatCannotBeRead() {
        XCTAssertEqual(Keychain.read("token"), .none)
        fake.stored["token"] = "secret"
        XCTAssertEqual(Keychain.read("token"), .value("secret"))
        for no in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled] {
            fake.refusal["copy"] = no
            XCTAssertEqual(Keychain.read("token"), .unreadable(no))
            XCTAssertNil(Keychain.get("token"))
        }
        XCTAssertEqual(fake.calls, [], "reading writes nothing")
    }

    func testAnItemIsChangedInPlace() {
        Keychain.set("token", "one")
        Keychain.set("token", "two")
        XCTAssertEqual(fake.calls, ["update", "add", "update"])
        XCTAssertEqual(fake.stored["token"], "two")
        Keychain.set("token", "")
        XCTAssertNil(fake.stored["token"])
    }

    func testAValueTheKeychainRefusesIsKeptAndIsTheNewerOne() {
        fake.stored["token"] = "old"
        fake.refusal = ["update": errSecInteractionNotAllowed]
        Keychain.set("token", "new")
        XCTAssertEqual(fake.stored["token"], "old", "a locked Keychain is no reason to delete")
        XCTAssertEqual(Keychain.read("token"), .value("new"))
        fake.refusal = [:]
        Keychain.set("token", "newest")
        XCTAssertEqual(Keychain.read("token"), .value("newest"))
        XCTAssertNil(Keychain.defaults.string(forKey: "kc.token"))

        fake.refusal = ["update": errSecInteractionNotAllowed]
        Keychain.set("tailnetAuthKey", "key", fallback: false)
        XCTAssertNil(Keychain.defaults.string(forKey: "kc.tailnetAuthKey"), "not outside the Keychain")
    }

    func testANewValueReplacesAnItemOfAnotherBuild() {
        fake.stored["token"] = "old"
        fake.refusal = ["update": errSecAuthFailed]
        Keychain.set("token", "new")
        XCTAssertEqual(fake.stored["token"], "new")
        fake.refusal = ["update": errSecAuthFailed, "delete": errSecAuthFailed]
        Keychain.set("token", "newer")
        XCTAssertEqual(Keychain.read("token"), .value("newer"))
    }

    func testAStartWritesNothing() {
        fake.stored = ["tailnetAuthKey": "key", "tailnetControlURL": "https://headscale.example"]
        let readable = TailnetController()
        XCTAssertEqual(readable.authKey, "key")
        XCTAssertEqual(readable.controlURL, "https://headscale.example")
        for no in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled] {
            fake.refusal["copy"] = no
            let blind = TailnetController()
            XCTAssertEqual(blind.authKey, "")
            blind.authKey = ""   // the settings page saves what it shows
            blind.controlURL = ""
            fake.refusal = [:]
            blind.loadSettings()
            XCTAssertEqual(blind.authKey, "key", "read once it can be")
        }
        XCTAssertEqual(fake.calls, [])
        XCTAssertEqual(fake.stored.count, 2)
        readable.authKey = "another"
        XCTAssertEqual(fake.stored["tailnetAuthKey"], "another")
        XCTAssertEqual(fake.calls, ["update"])
    }

    func testATestModelLeavesTheKeychainAlone() {
        fake.stored["tailnetAuthKey"] = "key"
        XCTAssertEqual(TailnetController(persisting: false).authKey, "")
    }
}

private final class FakeKeychain {
    var stored: [String: String] = [:]
    var calls: [String] = []
    /// What it answers instead of doing it.
    var refusal: [String: OSStatus] = [:]

    var items: Keychain.Items {
        func key(_ q: [String: Any]) -> String { q[kSecAttrAccount as String] as? String ?? "" }
        func text(_ q: [String: Any]) -> String { String(decoding: q[kSecValueData as String] as? Data ?? Data(), as: UTF8.self) }
        return Keychain.Items(
            copy: { [self] q in
                if let no = refusal["copy"] { return (no, nil) }
                guard let value = stored[key(q)] else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, Data(value.utf8))
            },
            add: { [self] q in
                calls.append("add")
                if let no = refusal["add"] { return no }
                guard stored[key(q)] == nil else { return errSecDuplicateItem }
                stored[key(q)] = text(q)
                return errSecSuccess
            },
            update: { [self] q, change in
                calls.append("update")
                if let no = refusal["update"] { return no }
                guard stored[key(q)] != nil else { return errSecItemNotFound }
                stored[key(q)] = text(change)
                return errSecSuccess
            },
            delete: { [self] q in
                calls.append("delete")
                if let no = refusal["delete"] { return no }
                return stored.removeValue(forKey: key(q)) == nil ? errSecItemNotFound : errSecSuccess
            })
    }
}
