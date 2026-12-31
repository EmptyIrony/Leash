import Foundation

/// The tools an agent has in a workspace: Read, Write, Edit, Glob, Grep and Bash. Limits, texts and edge cases follow
/// bridge-rs/src/workspace/mod.rs, so that an agent finds the same tools on every computer.
struct MacWorkspaceTools {
    let folder: MacWorkspaceFolder
    let locks: MacPathLocks
    let shell: MacWorkspaceShell
    let cancel: MacCancelToken

    private static let maxResultBytes = 128 * 1024
    private static let maxGrepLineBytes = 64 * 1024

    func run(_ tool: String, _ raw: [String: Any]) throws -> String {
        let args = MacToolArguments(raw)
        switch tool {
        case "Read": return try read(args)
        case "Write": return try write(args)
        case "Edit": return try edit(args)
        case "Glob": return try glob(args)
        case "Grep": return try grep(args)
        case "Bash": return try bash(args)
        default: throw MacWorkspaceError("unknown workspace tool: \(tool)")
        }
    }

    // MARK: Read

    private func read(_ args: MacToolArguments) throws -> String {
        let input = try args.nonEmpty("path")
        let path = try folder.resolve(input)
        try checkFile(path, input, "read")
        let offset = try args.integer("offset", default: 1, in: 1...100_000_000)
        let limit = try args.integer("limit", default: 500, in: 1...2000)
        do {
            let reader = try MacLineReader(path)
            if reader.isBinary { throw MacWorkspaceError("Refusing to read binary file: \(input)") }
            return try numbered(reader, input, offset: offset, limit: limit)
        } catch let error as MacWorkspaceError where error.message.contains(input) {
            throw error
        } catch {
            throw MacWorkspaceError("cannot read \(input): \(error.localizedDescription)")
        }
    }

    private func numbered(_ reader: MacLineReader, _ input: String, offset: Int, limit: Int) throws -> String {
        var out = ""
        var number = 0
        var shown = 0
        var more = false
        while let line = try reader.next(cap: Self.maxResultBytes) {
            number += 1
            if number < offset { continue }
            if shown == limit { more = true; break }
            if !line.truncated, String(validating: line.bytes, as: UTF8.self) == nil {
                throw MacWorkspaceError("File is not valid UTF-8 text: \(input)")
            }
            let text = "\(number)\t" + String(decoding: line.bytes, as: UTF8.self)
            guard !line.truncated, out.utf8.count + text.utf8.count + 1 <= Self.maxResultBytes else {
                if shown == 0 { return "[truncated: output byte cap reached before line \(number)]" }
                more = true
                break
            }
            if shown > 0 { out += "\n" }
            out += text
            shown += 1
        }
        if more { return out + "\n[truncated: showed lines \(offset)-\(offset + shown - 1); more lines follow]" }
        if shown == 0, number > 0 { return "[truncated: offset \(offset) is past the last line (\(number))]" }
        return out
    }

    private func checkFile(_ path: String, _ input: String, _ verb: String) throws {
        guard let info = MacWorkspaceFolder.info(path) else { throw MacWorkspaceError("cannot \(verb) \(input): no such file") }
        if info.kind == .folder { throw MacWorkspaceError("Cannot \(verb) directory as file: \(input)") }
        guard info.kind == .file else { throw MacWorkspaceError("Cannot \(verb) \(input): not a regular file") }
        guard info.size <= MacWorkspaceFolder.maxFileBytes else {
            throw MacWorkspaceError("\(input) is too large to \(verb) (\(info.size) bytes; limit \(MacWorkspaceFolder.maxFileBytes) bytes)")
        }
    }

    // MARK: Write, Edit

    private func write(_ args: MacToolArguments) throws -> String {
        let input = try args.nonEmpty("path")
        let content = Data(try args.string("content").utf8)
        return try locks.withLock(try folder.resolve(input)) {
            // again, now that nobody else changes it: a link may have been put there meanwhile
            let path = try folder.resolve(input)
            if MacWorkspaceFolder.info(path)?.kind == .folder { throw MacWorkspaceError("Cannot write to a directory: \(input)") }
            do {
                try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            } catch {
                throw MacWorkspaceError("cannot create parent directory for \(input): \(error.localizedDescription)")
            }
            let target = try folder.resolve(input)
            try MacWorkspaceFolder.write(content, to: target)
            return "Wrote \(content.count) bytes to \(folder.relative(target))"
        }
    }

    private func edit(_ args: MacToolArguments) throws -> String {
        let input = try args.nonEmpty("path")
        let old = try args.nonEmpty("old_string")
        let new = try args.string("new_string")
        return try locks.withLock(try folder.resolve(input)) {
            let path = try folder.resolve(input)
            try checkFile(path, input, "edit")
            let original: [UInt8]
            do { original = Array(try Data(contentsOf: URL(fileURLWithPath: path))) } catch {
                throw MacWorkspaceError("cannot edit \(input): \(error.localizedDescription)")
            }
            if original.prefix(8192).contains(0) { throw MacWorkspaceError("Refusing to read binary file: \(input)") }
            guard String(validating: original, as: UTF8.self) != nil else {
                throw MacWorkspaceError("File is not valid UTF-8 text: \(input)")
            }
            let (updated, line) = try MacTextEdit.replaceOnce(in: original, Array(old.utf8), with: Array(new.utf8), named: input)
            try MacWorkspaceFolder.write(Data(updated), to: path)
            return "Edited \(folder.relative(path)) (line \(line))"
        }
    }

    // MARK: Glob, Grep

