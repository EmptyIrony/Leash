import XCTest
@testable import Leash

/// Read, Write, Edit, Glob, Grep and Bash on this Mac, held to what bridge-rs/src/workspace does.
final class MacWorkspaceToolsTests: MacWorkspaceTestCase {
    private func call(_ tool: String, _ args: [String: Any]) throws -> String { try tools().run(tool, args) }

    // MARK: containment

    func testNothingOutsideTheRoot() throws {
        try write("secret", to: home.path + "/secret.txt")
        try write("other", to: home.path + "/project-two/a.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/link.txt", withDestinationPath: home.path + "/secret.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/dir", withDestinationPath: home.path)
        try FileManager.default.createSymbolicLink(atPath: project + "/dangling", withDestinationPath: home.path + "/not-there")
        for path in ["../secret.txt", "a/../../secret.txt", "link.txt", "dir/secret.txt", home.path + "/secret.txt", home.path + "/project-two/a.txt"] {
            assertThrows("escapes workspace root") { try call("Read", ["path": path]) }
            assertThrows("escapes workspace root") { try call("Write", ["path": path, "content": "x"]) }
            assertThrows("escapes workspace root") { try call("Edit", ["path": path, "old_string": "s", "new_string": "x"]) }
        }
        assertThrows("leads nowhere") { try call("Write", ["path": "dangling", "content": "x"]) }
        assertThrows("escapes workspace root") { try call("Write", ["path": "dir/new/file", "content": "x"]) }
        assertThrows("escapes workspace root") { try call("Bash", ["command": "ls", "cwd": "dir"]) }
        assertThrows("escapes workspace root") { try call("Glob", ["pattern": "*", "path": "dir"]) }
        XCTAssertEqual(try text(home.path + "/secret.txt"), "secret")
        XCTAssertFalse(MacPath.hasEntry(home.path + "/not-there"))
    }

    func testGrepAndGlobDoNotFollowLinks() throws {
        try write("needle", to: home.path + "/secret.txt")
        try write("needle", to: project + "/mine.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/link.txt", withDestinationPath: home.path + "/secret.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/loop", withDestinationPath: project)
        XCTAssertEqual(try call("Grep", ["pattern": "needle"]), "mine.txt:1:needle")
        XCTAssertEqual(try call("Glob", ["pattern": "**/*.txt"]), "mine.txt")
    }

    func testAbsolutePathsInsideTheRoot() throws {
        XCTAssertEqual(try call("Write", ["path": project + "/a/b.txt", "content": "x"]), "Wrote 1 bytes to a/b.txt")
        XCTAssertEqual(try call("Read", ["path": project + "/a/./b.txt"]), "1\tx")
    }

    // MARK: Read

    func testABigFileIsReadableToItsEnd() throws {
        let lines = (1...40_000).map { "line \($0)" }.joined(separator: "\n")
        try write(lines, to: project + "/big.txt")
        XCTAssertEqual(try call("Read", ["path": "big.txt", "offset": 39_999]), "39999\tline 39999\n40000\tline 40000")
        XCTAssertEqual(try call("Read", ["path": "big.txt", "offset": 39_000, "limit": 1]), "39000\tline 39000\n[truncated: showed lines 39000-39000; more lines follow]")
        XCTAssertEqual(try call("Read", ["path": "big.txt", "offset": 40_001]), "[truncated: offset 40001 is past the last line (40000)]")
        XCTAssertTrue(try call("Read", ["path": "big.txt"]).hasSuffix("500\tline 500\n[truncated: showed lines 1-500; more lines follow]"))
    }

    func testReadSaysWhatItLeavesOut() throws {
        try write("short\n" + String(repeating: "x", count: 200_000) + "\nend\n", to: project + "/wide.txt")
        XCTAssertEqual(try call("Read", ["path": "wide.txt"]), "1\tshort\n[truncated: showed lines 1-1; more lines follow]")
        XCTAssertEqual(try call("Read", ["path": "wide.txt", "offset": 2]), "[truncated: output byte cap reached before line 2]")
        try write("a\nb\n", to: project + "/two.txt")
        XCTAssertEqual(try call("Read", ["path": "two.txt", "limit": 2]), "1\ta\n2\tb", "nothing follows")
        try write("", to: project + "/empty.txt")
        XCTAssertEqual(try call("Read", ["path": "empty.txt"]), "")
    }

    func testReadRefusesWhatIsNotText() throws {
        try write("a\0b", to: project + "/binary")
        assertThrows("Refusing to read binary file: binary") { try call("Read", ["path": "binary"]) }
        try Data([0x61, 0xff, 0x0a]).write(to: URL(fileURLWithPath: project + "/latin"))
        assertThrows("not valid UTF-8") { try call("Read", ["path": "latin"]) }
        assertThrows("Cannot read directory as file") { try call("Read", ["path": "."]) }
        assertThrows("no such file") { try call("Read", ["path": "gone"]) }
        XCTAssertEqual(mkfifo(project + "/fifo", 0o600), 0)
        assertThrows("not a regular file") { try within(1) { try call("Read", ["path": "fifo"]) } }
        FileManager.default.createFile(atPath: project + "/huge", contents: nil)
        XCTAssertEqual(truncate(project + "/huge", 17 * 1024 * 1024), 0)
        assertThrows("too large to read") { try call("Read", ["path": "huge"]) }
    }

