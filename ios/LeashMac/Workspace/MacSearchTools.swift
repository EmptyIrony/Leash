import Foundation

/// Glob and Grep in one workspace.
struct MacSearchTools {
    let folder: MacWorkspaceFolder
    let cancel: MacCancelToken

    func glob(_ args: WorkspaceGlobArgs) throws -> WorkspaceGlobResult {
        let start = try args.path.map(folder.existing) ?? folder.root
        guard MacPath.isFolder(start) else { throw MacWorkspaceError("Path is not a directory: \(args.path ?? start)") }
        let wanted = try MacGlob([args.pattern])
        let walk = try folder.files(under: start, asked: args.pattern + " " + (args.path ?? ""), cancel: cancel, fits: wanted.takes)
        let limit = max(0, args.limit)
        return WorkspaceGlobResult(files: Self.newestFirst(walk.files).prefix(limit).map { name($0.path) }, more: walk.files.count > limit, unfinished: walk.unfinished)
    }

    /// In a folder or a single file; the globs narrow down the files of a folder.
    func grep(_ args: WorkspaceGrepArgs) throws -> WorkspaceGrepResult {
        let expression = try Self.expression(args)
        let start = try args.path.map(folder.existing) ?? folder.root
        guard let info = MacWorkspaceFolder.info(start), info.kind == .folder || info.kind == .file else {
            throw MacWorkspaceError("not a regular file or directory: \(args.path ?? start)")
        }
        var files = [MacWorkspaceFolder.Found(path: start, info: info)]
        var unfinished = false
        if info.kind == .folder {
            let wanted = try MacGlob(args.globs)
            (files, unfinished) = try folder.files(under: start, asked: (args.globs + [args.path ?? ""]).joined(separator: " "), cancel: cancel, fits: wanted.takes)
            files = args.mode == .files ? Self.newestFirst(files) : Self.byPath(files)
        } else {
            try MacWorkspaceFolder.checkIsHere(info, args.path ?? start)
        }

        var page = Page(skip: args.skip, left: args.limit == 0 ? .max : args.limit, bytesLeft: args.maxBytes)
        var lines: [WorkspaceGrepLine] = []
        var counted: [WorkspaceGrepFile] = []
        var tooLarge = 0
        for file in files where !page.isFull {
            if file.info.size > MacWorkspaceFolder.maxFileBytes { tooLarge += 1; continue }
            if file.info.isNotHere { unfinished = true; continue }
            try autoreleasepool {
                // one that cannot be read, or went away: the next one
                guard let reader = try? MacLineReader(file.path), !reader.isBinary else { return }
                let name = name(file.path)
                var search = MacFileSearch(expression: expression, args: args, cancel: cancel) { number, text, matched in
                    let shown = text.unicodeScalars.count > 2000 ? String(String.UnicodeScalarView(text.unicodeScalars.prefix(2000))) + " …[line truncated]" : text
                    return page.take(name.utf8.count + shown.utf8.count + 8) { lines.append(WorkspaceGrepLine(file: name, line: number, text: shown, matched: matched)) }
                }
                let count = try args.multiline ? search.whole(reader) : search.lines(reader)
                if count > 0, args.mode != .content {
                    page.take(name.utf8.count + 8) { counted.append(WorkspaceGrepFile(file: name, count: count)) }
                }
            }
        }
        return WorkspaceGrepResult(lines: lines, files: counted, more: page.isFull, tooLarge: tooLarge, unfinished: unfinished)
    }

    private func name(_ path: String) -> String { MacWorkspaceFolder.relative(path, to: folder.root) }

    private static func expression(_ args: WorkspaceGrepArgs) throws -> NSRegularExpression {
        var options: NSRegularExpression.Options = args.ignoreCase ? [.caseInsensitive] : []
        if args.multiline { options.formUnion([.dotMatchesLineSeparators, .anchorsMatchLines]) }
        do { return try NSRegularExpression(pattern: args.pattern, options: options) } catch {
            throw MacWorkspaceError("invalid regex '\(args.pattern)': \(error.localizedDescription)")
        }
    }

    private static func newestFirst(_ files: [MacWorkspaceFolder.Found]) -> [MacWorkspaceFolder.Found] {
        files.sorted { $0.info.modified == $1.info.modified ? $0.path < $1.path : $0.info.modified > $1.info.modified }
    }

    /// Folder by folder, as the paths read.
    private static func byPath(_ files: [MacWorkspaceFolder.Found]) -> [MacWorkspaceFolder.Found] {
        files.map { (file: $0, key: $0.path.utf8.map { $0 == 47 ? 0 : $0 }) }
            .sorted { $0.key.lexicographicallyPrecedes($1.key) }
            .map(\.file)
    }

