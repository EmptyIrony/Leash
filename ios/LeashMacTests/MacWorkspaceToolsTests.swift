import XCTest
@testable import Leash

/// Read, Write, Edit and Bash on this Mac: the cases of DesktopLocalFileToolsTest and DesktopLocalShellTest, and what only
/// a Mac has.
final class MacWorkspaceToolsTests: MacWorkspaceTestCase {
    private func read(_ path: String, offset: Int = 1, limit: Int = 2000, maxBytes: Int = 100_000) throws -> WorkspaceReadResult {
        try decoded(tools().run(call(.read, read: readArgs(path, offset: offset, limit: limit, maxBytes: maxBytes))))
    }

    @discardableResult
    private func write(_ path: String, _ content: String) throws -> WorkspaceChangeResult {
        try decoded(tools().run(call(.write, write: WorkspaceWriteArgs(filePath: path, content: content))))
    }

    @discardableResult
    private func edit(_ path: String, _ old: String, _ new: String, all: Bool = false) throws -> WorkspaceChangeResult {
        try decoded(tools().run(call(.edit, edit: WorkspaceEditArgs(filePath: path, oldString: old, newString: new, replaceAll: all))))
    }

    private func bash(_ command: String, timeoutMs: Double = 20_000, maxBytes: Int = 30_000) throws -> WorkspaceBashResult {
        try decoded(tools().run(call(.bash, bash: bashArgs(command, timeoutMs: timeoutMs, maxBytes: maxBytes))))
    }

    // MARK: containment

    func testNothingOutsideTheRoot() throws {
        try write("secret", to: home.path + "/secret.txt")
        try write("other", to: home.path + "/project-two/a.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/link.txt", withDestinationPath: home.path + "/secret.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/dir", withDestinationPath: home.path)
        try FileManager.default.createSymbolicLink(atPath: project + "/dangling", withDestinationPath: home.path + "/not-there")
        for path in ["../secret.txt", "a/../../secret.txt", "link.txt", "dir/secret.txt", home.path + "/secret.txt", home.path + "/project-two/a.txt"] {
            assertThrows("escapes workspace root") { try read(path) }
            assertThrows("escapes workspace root") { try write(path, "x") }
            assertThrows("escapes workspace root") { try edit(path, "s", "x") }
            assertThrows("escapes workspace root") { try edit(path, "", "x") }
        }
        assertThrows("leads nowhere") { try write("dangling", "x") }
        assertThrows("escapes workspace root") { try write("dir/new/file", "x") }
        assertThrows("escapes workspace root") { try search.glob(globArgs("*", path: "dir")) }
        assertThrows("escapes workspace root") { try search.grep(grepArgs("s", path: "link.txt")) }
        XCTAssertEqual(try text(home.path + "/secret.txt"), "secret")
        XCTAssertFalse(MacPath.hasEntry(home.path + "/not-there"))
    }

    func testAbsolutePathsInsideTheRoot() throws {
        XCTAssertTrue(try write(project + "/a/b.txt", "x").created)
        XCTAssertEqual(try read(project + "/a/./b.txt").text, "x")
        XCTAssertFalse(try write("a/b.txt", "y").created)
    }

    func testACallWithoutItsArgumentsIsAnError() {
        assertThrows("no arguments") { try tools().run(call(.write, read: readArgs("a"))) }
    }

    // MARK: Read

    func testABigFileIsReadableToItsEnd() throws {
        try write((1...40_000).map { "line number \($0)" }.joined(separator: "\n"), to: project + "/big.txt")
        let end = try read("big.txt", offset: 39_999)
        XCTAssertEqual(end, WorkspaceReadResult(text: "line number 39999\nline number 40000", lines: 2, totalLines: 40_000, more: false, image: nil))
        let start = try read("big.txt", limit: 2)
        XCTAssertEqual(start, WorkspaceReadResult(text: "line number 1\nline number 2", lines: 2, totalLines: nil, more: true, image: nil))
        let past = try read("big.txt", offset: 50_000)
        XCTAssertEqual(past, WorkspaceReadResult(text: "", lines: 0, totalLines: 40_000, more: false, image: nil))
    }

