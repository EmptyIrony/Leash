import XCTest
@testable import Leash

/// The first start without the sandbox: everything the user had must be there, and the old place must stay as it was.
final class MacContainerMigrationTests: MacWorkspaceTestCase {
    private let id = "dev.leash.test"
    private var preferences: [String: Any] = [:]
    private var otherCopyIsOpen = false
    /// The app is killed before it has written this many preferences more.
    private var writesLeft = Int.max
    private var container: String { home.path + "/Library/Containers/\(id)/Data" }
    private var support: String { newHome.supportPath }
    private var newHome: MacLocalHome { MacLocalHome(path: home.path, bundleId: id) }

    private var migration: MacContainerMigration {
        MacContainerMigration(container: container, home: newHome, otherCopyIsOpen: { self.otherCopyIsOpen },
                              preferences: { self.preferences },
                              setPreference: { key, value in
                                  self.writesLeft -= 1
                                  if self.writesLeft >= 0 { self.preferences[key] = value }
                              })
    }

    private func migrate() -> MacContainerMigration.Outcome { migration.run() }

    private func writePreferences(_ values: [String: Any], in folder: String, changed: Date = Date()) throws {
        let file = "\(folder)/Library/Preferences/\(id).plist"
        try write("", to: file)
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0).write(to: URL(fileURLWithPath: file))
        try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: file)
    }

    private func snapshot(_ folder: String) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder) where !MacPath.isFolder(folder + "/" + path) {
            files[path] = try? Data(contentsOf: URL(fileURLWithPath: folder + "/" + path)) // nil for a link to nowhere
        }
        return files
    }

    private func fillContainer() throws {
        try writePreferences(["host": "100.1.2.3", "port": 8787, "installId": "old", "drafts": ["s1": "half a sentence"], "kc.token": "t",
                              "NSWindow Frame main": "0 0 1100 860 0 0 2560 1440 "], in: container)
        try write(#"[{"id":"m1","text":"unsent"}]"#, to: container + "/Library/Application Support/Outbox/outbox.json")
        try write("picture", to: container + "/Library/Application Support/Outbox/blob-1")
        try write("weights", to: container + "/Library/Application Support/Leash/Models/sensevoice-small/model.int8.onnx")
        try write("{}", to: container + "/.leash/desktop-workspace.json", mode: 0o600)
        try write("state", to: container + "/Library/Saved Application State/\(id).savedState/windows.plist")
        try write("huge", to: container + "/Library/Caches/x")
        // the container of an app is full of links back to the home folder
        try FileManager.default.createSymbolicLink(atPath: container + "/Downloads", withDestinationPath: home.path + "/Downloads")
    }

    func testEverythingComesAlongOnce() throws {
        try fillContainer()
        let before = try snapshot(container)
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(preferences["host"] as? String, "100.1.2.3")
        XCTAssertEqual(preferences["port"] as? Int, 8787)
        XCTAssertEqual(preferences["drafts"] as? [String: String], ["s1": "half a sentence"])
        XCTAssertEqual(preferences["kc.token"] as? String, "t")
        XCTAssertNotNil(preferences["NSWindow Frame main"])
        XCTAssertEqual(try text(support + "/Outbox/outbox.json"), #"[{"id":"m1","text":"unsent"}]"#)
        XCTAssertEqual(try text(support + "/Outbox/blob-1"), "picture")
        XCTAssertEqual(try text(support + "/Models/sensevoice-small/model.int8.onnx"), "weights")
        XCTAssertEqual(try mode(newHome.configPath), 0o600)
        XCTAssertEqual(try text(home.path + "/Library/Saved Application State/\(id).savedState/windows.plist"), "state")
        XCTAssertFalse(MacPath.hasEntry(home.path + "/Library/Caches"))
        XCTAssertFalse(MacPath.hasEntry(home.path + "/.leash"), "that is the bridge's")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path + "/Library/Application Support"), [id], "nothing where other copies look")
        XCTAssertEqual(try snapshot(container), before, "the old version finds everything as it was")

        // from now on the new home counts
        preferences["host"] = "100.9.9.9"
        try FileManager.default.removeItem(atPath: support + "/Outbox/outbox.json")
        XCTAssertEqual(migrate(), .doneBefore)
        XCTAssertEqual(preferences["host"] as? String, "100.9.9.9")
        XCTAssertFalse(MacPath.hasEntry(support + "/Outbox/outbox.json"))
    }

    func testWithoutAContainerNothingHappens() {
        preferences = ["host": "a"]
        XCTAssertEqual(migrate(), .nothingToMove)
        XCTAssertEqual(preferences["host"] as? String, "a")
        XCTAssertEqual(migrate(), .doneBefore)
    }

    func testLeftoversOfATestRunDoNotWin() throws {
        try fillContainer()
        // an unsandboxed build has run here, never set up, and later than the real app
        preferences = ["installId": "test", "projectsPaneWidth": 520]
        try writePreferences(preferences, in: home.path, changed: Date().addingTimeInterval(100))
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(preferences["installId"] as? String, "old")
        XCTAssertEqual(preferences["projectsPaneWidth"] as? Int, 520)
        let backup = support + "/preferences-before-migration.plist"
        let kept = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: backup)), format: nil) as? [String: Any]
        XCTAssertEqual(kept?["installId"] as? String, "test")
        XCTAssertEqual(kept?.count, 1)
    }

    func testNewerSettingsAreNotReplaced() throws {
        try fillContainer()
        preferences = ["host": "100.9.9.9"]
        try writePreferences(preferences, in: home.path, changed: Date().addingTimeInterval(100))
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(preferences["host"] as? String, "100.9.9.9")
        XCTAssertEqual(preferences["installId"] as? String, "old", "a gap is filled")
        XCTAssertFalse(MacPath.hasEntry(support + "/preferences-before-migration.plist"))
    }

    func testMessagesWaitingOnBothSidesAreKept() throws {
        try fillContainer()
        try write(#"[{"id":"m2","text":"newer"}]"#, to: support + "/Outbox/outbox.json")
        try write("mine", to: support + "/Models/sensevoice-small/model.int8.onnx")
        XCTAssertEqual(migrate(), .moved)
        let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: support + "/Outbox/outbox.json"))) as? [[String: Any]]
        XCTAssertEqual(rows?.compactMap { $0["id"] as? String }, ["m1", "m2"])
        XCTAssertEqual(try text(support + "/Models/sensevoice-small/model.int8.onnx"), "mine")
    }

    func testWhatTheOldAppSavesWhileItIsOpenComesAlongToo() throws {
        try fillContainer()
        otherCopyIsOpen = true
        XCTAssertEqual(migrate(), .otherCopyOpen)
        XCTAssertTrue(preferences.isEmpty)
        XCTAssertFalse(MacPath.hasEntry(support))
        try writePreferences(["host": "100.1.2.3", "drafts": ["s1": "a whole sentence"]], in: container)
        otherCopyIsOpen = false
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(preferences["drafts"] as? [String: String], ["s1": "a whole sentence"])
    }

    func testADevelopersBuildLeavesNothingThatCounts() throws {
        try fillContainer()
        preferences = ["host": "127.0.0.1"]
        migration.noteDevelopersBuild()
        try writePreferences(preferences, in: home.path, changed: Date().addingTimeInterval(100))
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(preferences["host"] as? String, "100.1.2.3")
        migration.noteDevelopersBuild()
        XCTAssertEqual(migrate(), .doneBefore)
    }

    func testARefusalIsNeverFinal() throws {
        try fillContainer()
        let library = container + "/Library"
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: library)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library) }
        try XCTSkipIf(FileManager.default.isReadableFile(atPath: library), "root reads everything")
        for _ in 0..<5 {
            guard case .incomplete(let failed) = migrate() else { return XCTFail("it cannot be read") }
            XCTAssertEqual(failed.map(\.part), [.everything])
        }
        XCTAssertNil(preferences["host"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library)
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(preferences["host"] as? String, "100.1.2.3")
    }

    func testTheUserCanLetTheRestGo() throws {
        try fillContainer()
        try write("not a list", to: support + "/Outbox/outbox.json")
        XCTAssertNotEqual(migrate(), .moved)
        migration.finish()
        XCTAssertEqual(migrate(), .doneBefore)
    }

    func testAKillWhileItWritesPreferences() throws {
        try fillContainer()
        let own: [String: Any] = ["host": "old test bridge", "port": 1, "installId": "test"]
        for cut in 0..<16 {
            try? FileManager.default.removeItem(atPath: support)
            preferences = own
            try writePreferences(own, in: home.path, changed: Date().addingTimeInterval(-100))
            writesLeft = cut
            _ = migrate()
            writesLeft = .max
            if cut > 0 { try writePreferences(preferences, in: home.path, changed: Date().addingTimeInterval(100)) }
            XCTAssertNotEqual(migrate(), .incomplete([]))
            XCTAssertEqual(preferences["host"] as? String, "100.1.2.3", "cut after \(cut)")
            XCTAssertEqual(preferences["port"] as? Int, 8787, "cut after \(cut)")
            XCTAssertEqual(preferences["installId"] as? String, "old", "cut after \(cut)")
            let backup = try Data(contentsOf: URL(fileURLWithPath: support + "/preferences-before-migration.plist"))
            let kept = try PropertyListSerialization.propertyList(from: backup, format: nil) as? [String: Any]
            XCTAssertEqual(kept?["host"] as? String, "old test bridge", "cut after \(cut)")
            XCTAssertEqual(kept?["port"] as? Int, 1, "cut after \(cut)")
        }
    }

    func testTheTailscaleNodeComesWholeOrNotAtAll() throws {
        try fillContainer()
        for name in ["tailscaled.state", "certs/a"] { try write("old", to: container + "/Library/Application Support/Tailnet/" + name) }
        try FileManager.default.createDirectory(atPath: support + "/Tailnet", withIntermediateDirectories: true)
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(try text(support + "/Tailnet/certs/a"), "old", "an empty folder is no node")

        preferences = [:]
        try FileManager.default.removeItem(atPath: support)
        try write("new", to: support + "/Tailnet/tailscaled.state")
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: support + "/Tailnet"), ["tailscaled.state"])
        XCTAssertEqual(try text(support + "/Tailnet/tailscaled.state"), "new")
    }

    func testOneBadFileDoesNotStopTheRest() throws {
        try fillContainer()
        try write("not a list", to: support + "/Outbox/outbox.json")
        guard case .incomplete(let failed) = migrate() else { return XCTFail("the outbox cannot be merged") }
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(preferences["host"] as? String, "100.1.2.3")
        XCTAssertEqual(try text(support + "/Outbox/outbox.json"), "not a list")
    }

    func testAnotherTryDoesNotBringBackWhatWasSent() throws {
        try fillContainer()
        let file = "\(container)/Library/Preferences/\(id).plist"
        try write("damaged", to: file)
        guard case .incomplete = migrate() else { return XCTFail("the preferences cannot be read") }
        try write("[]", to: support + "/Outbox/outbox.json")
        try writePreferences(["host": "100.1.2.3"], in: container)
        XCTAssertEqual(migrate(), .moved)
        XCTAssertEqual(preferences["host"] as? String, "100.1.2.3")
        XCTAssertEqual(try text(support + "/Outbox/outbox.json"), "[]")
    }

    func testATestNeverGetsTheUsersHome() {
        XCTAssertTrue(MacLocalHome.inUnitTests)
        XCTAssertNotEqual(MacLocalHome.user.path, FileManager.default.homeDirectoryForCurrentUser.path)
    }
}
