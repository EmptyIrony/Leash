import XCTest
@testable import Leash

/// What the Mac sidebar lists and in which order ↑ / ↓ go through it.
@MainActor
final class MacSidebarOutlineTests: XCTestCase {
    private typealias Outline = MacSidebarOutline

    private func conversation(_ id: String, _ agent: String = "claude", in folder: String = "/w/Leash", running: Bool = false, pending: Int = 0) -> SessionSummary {
        SessionSummary(id: id, agent: agent, cwd: folder, title: "Title of \(id)", updatedAt: nil, running: running, pendingCount: pending)
    }

    private func outline(_ sessions: [SessionSummary], query: String = "", agent: String? = nil, open: Set<String> = [], uncapped: Set<String> = [],
                         isHidden: (SessionSummary) -> Bool = { _ in false }) -> Outline {
        Outline(sessions: sessions, query: query, agent: agent, open: open, uncapped: uncapped, isHidden: isHidden) {
            Outline.FolderName(id: $0.cwd, title: $0.folderName)
        }
    }

    private var mixed: [SessionSummary] {
        [
            conversation("c1"), conversation("x1", "codex"), conversation("c-run", running: true),
            conversation("x-run", "codex", running: true), conversation("x-ask", "codex", running: true, pending: 1),
            conversation("g1", "agy", in: "/w/godot"), conversation("c2", in: "/w/godot"),
        ]
    }

    // MARK: the agent filter

    func testTheFilterHidesNeitherRequestsNorRunningConversations() {
        for agent in [nil, "claude", "codex", "agy", "nobody"] {
            let o = outline(mixed, agent: agent)
            XCTAssertEqual(o.needsYou.map(\.id), ["x-ask"], agent ?? "all")
            XCTAssertEqual(o.working.map(\.id), ["c-run", "x-run"], agent ?? "all")
        }
    }

    func testTheFilterNarrowsTheFolders() {
        let all = outline(mixed)
        XCTAssertEqual(all.folders.map(\.id), ["/w/Leash", "/w/godot"])
        XCTAssertEqual(all.folders.map { $0.items.map(\.id) }, [["c1", "x1"], ["g1", "c2"]])

        let claude = outline(mixed, agent: "claude")
        XCTAssertEqual(claude.folders.map { $0.items.map(\.id) }, [["c1"], ["c2"]])
        XCTAssertFalse(claude.filterIsEmpty)

        XCTAssertEqual(outline(mixed, agent: "agy").folders.map(\.id), ["/w/godot"], "a folder without a match goes")
    }

    func testAFilterThatLeavesNothingSaysSo() {
        let o = outline(mixed, agent: "nobody")
        XCTAssertTrue(o.folders.isEmpty)
        XCTAssertTrue(o.filterIsEmpty)
        XCTAssertFalse(o.isEmpty, "the running ones are still listed")
        XCTAssertFalse(outline([], agent: "claude").filterIsEmpty, "nothing was filtered out")
    }

    // MARK: folders

    func testAConversationIsListedOnce() {
        let o = outline(mixed, open: ["/w/Leash", "/w/godot"])
        let listed = o.needsYou + o.working + o.folders.flatMap(\.items)
        XCTAssertEqual(Set(listed.map(\.id)).count, mixed.count)
        XCTAssertEqual(listed.count, mixed.count)
    }

    func testAFolderShowsFiveAndTheRestOnDemand() {
        let many = (1...12).map { conversation("c\($0)") }
        let folded = outline(many).folders[0]
        XCTAssertFalse(folded.isOpen)

        let open = outline(many, open: ["/w/Leash"]).folders[0]
        XCTAssertTrue(open.isOpen)
        XCTAssertEqual(open.shown.map(\.id), ["c1", "c2", "c3", "c4", "c5"])
        XCTAssertEqual(open.hidden, 7)

        XCTAssertEqual(outline(many, open: ["/w/Leash"], uncapped: ["/w/Leash"]).folders[0].hidden, 0)
        XCTAssertEqual(outline(Array(many.prefix(7)), open: ["/w/Leash"]).folders[0].hidden, 0, "one or two more are shown, not hidden behind a row")
    }

