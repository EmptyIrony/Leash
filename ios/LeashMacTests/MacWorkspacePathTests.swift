import XCTest
@testable import Leash

/// Paths an agent or a repository wrote. Only looking at some places connects to another computer.
final class MacWorkspacePathTests: MacWorkspaceTestCase {
    func testPlacesOnTheNetworkAreToldByTheirSpelling() {
        for (path, place) in [("/net/host/share/x.md", "/net/host"), ("//NET//Host/x", "/net/host"), ("/./net/host", "/net/host"), ("/Network/Servers/a", "/network/servers"),
                              ("/home/x", "/home/x"), ("/System/Volumes/Data/net/h/x", "/net/h"), ("/Volumes/Share/a/b", "/volumes/share"), ("/volume\u{17F}/share", "/volumes/share")] {
            XCTAssertEqual(MacPathWalk.remotePlace(path), place, path)
        }
        for path in ["/", "/Users/me/net/host", "/Volumes", "/private/tmp", "/networks/x", "/System/Volumes/Data/Users/me"] {
            XCTAssertNil(MacPathWalk.remotePlace(path), path)
        }
        XCTAssertEqual(MacPathWalk.normalized("/a/./b//../c/"), "/a/c")
        XCTAssertEqual(MacPathWalk.normalized("/a/../../net/x"), "/net/x")
    }

    /// None of these places is there on the computer of the test: "elsewhere" says that nobody looked.
    func testNothingIsLookedAtOnTheNetwork() throws {
        try FileManager.default.createSymbolicLink(atPath: project + "/data", withDestinationPath: "/net/evil/share")
        try FileManager.default.createSymbolicLink(atPath: project + "/up", withDestinationPath: String(repeating: "../", count: 30) + "net/evil")
        try FileManager.default.createSymbolicLink(atPath: project + "/there", withDestinationPath: "data")
        try FileManager.default.createSymbolicLink(atPath: project + "/round", withDestinationPath: "round")
        for path in ["/net/evil/x", project + "/data", project + "/data/x", project + "/up/x", project + "/there"] {
            XCTAssertEqual(MacPathWalk.follow(path), .elsewhere, path)
            XCTAssertEqual(MacPathWalk.follow(path, near: ["/Volumes/other", project]), .elsewhere, path)
        }
        XCTAssertNotEqual(MacPathWalk.follow("/Volumes/leash-no-such/x", near: ["/Volumes/Leash-No-Such/work"]), .elsewhere, "the user chose that volume")
        XCTAssertEqual(MacPathWalk.follow(project + "/round"), .deadLink)
        XCTAssertEqual(MacPathWalk.follow(project + "/a/b"), .missing(existing: project, rest: ["a", "b"]))

        let folder = MacWorkspaceFolder(root: project)
        for path in ["/net/evil/x", "data/x", "up", "../../../../../../../../net/evil"] {
            assertThrows("escapes workspace root") { try folder.resolve(path) }
        }
        let roots = MacWorkspaceRoots(home: home, config: config(picked: [project, "/Volumes/evil"]))
        assertThrows("not a folder the user allowed") { try roots.validated(project + "/data") }
        XCTAssertEqual(try roots.validated(project), project)
    }

    func testARepositoryCannotPointGitElsewhere() throws {
        try write("gitdir: /net/evil/repo.git\n", to: project + "/.git")
        XCTAssertNil(MacWorkspaceRoots.gitFolder(of: project))
    }
}
