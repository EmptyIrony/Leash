import XCTest
@testable import Leash

/// Commands in the background: the cases of DesktopLocalCommandsTest, and that no worktree goes while one works in it.
final class MacWorkspaceCommandsTests: MacWorkspaceTestCase {
    private func start(_ command: String, conversation: String? = "a", timeoutMs: Double = 60_000, in folder: String? = nil,
                       cancel: MacCancelToken = MacCancelToken()) throws -> WorkspaceCommandState {
        try commands.start(bashArgs(command, timeoutMs: timeoutMs, background: true), conversation: conversation, in: folder ?? project, shell: MacWorkspaceShell(path: path), cancel: cancel)
    }

    private func look(_ id: String, waitMs: Double = 20_000, conversation: String? = "a", cancel: MacCancelToken = MacCancelToken()) throws -> WorkspaceCommandState {
        try commands.look(commandArgs(id, waitMs: waitMs), conversation: conversation, cancel: cancel)
    }

    private func stop(_ id: String, conversation: String? = "a") throws -> WorkspaceCommandState {
        try commands.stop(commandArgs(id), conversation: conversation, cancel: MacCancelToken())
    }

    private func marker(_ seconds: Int) -> String { "sleep \(seconds).\(UInt16.random(in: 1000...9999))" }

