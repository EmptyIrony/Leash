import XCTest
@testable import Leash

/// Glob and Grep: the cases of DesktopLocalFileToolsTest. An answer that leaves something out has to say so.
final class MacWorkspaceSearchTests: MacWorkspaceTestCase {
    private func said(_ args: WorkspaceGrepArgs) throws -> [String] {
        try search.grep(args).lines.map { "\($0.file)\($0.matched ? ":" : "-")\($0.line)\($0.matched ? ":" : "-")\($0.text)" }
    }

    private func touch(_ path: String, _ seconds: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: project + "/" + path)
    }

    // MARK: Grep

    func testGrepSearchesASingleFileOrAFolder() throws {
        try write("needle here\nnothing\nneedle again", to: project + "/src/one.txt")
        try write("needle too", to: project + "/src/two.txt")
        try write("needle\0", to: project + "/binary")
        XCTAssertEqual(try said(grepArgs("needle", path: "src/one.txt")), ["src/one.txt:1:needle here", "src/one.txt:3:needle again"])
        XCTAssertEqual(try said(grepArgs("needle", globs: ["*.txt"])).count, 3)
        XCTAssertEqual(try said(grepArgs("needle", globs: ["*.txt", "!one.*"])), ["src/two.txt:1:needle too"])
        XCTAssertEqual(try said(grepArgs("NEEDLE", ignoreCase: true)).count, 3)
        XCTAssertEqual(try said(grepArgs("absent")), [])
        assertThrows("invalid regex '('") { try search.grep(grepArgs("(")) }
        assertThrows("File does not exist: gone") { try search.grep(grepArgs("a", path: "gone")) }

        let counted = try search.grep(grepArgs("needle", mode: .count)).files
        XCTAssertEqual(counted, [WorkspaceGrepFile(file: "src/one.txt", count: 2), WorkspaceGrepFile(file: "src/two.txt", count: 1)])
        try touch("src/one.txt", 1_000_000)
        XCTAssertEqual(try search.grep(grepArgs("needle", mode: .files)).files.map(\.file), ["src/two.txt", "src/one.txt"], "newest first")
    }

    func testGrepShowsWhatIsAroundAMatch() throws {
        try write("1\n2 hit\n3\n4\n5 hit\n6 hit\n7\n8\n9", to: project + "/a.txt")
        XCTAssertEqual(try said(grepArgs("hit", before: 1, after: 1)),
                       ["a.txt-1-1", "a.txt:2:2 hit", "a.txt-3-3", "a.txt-4-4", "a.txt:5:5 hit", "a.txt:6:6 hit", "a.txt-7-7"])
        XCTAssertEqual(try said(grepArgs("[0-9] h", onlyMatching: true)), ["a.txt:2:2 h", "a.txt:5:5 h", "a.txt:6:6 h"])
    }

    func testGrepMatchesAcrossLines() throws {
        try write("fun a(\r\n    b: Int,\r\n) {\r\n}\r\n", to: project + "/a.kt")
        XCTAssertEqual(try said(grepArgs(#"fun a\(.*?\) \{"#, multiline: true, after: 1)), ["a.kt:1:fun a(", "a.kt:2:    b: Int,", "a.kt:3:) {", "a.kt-4-}"])
        XCTAssertEqual(try said(grepArgs(#"fun a\(.*?\) \{"#)), [])
        XCTAssertEqual(try said(grepArgs(#"b: \w+"#, multiline: true, onlyMatching: true)), ["a.kt:2:b: Int"])
        XCTAssertEqual(try search.grep(grepArgs(#"fun a\(.*?\) \{"#, mode: .count, multiline: true)).files.map(\.count), [3])
    }

    func testGrepSaysWhenThereIsMoreAndGoesOnFromThere() throws {
        try write((0..<300).map { "needle \($0)" }.joined(separator: "\n"), to: project + "/many.txt")
        let first = try search.grep(grepArgs("needle"))
        XCTAssertEqual(first.lines.count, 250)
        XCTAssertTrue(first.more)
        let rest = try search.grep(grepArgs("needle", skip: 250))
        XCTAssertEqual(rest.lines.count, 50)
        XCTAssertFalse(rest.more)
        XCTAssertEqual(rest.lines.first?.text, "needle 250")
        XCTAssertFalse(try search.grep(grepArgs("needle", limit: 300)).more, "exactly all of them is not more")
        XCTAssertEqual(try search.grep(grepArgs("needle", limit: 0)).lines.count, 300)
        XCTAssertTrue(try search.grep(grepArgs("needle", limit: 0, maxBytes: 500)).more)
    }

    func testGrepLooksAtEveryFileAndSaysWhatItSkips() throws {
        for i in 0..<2100 { try write("x", to: project + "/many/\(i).txt") }
        try write("needle " + String(repeating: "x", count: 3000), to: project + "/z.txt")
        FileManager.default.createFile(atPath: project + "/huge", contents: nil)
        XCTAssertEqual(truncate(project + "/huge", 17 * 1024 * 1024), 0)
        let found = try search.grep(grepArgs("needle"))
        XCTAssertEqual(found.lines.map(\.file), ["z.txt"])
        XCTAssertTrue(try XCTUnwrap(found.lines.first).text.hasSuffix("x …[line truncated]"))
        XCTAssertEqual(found.tooLarge, 1)
        XCTAssertFalse(found.unfinished)
        let few = try MacWorkspaceFolder(root: project).files(under: project, asked: "", limit: 100, cancel: MacCancelToken()) { _ in true }
        XCTAssertEqual(few.files.count, 100)
        XCTAssertTrue(few.unfinished)
    }

    func testAPatternThatTakesForeverCanBeCancelled() throws {
        try write(String(repeating: "a", count: 400), to: project + "/a.txt")
        for (pattern, multiline) in [("(.*)(.*)(.*)(.*)(.*)(.*)Z", false), ("(a+)+Z", true)] {
            let cancel = MacCancelToken()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { cancel.cancel() }
            let search = MacSearchTools(folder: MacWorkspaceFolder(root: project), cancel: cancel)
            assertThrows("cancelled") { try within(3) { try search.grep(grepArgs(pattern, multiline: multiline)) } }
        }
    }

    func testFoldersThatLeadElsewhereAreNotSearched() throws {
        try write("needle", to: project + "/src/a.txt")
        try write("needle", to: home.path + "/outside/secret.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/out", withDestinationPath: home.path + "/outside")
        try FileManager.default.createSymbolicLink(atPath: project + "/src/up", withDestinationPath: project)
        try FileManager.default.createSymbolicLink(atPath: project + "/secret.txt", withDestinationPath: home.path + "/outside/secret.txt")
        XCTAssertEqual(try search.glob(globArgs("*.txt")).files, ["src/a.txt"])
        XCTAssertEqual(try said(grepArgs("needle")), ["src/a.txt:1:needle"])
        XCTAssertEqual(try search.glob(globArgs("*.txt", path: "src")).files, ["src/a.txt"])
    }

    // MARK: Glob

    func testGlobTakesTheNewestAndSaysThatThereAreMore() throws {
        for i in 0..<102 {
            try write("", to: project + "/f/\(i).txt")
            try touch("f/\(i).txt", 1_000_000 + Double(i) * 10)
        }
        let found = try search.glob(globArgs("*.txt"))
        XCTAssertEqual(found.files.count, 100)
        XCTAssertTrue(found.more)
        XCTAssertEqual(found.files.first, "f/101.txt")
        XCTAssertEqual(try search.glob(globArgs("*.md")), WorkspaceGlobResult(files: [], more: false, unfinished: false))
        assertThrows("Path is not a directory: f/1.txt") { try search.glob(globArgs("*", path: "f/1.txt")) }
    }

    func testGlobFindsHiddenFilesAndNamedFolders() throws {
        for path in [".github/workflows/ci.yml", ".git/config.yml", "node_modules/x/a.yml", "src/a.yml"] { try write("x", to: project + "/" + path) }
        XCTAssertEqual(Set(try search.glob(globArgs("**/*.yml")).files), [".github/workflows/ci.yml", "src/a.yml"])
        XCTAssertEqual(try search.glob(globArgs("node_modules/**/*.yml")).files, ["node_modules/x/a.yml"])
        XCTAssertEqual(try search.glob(globArgs("*.yml", path: "node_modules")).files, ["node_modules/x/a.yml"])
    }

    func testPatternsMeanWhatRipgrepMakesOfThem() throws {
        let yes = [("**/*.ts", "a.ts"), ("**/*.ts", "x/y/a.ts"), ("src/**/*.ts", "src/a.ts"), ("src/**/*.ts", "src/x/a.ts"), ("*.{ts,tsx}", "x/a.tsx"), ("src/*", "src/a"),
                   ("src/**", "src/x/a"), ("[!a]?.c", "bc.c"), ("a+b(1).txt", "a+b(1).txt"), (#"src\**\*.ts"#, "src/x/a.ts"), ("a/**/b", "a/b"), ("src/file[0-9].txt", "src/file7.txt"),
                   ("src/{a,{b,c}}.rs", "src/c.rs"), ("file{,.bak}", "file"), ("file{,.bak}", "file.bak"), ("[]]", "]"), ("./a.x", "b/a.x"), ("caf\u{e9}", "cafe\u{301}"), ("*.rs", "src/main.rs")]
        let no = [("**/*.ts", "a.tsx"), ("src/**/*.ts", "lib/a.ts"), ("*.{ts,tsx}", "x/a.js"), ("src/*", "src/x/a"), ("[!a]?.c", "ab.c"), ("a/**/b", "a/xb"), ("x/a?b", "x/a/b"),
                  ("**", String(repeating: "a", count: 5000))]
        for (pattern, path) in yes { XCTAssertTrue(try MacGlob([pattern]).takes(path), "\(pattern) \(path)") }
        for (pattern, path) in no { XCTAssertFalse(try MacGlob([pattern]).takes(path), "\(pattern) \(path)") }
        for bad in ["{a,b", "[a", String(repeating: "a", count: 2000), String(repeating: "{a,b}", count: 7)] { assertThrows("invalid glob") { try MacGlob([bad]) } }
        XCTAssertTrue(try MacGlob([]).takes("anything"))
    }
}