    func testASearchOpensEveryFolderAndListsEveryMatch() {
        let many = (1...12).map { conversation("c\($0)") } + [conversation("z", in: "/w/godot")]
        let o = outline(many, query: " title of C ")
        XCTAssertEqual(o.folders.map(\.id), ["/w/Leash"])
        XCTAssertTrue(o.folders[0].isOpen)
        XCTAssertEqual(o.folders[0].shown.count, 12)
        XCTAssertEqual(outline(many, query: "godot").folders.map(\.id), ["/w/godot"], "a folder's name matches too")
    }

    func testHiddenConversationsAreInNoSection() {
        let o = outline(mixed, open: ["/w/Leash"]) { $0.agent == "codex" }
        XCTAssertTrue(o.needsYou.isEmpty)
        XCTAssertEqual(o.working.map(\.id), ["c-run"])
        XCTAssertEqual(o.folders[0].items.map(\.id), ["c1"])
    }

    // MARK: the keyboard

    func testTheKeyboardFollowsTheRowsOnScreen() {
        let rows = outline(mixed, open: ["/w/godot"]).rows(threads: ["t1"], projects: ["p1", "p2"])
        XCTAssertEqual(rows, [
            .home, .team, .usage,
            .needsYou("x-ask"),
            .thread("t1"),
            .projects, .project("p1"), .project("p2"),
            .working("c-run"), .working("x-run"),
            .conversation(folder: "/w/godot", id: "g1"), .conversation(folder: "/w/godot", id: "c2"),
        ])
    }

    func testAFoldedFolderIsNotWalkedThrough() {
        XCTAssertEqual(outline(mixed).rows(), [.home, .team, .usage, .needsYou("x-ask"), .projects, .working("c-run"), .working("x-run")])
    }

    func testStepsGoThroughHomeAndUsageAndStopAtTheEnds() {
        let rows = outline(mixed).rows(projects: ["p1"])
        XCTAssertEqual(Outline.neighbour(of: nil, step: 1, in: rows), .team, "nil is Home")
        XCTAssertEqual(Outline.neighbour(of: MacNavigation.teamTag, step: 1, in: rows), .usage)
        XCTAssertEqual(Outline.neighbour(of: MacNavigation.usageTag, step: 1, in: rows), .needsYou("x-ask"))
        XCTAssertEqual(Outline.neighbour(of: "x-ask", step: -1, in: rows), .usage)
        XCTAssertEqual(Outline.neighbour(of: MacNavigation.projectsTag, step: 1, in: rows), .project("p1"))
        XCTAssertEqual(Outline.neighbour(of: nil, step: -1, in: rows), .home)
        XCTAssertEqual(Outline.neighbour(of: "x-run", step: 1, in: rows), .working("x-run"))
    }

    func testAStepFromARowThatIsNotListedStartsAtTheTop() {
        let rows = outline(mixed).rows()
        XCTAssertEqual(Outline.neighbour(of: "g1", step: 1, in: rows), .home)
        XCTAssertEqual(Outline.neighbour(of: "g1", step: -1, in: rows), .home)
        XCTAssertNil(Outline.neighbour(of: nil, step: 1, in: []))
    }

    func testWalkingDownReachesEveryRow() {
        let rows = outline(mixed, open: ["/w/Leash", "/w/godot"]).rows(threads: ["t1"], projects: ["p1"])
        var at: Outline.Row = .home
        var seen: [Outline.Row] = [at]
        while let next = Outline.neighbour(of: at.tag, step: 1, in: rows), next != at {
            at = next
            seen.append(at)
        }
        XCTAssertEqual(seen, rows)
    }
}