    func testACommandGoesOnAfterTheCallAndCanBeWaitedFor() throws {
        let state = try within(2) { try start("echo one; sleep 0.6; echo two >&2; exit 3") }
        XCTAssertTrue(state.running)
        let end = try look(state.id)
        XCTAssertEqual([end.running, end.stopped, end.timedOut], [false, false, false])
        XCTAssertEqual(end.exitCode, 3)
        XCTAssertEqual(end.tail, "one\ntwo\n")
        XCTAssertEqual(end.lines, 2)
        XCTAssertGreaterThan(end.runMs, 500)
        let file = try XCTUnwrap(commands.file(state.outputFile, of: "a"))
        XCTAssertEqual(try text(file), "one\ntwo\n")
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try mode(home.commandsPath), 0o700)
        XCTAssertFalse(file.contains(" "))
    }

    func testItBelongsToOneConversation() throws {
        let state = try start("true")
        XCTAssertNil(commands.file(state.outputFile, of: "b"))
        XCTAssertNil(commands.file(state.outputFile, of: nil))
        assertThrows("No command \(state.id)") { try look(state.id, conversation: "b") }
        assertThrows("No command \(state.id)") { try stop(state.id, conversation: "b") }
        assertThrows("this call names none") { try start("true", conversation: nil) }
        _ = try look(state.id)
        try FileManager.default.removeItem(atPath: state.outputFile)
        try FileManager.default.createSymbolicLink(atPath: state.outputFile, withDestinationPath: "/etc/passwd")
        XCTAssertNil(commands.file(state.outputFile, of: "a"), "a link in its place is not followed")
    }

    func testStoppingEndsWhatItStartedToo() throws {
        let state = try start("(sleep 1.5; touch late) & sleep 30")
        usleep(300_000)
        let end = try within(5) { try stop(state.id) }
        XCTAssertEqual([end.running, end.stopped, end.timedOut], [false, true, false])
        XCTAssertNil(end.exitCode)
        usleep(1_700_000)
        XCTAssertFalse(MacPath.hasEntry(project + "/late"))
    }

    func testItsTimeIsLimited() throws {
        let end = try look(try start("sleep 30", timeoutMs: 200).id)
        XCTAssertEqual([end.running, end.stopped, end.timedOut], [false, false, true])
    }

    func testWaitingCanBeCancelledAndTheCommandGoesOn() throws {
        let state = try start("sleep 30")
        let cancel = MacCancelToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { cancel.cancel() }
        assertThrows("cancelled") { try within(2) { try look(state.id, cancel: cancel) } }
        XCTAssertTrue(try look(state.id, waitMs: 0).running)
    }

    /// Switching off cancels the request and then stops the commands: one that starts in between must not stay.
    func testACommandWhoseRequestIsCancelledDoesNotStay() throws {
        let cancel = MacCancelToken()
        cancel.cancel()
        let marker = marker(71)
        assertThrows("cancelled") { try start(marker, cancel: cancel) }
        for _ in 0..<500 where !commands.isIdle { usleep(10_000) }
        XCTAssertFalse(try isRunning(marker))
    }

    func testEachConversationHasALimit() throws {
        for _ in 0..<8 { _ = try start("sleep 30") }
        assertThrows("(8 of this conversation, 8 on this computer)") { try start("true") }
        for _ in 0..<8 { _ = try start("sleep 30", conversation: "b") }
        assertThrows("(0 of this conversation, 16 on this computer)") { try start("true", conversation: "c") }
    }

    func testOldCommandsAreForgottenWithTheirFiles() throws {
        try write("old", to: home.commandsPath + "/old.txt")
        try write("new", to: home.commandsPath + "/new.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100_000)], ofItemAtPath: home.commandsPath + "/old.txt")
        let first = try start("true")
        XCTAssertFalse(MacPath.hasEntry(home.commandsPath + "/old.txt"))
        XCTAssertTrue(MacPath.hasEntry(home.commandsPath + "/new.txt"))
        _ = try look(first.id)
        for _ in 0..<40 { _ = try look(try start("true").id) }
        assertThrows("No command") { try look(first.id) }
        XCTAssertFalse(MacPath.hasEntry(first.outputFile))
    }

    func testAFolderThatIsTakenBackEndsItsCommands() throws {
        let state = try start("sleep 30")
        commands.stop { $0 != project }
        XCTAssertTrue(try look(state.id, waitMs: 300).running)
        commands.stop { $0 == project }
        XCTAssertTrue(try look(state.id).stopped)
    }

    /// The text of one that keeps `folder` from being merged or removed.
    private func working(in folder: String) -> String? { commands.whileNothingRuns(in: folder) { nil } busy: { $0 } }

    func testWhatACommandLeavesRunningCountsForItsFolder() throws {
        let markers = (0..<4).map { marker(80 + $0) }
        // holds the output open; does not; is gone before its shell; has left its shell's group
        let left = ["\(markers[0]) &", "\(markers[1]) >/dev/null 2>&1 &", "(\(markers[2]) >/dev/null 2>&1 &) &",
                    "perl -MPOSIX -e 'setsid; exec \"\(markers[3]) >/dev/null 2>&1\"' & sleep 0.5"]
        let ends: [(String) throws -> Void] = [
            { [self] in XCTAssertFalse(try stop($0).stopped, "the command itself had ended") }, { [self] _ in commands.stop { $0 == project } },
            { [self] _ in commands.stopAll() }, { [self] in _ = try stop($0) },
        ]
        for ((command, marker), end) in zip(zip(left, markers), ends) {
            let state = try start(command)
            XCTAssertEqual(try look(state.id).exitCode, 0, command)
            XCTAssertTrue(try isRunning(marker), command)
            XCTAssertEqual(working(in: home.path), command)
            XCTAssertNil(working(in: project + "/other"), command)
            XCTAssertFalse(commands.isIdle, command)
            commands.stop { $0 != project }
            usleep(100_000)
            XCTAssertNotNil(working(in: project), "another folder's end is not its own: \(command)")
            try end(state.id)
            for _ in 0..<500 where !commands.isIdle { usleep(10_000) }
            XCTAssertNil(working(in: project), command)
            XCTAssertFalse(try isRunning(marker), command)
        }
        let quick = try start("sleep 0.2 &")
        _ = try look(quick.id)
        usleep(400_000)
        XCTAssertNil(working(in: project), "what has ended by itself does not count")
    }

    func testAVeryLongOutputKeepsItsStartAndItsEnd() throws {
        let file = home.path + "/out.txt"
        let output = try MacOutputFile(file, limit: 100_000)
        for _ in 0..<3000 { output.add(Data((String(repeating: "中", count: 33) + "\r\n").utf8)) }
        output.add(Data("the\0 end".utf8))
        XCTAssertEqual(output.end(9), "the end", "a line that is not complete is shown too")
        output.finish()
        let written = try text(file)
        XCTAssertTrue(written.hasPrefix(String(repeating: "中", count: 33) + "\n中"))
        XCTAssertTrue(written.hasSuffix("\nthe end"))
        XCTAssertTrue(written.contains("[\(output.counts.leftOut) bytes left out]"))
        XCTAssertLessThan(written.utf8.count, 100_000 + 64 * 1024 + 100)
        XCTAssertEqual(written.filter { $0 == "\n" }.count, output.counts.lines)
        XCTAssertFalse(written.contains("\u{FFFD}"))
        XCTAssertThrowsError(try MacOutputFile(file), "never over another file")
    }

    func testALineWithoutAnEndIsCutBetweenCharacters() throws {
        let output = try MacOutputFile(home.path + "/line.txt")
        let bytes = Data(String(repeating: "中", count: 10_000).utf8)
        for from in stride(from: 0, to: bytes.count, by: 1000) { output.add(bytes[from..<min(from + 1000, bytes.count)]) }
        output.finish()
        XCTAssertEqual(try text(home.path + "/line.txt"), String(repeating: "中", count: 10_000))
    }

    // MARK: worktrees

    func testAWorktreeStaysWhileACommandWorksInIt() async throws {
        try git("init", in: project)
        try git("commit", "--allow-empty", "-m", "one", in: project)
        let roots = MacWorkspaceRoots(home: home, config: config(picked: [project]))
        func ask(_ op: String, _ args: [String]) throws -> [String: Any] {
            let answer = try MacLocalWorktree(roots: roots, path: path, commands: commands, cancel: MacCancelToken()).execute(payload: ["op": op, "args": args])
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
        }
        let tree = try XCTUnwrap(try ask("create", [project, "p1", "t1", "leash/t1"])["path"] as? String)
        let state = try start("sleep 30\ntrue", in: tree)
        for (op, args, what) in [("merge", [project, tree, "leash/t1"], "merged"), ("remove", [project, tree, "leash/t1", "main", "", "force"], "removed")] {
            let refused = try ask(op, args)
            XCTAssertEqual(refused[what] as? Bool, false)
            XCTAssertEqual(refused["reason"] as? String, "busy")
            XCTAssertEqual(refused["message"] as? String, "sleep 30 true")
        }
        XCTAssertTrue(MacPath.isFolder(tree))
        XCTAssertTrue(try look(state.id, waitMs: 0).running)

        try commands.whileNothingRuns(in: project + "/other") {
            assertThrows("being merged or removed") { try start("true", in: project + "/other/sub") }
            _ = try look(try start("true", in: project).id)
        } busy: { XCTFail("\($0) does not run there") }
        _ = try stop(state.id)
        let left = try start("sleep 30 &", in: tree)
        _ = try look(left.id)
        XCTAssertEqual(try ask("merge", [project, tree, "leash/t1"])["message"] as? String, "sleep 30 &")
        _ = try stop(left.id)
        XCTAssertEqual(try ask("merge", [project, tree, "leash/t1"])["removed"] as? Bool, true)
        XCTAssertFalse(MacPath.hasEntry(tree))
    }
}