    private func glob(_ args: MacToolArguments) throws -> String {
        let pattern = MacGlobPattern(try args.nonEmpty("pattern"))
        let input = try args.optionalPath("path")
        let base = try folder.resolve(input)
        guard MacWorkspaceFolder.info(base)?.kind == .folder else { throw MacWorkspaceError("Glob base path is not a directory: \(input)") }
        let limit = try args.integer("limit", default: 500, in: 1...2000)
        let matches = try folder.files(under: base, cancel: cancel)
            .filter { pattern.matches(MacWorkspaceFolder.relative($0, to: base)) }
            .map(folder.relative)
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var out: [String] = []
        var bytes = 0
        for path in matches {
            guard out.count < limit, bytes + path.utf8.count + 1 <= Self.maxResultBytes else {
                out.append("[truncated: showed \(out.count) of \(matches.count) matches]")
                break
            }
            bytes += path.utf8.count + 1
            out.append(path)
        }
        return out.joined(separator: "\n")
    }

    private func grep(_ args: MacToolArguments) throws -> String {
        let pattern = try args.nonEmpty("pattern")
        let expression: NSRegularExpression
        do {
            expression = try NSRegularExpression(pattern: pattern, options: args.flag("case_insensitive") ? [.caseInsensitive] : [])
        } catch { throw MacWorkspaceError("invalid regex '\(pattern)': \(error.localizedDescription)") }
        let input = try args.optionalPath("path")
        let base = try folder.resolve(input)
        guard let kind = MacWorkspaceFolder.info(base)?.kind, kind != .other else {
            throw MacWorkspaceError("not a regular file or directory: \(input)")
        }
        let filter = try args.optionalNonEmpty("glob")
        let wanted = filter.map(MacGlobPattern.init)
        let limit = try args.integer("limit", default: 200, in: 1...2000)
        // folder by folder, as the paths read
        func key(_ path: String) -> [UInt8] { path.utf8.map { $0 == 47 ? 0 : $0 } }
        let files = try folder.files(under: base, cancel: cancel)
            .map { (path: $0, key: key($0)) }
            .sorted { $0.key.lexicographicallyPrecedes($1.key) }

        var hits: [String] = []
        var bytes = 0
        var truncated = false
        var tooLarge = 0
        search: for (path, _) in files {
            if let filter, let wanted {
                let name = filter.contains("/") ? MacWorkspaceFolder.relative(path, to: base) : (path as NSString).lastPathComponent
                if !wanted.matches(name) { continue }
            }
            guard let info = MacWorkspaceFolder.info(path) else { continue }
            if info.size > MacWorkspaceFolder.maxFileBytes { tooLarge += 1; continue }
            guard let reader = try? MacLineReader(path), !reader.isBinary else { continue }
            let shown = folder.relative(path)
            var number = 0
            while let line = try? reader.next(cap: Self.maxGrepLineBytes) {
                number += 1
                let text = String(decoding: line.bytes, as: UTF8.self)
                guard try matches(expression, text) else { continue }
                let hit = "\(shown):\(number):\(text)\(line.truncated ? " …[line truncated]" : "")"
                guard hits.count < limit, bytes + hit.utf8.count + 1 <= Self.maxResultBytes else { truncated = true; break search }
                bytes += hit.utf8.count + 1
                hits.append(hit)
            }
        }
        if truncated { hits.append("[truncated: showed \(hits.count) lines]") }
        if tooLarge > 0 { hits.append("[skipped \(tooLarge) file(s) larger than \(MacWorkspaceFolder.maxFileBytes / (1024 * 1024)) MiB]") }
        return hits.joined(separator: "\n")
    }

    /// Stops in the middle of a line too: some expressions take for ever on a long one.
    private func matches(_ expression: NSRegularExpression, _ text: String) throws -> Bool {
        if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
        var hit = false
        expression.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if match != nil { hit = true }
            if hit || cancel.isCancelled { stop.pointee = true }
        }
        if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
        return hit
    }

    // MARK: Bash

    private func bash(_ args: MacToolArguments) throws -> String {
        let command = try args.nonEmpty("command")
        let input = try args.optionalPath("cwd")
        let cwd = try folder.resolve(input)
        guard MacWorkspaceFolder.info(cwd)?.kind == .folder else { throw MacWorkspaceError("Bash cwd is not a directory: \(input)") }
        let timeout = try args.integer("timeout_ms", default: 30_000, in: 100...300_000)
        let run = try shell.run(command, in: cwd, timeout: TimeInterval(timeout) / 1000, cap: Self.maxResultBytes, cancel: cancel)
        var parts = ["exitCode: \(run.exitCode.map(String.init) ?? "null")"]
        if run.timedOut { parts.append("timedOut: true") }
        if run.cancelled { parts.append("cancelled: true") }
        parts += run.notes.map { "note: \($0)" }
        for (name, captured) in [("stdout", run.stdout), ("stderr", run.stderr)] {
            let text = captured.text + (captured.truncated ? "\n...[\(name) truncated]" : "")
            if !text.isEmpty { parts.append("\(name):\n\(text)") }
        }
        let text = parts.joined(separator: "\n")
        if run.exitCode != 0 { throw MacWorkspaceError(text) }
        return text
    }
}

/// The user's shell, started like a login shell in a folder.
struct MacWorkspaceShell: Sendable {
    /// "auto", "zsh" or "bash".
    var preference = "auto"
    var path: MacToolPath

    func run(_ command: String, in folder: String, timeout: TimeInterval, cap: Int, cancel: MacCancelToken) throws -> MacProcessRunner.Output {
        let wanted = preference == "bash" ? "/bin/bash" : "/bin/zsh"
        let shell = FileManager.default.isExecutableFile(atPath: wanted) ? wanted : "/bin/sh"
        return try MacProcessRunner.run(.init(executable: shell, arguments: ["-lc", command], directory: folder,
                                              environment: path.environment(), timeout: timeout, cap: cap), cancel: cancel)
    }
}