    /// The part of the entries that is asked for and fits.
    private struct Page {
        var skip: Int
        var left: Int
        var bytesLeft: Int
        var isFull = false

        init(skip: Int, left: Int, bytesLeft: Int) { (self.skip, self.left, self.bytesLeft) = (skip, left, bytesLeft) }

        /// False when there is no more room.
        @discardableResult
        mutating func take(_ bytes: Int, _ add: () -> Void) -> Bool {
            if skip > 0 {
                skip -= 1
            } else if left == 0 || bytes > bytesLeft {
                isFull = true
            } else {
                left -= 1
                bytesLeft -= bytes
                add()
            }
            return !isFull
        }
    }
}

/// The matches of one file. `show` gets the lines to show, in order, and answers false when there is no more room.
private struct MacFileSearch {
    let expression: NSRegularExpression
    let args: WorkspaceGrepArgs
    let cancel: MacCancelToken
    let show: (Int, String, Bool) -> Bool
    private var before: [(Int, String)] = []
    private var after = 0

    init(expression: NSRegularExpression, args: WorkspaceGrepArgs, cancel: MacCancelToken, show: @escaping (Int, String, Bool) -> Bool) {
        (self.expression, self.args, self.cancel, self.show) = (expression, args, cancel, show)
    }

    private var content: Bool { args.mode == .content }

    mutating func lines(_ reader: MacLineReader) throws -> Int {
        var count = 0
        var number = 0
        while let text = (try? reader.next())?.text {
            number += 1
            if args.onlyMatching {
                var goesOn = true
                try eachMatch(in: text) { range, whole in
                    guard range.length > 0 else { return true }
                    count += 1
                    goesOn = !content || show(number, whole.substring(with: range), true)
                    return goesOn
                }
                if !goesOn { return count }
                continue
            }
            var matched = false
            try eachMatch(in: text) { _, _ in matched = true; return false }
            if matched { count += 1 }
            if matched, args.mode == .files { return count }
            if content, !line(number, text, matched) { return count }
        }
        return count
    }

    /// The expression may run over line breaks: every line a match touches is a matching line.
    mutating func whole(_ reader: MacLineReader) throws -> Int {
        var lines: [String] = []
        while let line = try? reader.next() { lines.append(line.text) }
        var starts: [Int] = []
        var at = 0
        for line in lines { starts.append(at); at += line.utf16.count + 1 }
        /// The line that holds a place in the text.
        func lineAt(_ place: Int) -> Int {
            var (low, high) = (0, starts.count)
            while high - low > 1 { let middle = (low + high) / 2; if starts[middle] <= place { low = middle } else { high = middle } }
            return low
        }
        var matching: Set<Int> = []
        var goesOn = true
        try eachMatch(in: lines.joined(separator: "\n") + (reader.endedWithBreak ? "\n" : "")) { range, whole in
            guard range.length > 0 else { return true }
            let first = lineAt(range.location)
            matching.formUnion(first...lineAt(range.location + range.length - 1))
            if args.onlyMatching, content {
                var part = whole.substring(with: range)
                while part.hasSuffix("\n") { part.removeLast() }
                goesOn = show(first + 1, part, true)
            }
            return goesOn && args.mode != .files
        }
        if content, !args.onlyMatching, !matching.isEmpty {
            for (i, text) in lines.enumerated() where !line(i + 1, text, matching.contains(i)) { break }
        }
        return matching.count
    }

    /// Shows a line with what belongs around it; false when there is no more room.
    private mutating func line(_ number: Int, _ text: String, _ matched: Bool) -> Bool {
        if !matched, after == 0 {
            if args.before > 0 {
                if before.count >= args.before { before.removeFirst() }
                before.append((number, text))
            }
            return true
        }
        for (number, text) in before where !show(number, text, false) { return false }
        before = []
        after = matched ? args.after : after - 1
        return show(number, text, matched)
    }

    /// Stops in the middle of a line too: some expressions take for ever on a long one. `body` answers whether to go on.
    private func eachMatch(in text: String, _ body: (NSRange, NSString) -> Bool) throws {
        if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
        let whole = NSString(string: text)
        withoutActuallyEscaping(body) { body in
            expression.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: whole.length)) { match, _, stop in
                if cancel.isCancelled { stop.pointee = true } else if let match, !body(match.range, whole) { stop.pointee = true }
            }
        }
        if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
    }
}
