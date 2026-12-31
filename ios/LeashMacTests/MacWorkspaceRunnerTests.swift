import XCTest
@testable import Leash

/// Commands that used to hang the local workspace: a full pipe, a child left behind, a cancel nobody heard.
final class MacWorkspaceRunnerTests: MacWorkspaceTestCase {
    private func run(_ command: MacProcessRunner.Command, cancel: MacCancelToken = MacCancelToken()) throws -> MacProcessRunner.Output {
        try MacProcessRunner.run(command, cancel: cancel)
    }

    func testBothOutputsAndTheExitCode() throws {
        let done = try run(command("echo out; echo err >&2; exit 3"))
        XCTAssertEqual(done.stdout.text, "out\n")
        XCTAssertEqual(done.stderr.text, "err\n")
        XCTAssertEqual(done.exitCode, 3)
        XCTAssertFalse(done.stdout.truncated || done.stderr.truncated || done.timedOut || done.cancelled)
    }

    func testMuchOnStderrDoesNotBlock() throws {
        let done = try within(5) { try run(command("head -c 1000000 /dev/zero | tr '\\0' e >&2; echo end", cap: 1000)) }
        XCTAssertEqual(done.exitCode, 0)
        XCTAssertEqual(done.stdout.text, "end\n")
        XCTAssertEqual(done.stderr.data.count, 1000)
        XCTAssertTrue(done.stderr.truncated)
    }

    func testATextForItsStdinIsReadToItsEnd() throws {
        var command = command("cat", cap: 2_000_000)
        command.input = Data(repeating: 65, count: 1_000_000)
        XCTAssertEqual(try within(5) { try run(command) }.stdout.data, command.input)
        command.input = Data()
        XCTAssertEqual(try within(5) { try run(command) }.exitCode, 0)
    }

    func testAChildLeftBehindDoesNotHoldTheCall() throws {
        let marker = "sleep 61.\(UInt16.random(in: 1000...9999))"
        let done = try within(4) { try run(command("\(marker) & echo x")) }
        XCTAssertEqual(done.exitCode, 0)
        XCTAssertEqual(done.stdout.text, "x\n")
        XCTAssertTrue(done.stdout.truncated, "its output may go on")
        XCTAssertTrue(try isRunning(marker), "a server started with & lives on")
        _ = try run(command("pkill -f '\(marker)'"))
    }

    func testAChildLeftBehindCanGoOnWriting() throws {
        _ = try run(command("(sleep 1.5; echo late; echo late; echo written > done.txt) & echo x"))
        for _ in 0..<40 where !MacPath.hasEntry(project + "/done.txt") { usleep(100_000) }
        XCTAssertTrue(MacPath.hasEntry(project + "/done.txt"))
    }

    func testTheTimeLimitEndsTheWholeGroup() throws {
        let marker = "sleep 62.\(UInt16.random(in: 1000...9999))"
        let done = try within(4) { try run(command("\(marker) & \(marker); echo never", timeout: 0.3)) }
        XCTAssertTrue(done.timedOut)
        XCTAssertNil(done.exitCode)
        XCTAssertFalse(try isRunning(marker))
    }

    /// `setsid` is no command on a Mac.
    private func leavingTheGroup(_ command: String) -> String { "perl -e 'use POSIX; setsid(); exec @ARGV' \(command)" }

    func testTheTimeLimitEndsWhatHasLeftTheGroup() throws {
        let marker = "sleep 67.\(UInt16.random(in: 1000...9999))"
        let stubborn = home.path + "/stubborn"
        try write("#!/bin/sh\ntrap '' TERM\n\(marker)\n\(marker)\n", to: stubborn, mode: 0o755)
        let done = try within(6) { try run(command("\(leavingTheGroup(stubborn)) >/dev/null 2>&1 & \(leavingTheGroup(marker)) & sleep 60", timeout: 1)) }
        XCTAssertTrue(done.timedOut)
        XCTAssertFalse(try isRunning(marker))
        XCTAssertFalse(try isRunning(stubborn))
    }

    func testAnMcpServerThatIsDoneTakesWhatLeftItsGroupAlong() throws {
        let marker = "sleep 68.\(UInt16.random(in: 1000...9999))"
        let talk = MacProcessRunner.Talk(opening: Data()) { _ in .init(done: true) }
        _ = try MacProcessRunner.run(command("\(leavingTheGroup(marker)) >/dev/null 2>&1 & sleep 0.3; echo answer; cat"), cancel: MacCancelToken(), talk: talk)
        for _ in 0..<50 where try isRunning(marker) { usleep(100_000) }
        XCTAssertFalse(try isRunning(marker))
    }