    func testAReadStopsAtItsSizeWithWholeLines() throws {
        try write([String](repeating: String(repeating: "x", count: 100), count: 10).joined(separator: "\n"), to: project + "/wide.txt")
        let cut = try read("wide.txt", maxBytes: 350)
        XCTAssertEqual([cut.lines, cut.text.count], [3, 302])
        XCTAssertTrue(cut.more)
        let none = try read("wide.txt", maxBytes: 50)
        XCTAssertEqual(none, WorkspaceReadResult(text: "", lines: 0, totalLines: nil, more: true, image: nil))
    }

    func testTextIsReadWhateverItWasWrittenWith() throws {
        try write("a\r\nb\r\n", to: project + "/ab.txt")
        XCTAssertEqual(try read("ab.txt").text, "a\nb")
        try write("\u{FEFF}a", to: project + "/bom.txt")
        XCTAssertEqual(try read("bom.txt").text, "a")
        try (Data([0xFF, 0xFE]) + XCTUnwrap("数据\r\n2".data(using: .utf16LittleEndian))).write(to: URL(fileURLWithPath: project + "/utf16.txt"))
        XCTAssertEqual(try read("utf16.txt").text, "数据\n2")
        XCTAssertEqual(try search.grep(grepArgs("据")).lines.map(\.line), [1])
        try write("", to: project + "/empty.txt")
        XCTAssertEqual(try read("empty.txt"), WorkspaceReadResult(text: "", lines: 0, totalLines: 0, more: false, image: nil))
    }

    func testReadRefusesWhatIsNotText() throws {
        try write("a\0b", to: project + "/binary")
        assertThrows("Refusing to read binary file: binary") { try read("binary") }
        assertThrows("is a directory, not a file") { try read(".") }
        assertThrows("File does not exist: gone") { try read("gone") }
        XCTAssertEqual(mkfifo(project + "/fifo", 0o600), 0)
        assertThrows("not a regular file") { try within(1) { try read("fifo") } }
        assertThrows("not a regular file") { try write("fifo", "x") }
        FileManager.default.createFile(atPath: project + "/huge", contents: nil)
        XCTAssertEqual(truncate(project + "/huge", 17 * 1024 * 1024), 0)
        assertThrows("too large to read") { try read("huge") }
    }

