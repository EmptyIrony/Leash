import Security
import XCTest
@testable import Leash

/// The tests run in the app, and the installed app's data is a bundle id away. A process with the wrong one ends in the
/// app's first line (`MacDebugData.startUp`), before any test; these hold that line and every place to it.
@MainActor
final class MacDebugDataTests: XCTestCase {
    private let installed = "dev.leash.personal"

    func testTheTestsHaveTheirOwnIdentity() throws {
        let id = try XCTUnwrap(Bundle.main.bundleIdentifier)
        XCTAssertTrue(id.hasSuffix(".debug"), id)
        XCTAssertEqual(try AppFolder.support().lastPathComponent, id)
        XCTAssertEqual(MacLocalHome.user.bundleId, id)
        XCTAssertEqual(FetchedFile.temporaryRoot.lastPathComponent, "leash-files.debug")
        // written by the app's first line: it knew that this is a test run
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: id)?[MacDebugData.testsKey] as? Bool, true)
    }

    func testTheKeychainItemsAreNotTheInstalledApps() {
        var services: [String] = []
        func note(_ query: [String: Any]) { services.append(query[kSecAttrService as String] as? String ?? "") }
        Keychain.items = Keychain.Items(copy: { note($0); return (errSecItemNotFound, nil) }, add: { note($0); return errSecSuccess },
                                        update: { query, _ in note(query); return errSecItemNotFound }, delete: { note($0); return errSecSuccess })
        defer { Keychain.items = Keychain.Items() }
        _ = Keychain.read("token", fallback: false)
        Keychain.set("token", "a", fallback: false)
        Keychain.set("token", "", fallback: false)
        XCTAssertEqual(services, Array(repeating: "leash.debug", count: 4))
    }

    func testTheInstalledIdentityIsRefused() {
        func refused(_ id: String?, debug: Bool, tests: Bool) -> Bool { MacDebugData.refusal(bundleId: id, isDebug: debug, inUnitTests: tests) != nil }
        for tests in [true, false] {
            XCTAssertTrue(refused(installed, debug: true, tests: tests))
            XCTAssertTrue(refused(nil, debug: true, tests: tests))
            XCTAssertFalse(refused(installed + ".debug", debug: true, tests: tests))
        }
        XCTAssertTrue(refused(installed, debug: false, tests: true))
        XCTAssertTrue(refused(installed + ".debug", debug: false, tests: true), "its Keychain items are the installed app's")
        XCTAssertFalse(refused(installed, debug: false, tests: false), "the installed app itself")
    }
}