    func testArgumentsAreChecked() throws {
        try write("a", to: project + "/a")
        assertThrows("missing or invalid string argument 'path'") { try call("Read", [:]) }
        assertThrows("argument 'path' must not be empty") { try call("Read", ["path": ""]) }
        for bad in [0, 1.5, 100_000_001] as [Any] { assertThrows("must be an integer between 1 and 100000000") { try call("Read", ["path": "a", "offset": bad]) } }
        assertThrows("must be a number") { try call("Read", ["path": "a", "offset": "1"]) }
        assertThrows("must be a number") { try call("Read", ["path": "a", "offset": true]) }
        XCTAssertEqual(try call("Read", ["path": "a", "offset": NSNull()]), "1\ta")
        assertThrows("unknown workspace tool: Delete") { try call("Delete", [:]) }
    }

    // MARK: Write, Edit

    func testAFileKeepsItsMode() throws {
        for mode in [0o755, 0o600, 0o644] {
            try write("#!/bin/sh\necho a\n", to: project + "/run", mode: mode)
            _ = try call("Write", ["path": "run", "content": "#!/bin/sh\necho b\n"])
            XCTAssertEqual(try self.mode(project + "/run"), mode)
            _ = try call("Edit", ["path": "run", "old_string": "echo b", "new_string": "echo c"])
            XCTAssertEqual(try self.mode(project + "/run"), mode)
        }
        XCTAssertEqual(try text(project + "/run"), "#!/bin/sh\necho c\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project), ["run"], "no temporary file is left")
    }

    func testWriteThroughALinkInsideTheRootKeepsTheLink() throws {
        try write("old", to: project + "/real.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/link.txt", withDestinationPath: "real.txt")
        XCTAssertEqual(try call("Write", ["path": "link.txt", "content": "new"]), "Wrote 3 bytes to real.txt")
        XCTAssertEqual(try text(project + "/real.txt"), "new")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: project + "/link.txt"), "real.txt")
    }

    func testEditKeepsCRLF() throws {
        let file = project + "/dos.txt"
        try write("one\r\ntwo\r\nthree\r\n", to: file)
        XCTAssertEqual(try call("Edit", ["path": "dos.txt", "old_string": "one\ntwo", "new_string": "1\n2\n2b"]), "Edited dos.txt (line 1)")
        XCTAssertEqual(try text(file), "1\r\n2\r\n2b\r\nthree\r\n")
        XCTAssertEqual(try call("Edit", ["path": "dos.txt", "old_string": "three", "new_string": "3\n4"]), "Edited dos.txt (line 4)")
        XCTAssertEqual(try text(file), "1\r\n2\r\n2b\r\n3\r\n4\r\n")
        XCTAssertEqual(try call("Read", ["path": "dos.txt", "limit": 1, "offset": 5]), "5\t4")
    }

    func testEditWantsExactlyOneMatch() throws {
        try write("a b a", to: project + "/f")
        assertThrows("old_string matched 2 times in f") { try call("Edit", ["path": "f", "old_string": "a", "new_string": "c"]) }
        assertThrows("old_string not found in f") { try call("Edit", ["path": "f", "old_string": "z", "new_string": "c"]) }
        // bytes, not what looks the same: "é" as one character and as two
        try write("caf\u{65}\u{301}", to: project + "/nfd")
        assertThrows("not found") { try call("Edit", ["path": "nfd", "old_string": "caf\u{e9}", "new_string": "x"]) }
        XCTAssertEqual(try text(project + "/f"), "a b a")
    }

    func testEditsAtTheSameTimeLoseNothing() throws {
        try write((0..<20).map { "<\($0)>" }.joined(separator: "\n"), to: project + "/f")
        let shared = tools()
        DispatchQueue.concurrentPerform(iterations: 20) { i in
            _ = try? shared.run("Edit", ["path": "f", "old_string": "<\(i)>", "new_string": "done \(i)"])
        }
        XCTAssertEqual(try text(project + "/f"), (0..<20).map { "done \($0)" }.joined(separator: "\n"))
    }

    // MARK: Glob, Grep

    func testGlob() throws {
        for path in ["main.rs", "src/main.rs", "src/a/b/lib.rs", ".hidden/x.rs", "target/no.rs", "node_modules/no.rs", ".git/no.rs", "build/yes.rs"] {
            try write("", to: project + "/" + path)
        }
        XCTAssertEqual(try call("Glob", ["pattern": "*.rs"]), "main.rs")
        XCTAssertEqual(try call("Glob", ["pattern": "**/*.rs"]), ".hidden/x.rs\nbuild/yes.rs\nmain.rs\nsrc/a/b/lib.rs\nsrc/main.rs")
        XCTAssertEqual(try call("Glob", ["pattern": "**/*.rs", "path": "src", "limit": 1]), "src/a/b/lib.rs\n[truncated: showed 1 of 2 matches]")
        XCTAssertEqual(try call("Glob", ["pattern": "*.ts"]), "")
        assertThrows("not a directory") { try call("Glob", ["pattern": "*", "path": "main.rs"]) }
    }

    func testGlobPatterns() {
        let yes = [("*.rs", "main.rs"), ("**/*.rs", "main.rs"), ("**/*.rs", "src/nested/main.rs"), ("a/**/b", "a/b"), ("a/**/b", "a/x/y/b"),
                   ("src/**/test?.rs", "src/a/b/testx.rs"), ("src/[ab].rs", "src/a.rs"), ("src/file[0-9].txt", "src/file7.txt"),
                   ("[!a].x", "b.x"), ("**", "a/b"), ("a[", "a["), ("[]]", "]")]
        let no = [("*.rs", "src/main.rs"), ("**/*.rs", "src/main.ts"), ("a/**/b", "a/xb"), ("src/**/test?.rs", "src/test12.rs"),
                  ("src/[ab].rs", "src/c.rs"), ("[!a].x", "a.x"), ("a?b", "a/b"), (String(repeating: "a", count: 2000), "a")]
        for (pattern, path) in yes { XCTAssertTrue(MacGlobPattern(pattern).matches(path), "\(pattern) \(path)") }
        for (pattern, path) in no { XCTAssertFalse(MacGlobPattern(pattern).matches(path), "\(pattern) \(path)") }
        XCTAssertFalse(MacGlobPattern("**").matches(String(repeating: "a", count: 5000)))
    }

    func testGrep() throws {
        try write("Alpha\r\nbeta\r\n", to: project + "/src/a.txt")
        try write("alpha", to: project + "/src/b.md")
        try write("alpha\0", to: project + "/binary")
        XCTAssertEqual(try call("Grep", ["pattern": "alpha"]), "src/b.md:1:alpha")
        XCTAssertEqual(try call("Grep", ["pattern": "^alpha$", "case_insensitive": true]), "src/a.txt:1:Alpha\nsrc/b.md:1:alpha")
        XCTAssertEqual(try call("Grep", ["pattern": "beta", "path": "src/a.txt"]), "src/a.txt:2:beta", "a single file")
        XCTAssertEqual(try call("Grep", ["pattern": "a", "glob": "*.md"]), "src/b.md:1:alpha")
        XCTAssertEqual(try call("Grep", ["pattern": "a", "glob": "src/*.txt", "limit": 1]), "src/a.txt:1:Alpha\n[truncated: showed 1 lines]")
        XCTAssertEqual(try call("Grep", ["pattern": "nowhere"]), "")
        assertThrows("invalid regex '('") { try call("Grep", ["pattern": "("]) }
    }

    func testGrepLooksAtEveryFileAndSaysWhatItSkips() throws {
        for i in 0..<2100 { try write("x", to: project + "/many/\(i).txt") }
        try write("needle", to: project + "/z.txt")
        FileManager.default.createFile(atPath: project + "/huge", contents: nil)
        XCTAssertEqual(truncate(project + "/huge", 17 * 1024 * 1024), 0)
        XCTAssertEqual(try call("Grep", ["pattern": "needle"]), "z.txt:1:needle\n[skipped 1 file(s) larger than 16 MiB]")
    }

    func testCancelStopsAnEndlessExpression() throws {
        try write(String(repeating: "a", count: 60) + "b", to: project + "/evil.txt")
        let cancel = MacCancelToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancel.cancel() }
        assertThrows("cancelled") { try within(3) { try tools(cancel: cancel).run("Grep", ["pattern": "(a+)+$"]) } }
    }

    // MARK: Bash

    func testBash() throws {
        try write("", to: project + "/sub/x")
        XCTAssertEqual(try call("Bash", ["command": "ls", "cwd": "sub"]), "exitCode: 0\nstdout:\nx\n")
        XCTAssertEqual(try call("Bash", ["command": "true"]), "exitCode: 0")
        assertThrows("exitCode: 4\nstdout:\nout\n\nstderr:\nerr\n") { try call("Bash", ["command": "echo out; echo err >&2; exit 4"]) }
        assertThrows("exitCode: null\ntimedOut: true") { try within(4) { try call("Bash", ["command": "sleep 30", "timeout_ms": 200]) } }
        assertThrows("must be an integer between 100 and 300000") { try call("Bash", ["command": "true", "timeout_ms": 600_000]) }
        assertThrows("argument 'command' must not be empty") { try call("Bash", ["command": ""]) }
        let long = try call("Bash", ["command": "head -c 200000 /dev/zero | tr '\\0' o"])
        XCTAssertTrue(long.hasSuffix("o\n...[stdout truncated]"))
        XCTAssertLessThan(long.utf8.count, 132_000)
    }
}