    func testAPictureComesAsAPicture() throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 1])
        try bytes.write(to: URL(fileURLWithPath: project + "/shot.png"))
        XCTAssertEqual(try read("shot.png").image, WorkspaceImage(mimeType: "image/png", data: bytes.base64EncodedString()))
        try (bytes + Data(count: 3_600_000)).write(to: URL(fileURLWithPath: project + "/huge.png"))
        assertThrows("too large to look at") { try read("huge.png") }
        try write("plain", to: project + "/plain.png")
        XCTAssertNil(try read("plain.png").image)
    }

    // MARK: Write, Edit

    func testAFileKeepsItsMode() throws {
        for mode in [0o755, 0o600, 0o644] {
            try write("#!/bin/sh\necho a\n", to: project + "/run", mode: mode)
            try write("run", "#!/bin/sh\necho b\n")
            XCTAssertEqual(try self.mode(project + "/run"), mode)
            try edit("run", "echo b", "echo c")
            XCTAssertEqual(try self.mode(project + "/run"), mode)
        }
        XCTAssertEqual(try text(project + "/run"), "#!/bin/sh\necho c\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project), ["run"], "no temporary file is left")
    }

    func testWriteThroughALinkInsideTheRootKeepsTheLink() throws {
        try write("old", to: project + "/real.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/link.txt", withDestinationPath: "real.txt")
        try write("link.txt", "new")
        XCTAssertEqual(try text(project + "/real.txt"), "new")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: project + "/link.txt"), "real.txt")
    }

    func testEditKeepsCRLF() throws {
        let file = project + "/dos.txt"
        try write("one\r\ntwo\r\nthree\r\n", to: file)
        XCTAssertEqual(try edit("dos.txt", "one\ntwo", "1\n2\n2b"), WorkspaceChangeResult(created: false, replaced: 1, warning: nil))
        XCTAssertEqual(try text(file), "1\r\n2\r\n2b\r\nthree\r\n")
        try edit("dos.txt", "three", "3\r\n4\n5")
        XCTAssertEqual(try text(file), "1\r\n2\r\n2b\r\n3\r\n4\r\n5\r\n")
    }

    func testEditWantsOneMatchOrAll() throws {
        try write("a b a", to: project + "/f")
        assertThrows("Found 2 matches of the string to replace, but replace_all is false") { try edit("f", "a", "c") }
        assertThrows("String to replace not found in file.\nString: z") { try edit("f", "z", "c") }
        XCTAssertEqual(try edit("f", "a", "aa", all: true).replaced, 2)
        XCTAssertEqual(try text(project + "/f"), "aa b aa")
        // bytes, not what looks the same: "é" as one character and as two
        try write("caf\u{65}\u{301}", to: project + "/nfd")
        assertThrows("not found") { try edit("nfd", "caf\u{e9}", "x") }
        try Data([0x61, 0xFF]).write(to: URL(fileURLWithPath: project + "/latin"))
        assertThrows("it is not UTF-8 text") { try edit("latin", "a", "b") }
        assertThrows("File does not exist: gone") { try edit("gone", "a", "b") }
    }

    func testAnEditOfNothingMakesAFile() throws {
        XCTAssertEqual(try edit("new/f", "", "text"), WorkspaceChangeResult(created: true, replaced: 0, warning: nil))
        XCTAssertEqual(try text(project + "/new/f"), "text")
        assertThrows("file already exists") { try edit("new/f", "", "other") }
        try write("", to: project + "/empty")
        try edit("empty", "", "filled")
        XCTAssertEqual(try text(project + "/empty"), "filled")
    }

    func testEditsAtTheSameTimeLoseNothing() throws {
        try write((0..<20).map { "<\($0)>" }.joined(separator: "\n"), to: project + "/f")
        let shared = tools()
        let calls = (0..<20).map { call(.edit, edit: WorkspaceEditArgs(filePath: "f", oldString: "<\($0)>", newString: "done \($0)", replaceAll: false)) }
        DispatchQueue.concurrentPerform(iterations: 20) { _ = try? shared.run(calls[$0]) }
        XCTAssertEqual(try text(project + "/f"), (0..<20).map { "done \($0)" }.joined(separator: "\n"))
    }

    // MARK: Bash

    func testOutputAndErrorsComeInTheOrderTheyWereWritten() throws {
        XCTAssertEqual(try bash("echo one; echo two >&2; echo three; exit 3"),
                       WorkspaceBashResult(output: "one\ntwo\nthree\n", tail: nil, leftOut: 0, exitCode: 3, timedOut: false))
        XCTAssertEqual(try bash("pwd").output, project + "\n")
        XCTAssertEqual(try bash("kill -9 $$").exitCode, 137, "as a shell has it")
    }

    func testACommandThatReadsItsInputEndsAtOnce() throws {
        XCTAssertEqual(try within(5) { try bash("cat; echo done") }.output, "done\n")
    }

    func testOfALongOutputTheStartAndTheEndAreKept() throws {
        let run = try bash("seq 1 100000", maxBytes: 1000)
        XCTAssertTrue(run.output.hasPrefix("1\n2\n"))
        XCTAssertTrue(try XCTUnwrap(run.tail).hasSuffix("99999\n100000\n"))
        XCTAssertEqual([run.output.count, run.tail?.count, run.leftOut], [500, 500, 588_895 - 1000])
    }

    func testASlowCommandIsStoppedWithWhatItStarted() throws {
        let run = try within(5) { try bash("echo first; (sleep 2; touch late) & sleep 30", timeoutMs: 500) }
        XCTAssertEqual(run, WorkspaceBashResult(output: "first\n", tail: nil, leftOut: 0, exitCode: nil, timedOut: true))
        usleep(2_500_000)
        XCTAssertFalse(MacPath.hasEntry(project + "/late"), "the background part was stopped too")
    }

    func testCharactersAreNeverCutInTwo() {
        let bytes = Data(String(repeating: "中", count: 100).utf8)
        for step in [1, 7, 300] {
            var captured = MacCapturedOutput(cap: 20)
            for from in stride(from: 0, to: bytes.count, by: step) { captured.add(bytes[from..<min(from + step, bytes.count)]) }
            XCTAssertEqual(captured.result(exitCode: 0, timedOut: false), WorkspaceBashResult(output: "中中中", tail: "中中中", leftOut: 300 - 18, exitCode: 0, timedOut: false))
        }
        var whole = MacCapturedOutput(cap: 1000)
        whole.add(bytes)
        XCTAssertEqual(whole.result(exitCode: 0, timedOut: false).output, String(repeating: "中", count: 100))
    }
}