    func testAChildThatIgnoresSIGTERMIsKilled() throws {
        let marker = "sleep 0.05\(UInt16.random(in: 1000...9999))"
        let done = try within(5) { try run(command("trap '' TERM; echo up; while true; do \(marker); done", timeout: 0.3)) }
        XCTAssertTrue(done.timedOut)
        XCTAssertEqual(done.stdout.text, "up\n")
        XCTAssertFalse(try isRunning(marker))
    }

    func testCancelEndsAShellWithAChild() throws {
        let cancel = MacCancelToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancel.cancel() }
        let done = try within(4) { try run(command("sleep 63; echo never", timeout: 30), cancel: cancel) }
        XCTAssertTrue(done.cancelled)
        XCTAssertFalse(done.timedOut)
        XCTAssertNil(done.exitCode)
    }

    func testACancelBeforeTheStartStartsNothing() throws {
        let cancel = MacCancelToken()
        cancel.cancel()
        XCTAssertTrue(try run(command("touch started"), cancel: cancel).cancelled)
        XCTAssertFalse(MacPath.hasEntry(project + "/started"))
    }

    func testStdinIsEmpty() throws {
        let done = try within(3) { try run(command("cat; echo end")) }
        XCTAssertEqual(done.stdout.text, "end\n")
    }

    func testAMissingProgramIsAnError() {
        assertThrows("cannot start /no/such/program") {
            try run(.init(executable: "/no/such/program", environment: environment, timeout: 1))
        }
    }

    func testAChildThatDoesNotReadDoesNotKillTheApp() throws {
        let talk = MacProcessRunner.Talk(opening: Data(repeating: 65, count: 4_000_000)) { _ in .init() }
        let done = try within(5) { try MacProcessRunner.run(command("exec 0<&-; sleep 0.3; exit 7"), cancel: MacCancelToken(), talk: talk) }
        XCTAssertEqual(done.exitCode, 7)
    }

    func testNoFileOfTheAppReachesTheChild() throws {
        let fd = open(project, O_RDONLY)
        defer { close(fd) }
        // the pipes themselves are closed on exec as well
        let before = try run(command("ls /dev/fd | wc -l")).stdout.text
        let pipes = try (0..<5).map { _ in try MacChildProcess(command("sleep 5"), keepsInput: true) }
        let after = try run(command("ls /dev/fd | wc -l")).stdout.text
        XCTAssertEqual(before, after)
        for child in pipes { child.signalAll(SIGKILL); _ = child.reap(within: 2) }
    }

    func testBlockingWorkLeavesTheSharedThreadsAlone() async throws {
        let command = command("sleep 1")
        async let busy: Void = withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<64 { group.addTask { _ = try await MacWorkerThread.run { try MacProcessRunner.run(command, cancel: MacCancelToken()) } } }
            try await group.waitForAll()
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let start = MacProcessRunner.now()
        await Task.detached {}.value
        XCTAssertLessThan(MacProcessRunner.now() - start, 0.5)
        try await busy
    }

    // MARK: PATH

    func testThePathComesFromTheLoginShell() throws {
        let shell = home.path + "/fake-shell"
        try write("#!/bin/sh\necho noise\nprintf '__LEASH_PATH__%s__LEASH_END__' '/nvm/bin:/usr/bin'\n", to: shell, mode: 0o755)
        let path = MacToolPath(home: home, base: environment, shell: shell)
        let folders = path.folders()
        XCTAssertEqual(folders.first, "/nvm/bin")
        XCTAssertEqual(folders.filter { $0 == "/usr/bin" }.count, 1)
        XCTAssertTrue(folders.contains("/opt/homebrew/bin"))
        XCTAssertTrue(folders.contains(home.path + "/.local/bin"))
        XCTAssertEqual(path.environment(["A": "b"])["A"], "b")
        XCTAssertTrue(try XCTUnwrap(path.environment()["PATH"]).hasPrefix("/nvm/bin:"))
    }

    func testAShellThatHangsCostsSecondsNotEverything() throws {
        let shell = home.path + "/slow-shell"
        try write("#!/bin/sh\ntrap '' TERM\nsleep 60\n", to: shell, mode: 0o755)
        let path = MacToolPath(home: home, base: environment, shell: shell)
        XCTAssertTrue(within(9) { path.folders() }.contains("/usr/bin"))
        XCTAssertNotNil(within(0.1) { path.find("ls") })
    }
}
