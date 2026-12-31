import Darwin
import Foundation

/// Executes path-confined workspace tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`), Inspector file ops
/// (`Browse`, `ReadFile`, `ReadFileChunk`), and `!` shell commands on this Mac for a bridge-hosted session.
final class MacLocalWorkspaceExecutor: @unchecked Sendable {
    private let lock = NSLock()
    private var runningProcs: [String: Process] = [:]
    private var pathLocks: [String: NSLock] = [:]

    private func withPathLock<T>(_ path: String, _ body: () throws -> T) rethrows -> T {
        lock.lock()
        let pl = pathLocks[path] ?? {
            let l = NSLock()
            pathLocks[path] = l
            return l
        }()
        lock.unlock()
        pl.lock()
        defer { pl.unlock() }
        return try body()
    }

    func cancel(id: String) {
        lock.lock()
        let proc = runningProcs.removeValue(forKey: id)
        lock.unlock()
        if let proc, proc.isRunning { proc.terminate() }
    }

    func execute(
        req: WorkspaceRequestPush,
        config: MacLocalWorkspaceConfig,
        mcp: MacLocalMcpManager
    ) async -> WorkspaceResponseFrame {
        do {
            let payloadData = Data(req.payload.utf8)
            let payloadObj = (try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]) ?? [:]
            switch req.kind {
            case .mcpListTools:
                let allow = payloadObj["servers"] as? [String]
                let out = await mcp.listToolsJSON(allowedIds: allow)
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: out, error: nil)
            case .mcpCallTool:
                guard let serverId = payloadObj["serverId"] as? String,
                      let tool = payloadObj["tool"] as? String
                else { throw wsError("missing serverId or tool") }
                let args = (payloadObj["arguments"] as? [String: Any]) ?? [:]
                let out = try await mcp.callTool(serverId: serverId, tool: tool, arguments: args)
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: out, error: nil)
            case .readSkill:
                guard let name = payloadObj["name"] as? String, !name.isEmpty else { throw wsError("missing skill name") }
                let rel = payloadObj["file"] as? String
                let text = try MacLocalSkillScanner.readSkill(
                    name: name, relativeFile: rel, skillPaths: config.skillPaths,
                    disabledSkills: Set(config.disabledSkills), projectRoot: req.root
                )
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: textResultJson(text), error: nil)
            case .workspaceTool:
                let root = try validatedRoot(req.root, allowedRoots: config.allowedRoots)
                guard let tool = payloadObj["tool"] as? String else { throw wsError("missing tool") }
                let args = (payloadObj["arguments"] as? [String: Any]) ?? [:]
                let out = try runWorkspaceTool(reqId: req.id, tool: tool, args: args, root: root, shellPref: config.shellPreference)
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: textResultJson(out), error: nil)
            case .browse:
                let root = try validatedRoot(req.root, allowedRoots: config.allowedRoots)
                let targetPath = (payloadObj["path"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? root.path
                let res = try runBrowse(path: targetPath, root: root)
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: try encodeJson(res), error: nil)
            case .readFile:
                let root = try validatedRoot(req.root, allowedRoots: config.allowedRoots)
                let res = try runReadFile(payload: payloadObj, root: root)
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: res, error: nil)
            case .readFileChunk:
                let root = try validatedRoot(req.root, allowedRoots: config.allowedRoots)
                let res = try runReadFileChunk(payload: payloadObj, root: root)
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: try encodeJson(res), error: nil)
            case .shell:
                let root = try validatedRoot(req.root, allowedRoots: config.allowedRoots)
                let cmd = (payloadObj["command"] as? String) ?? ""
                let res = try runShellDict(reqId: req.id, command: cmd, root: root, timeoutSec: 120, shellPref: config.shellPreference)
                let data = try JSONSerialization.data(withJSONObject: res)
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: String(decoding: data, as: UTF8.self), error: nil)
            case .worktree:
                let out = try MacLocalWorktree.execute(payload: payloadObj, allowedRoots: config.allowedRoots) { raw, allow in
                    try self.validatedRoot(raw, allowedRoots: allow)
                }
                return WorkspaceResponseFrame(id: req.id, ok: true, payload: out, error: nil)
            case .projectContext:
                throw wsError("projectContext is not supported by this version of Leash on macOS")
            }
        } catch {
            return WorkspaceResponseFrame(id: req.id, ok: false, payload: nil, error: error.localizedDescription)
        }
    }

    // MARK: - Path Confinement

    private func validatedRoot(_ raw: String?, allowedRoots: [String]) throws -> URL {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            throw wsError("workspace root is missing")
        }
        let expanded = MacLocalWorkspaceConfig.expandTilde(raw)
        let resolved = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else {
            throw wsError("workspace root does not exist: \(raw)")
        }
        if !allowedRoots.isEmpty && !MacLocalWorktree.isManagedWorktreeDir(resolved) {
            let permitted = allowedRoots.contains { allow in
                let a = URL(fileURLWithPath: MacLocalWorkspaceConfig.expandTilde(allow)).standardizedFileURL.resolvingSymlinksInPath().path
                let prefix = a.hasSuffix("/") ? a : a + "/"
                return resolved.path == a || resolved.path.hasPrefix(prefix)
            }
            guard permitted else { throw wsError("folder is outside allowed workspace folders in Settings") }
        }
        return resolved
    }

    private func lstatExists(_ path: String) -> Bool {
        var st = Darwin.stat()
        return Darwin.lstat(path, &st) == 0
    }

    private func confinedURL(_ path: String, root: URL, mustExist: Bool) throws -> URL {
        guard !path.contains("\0") else { throw wsError("invalid path") }
        let candidate: URL
        if path.hasPrefix("/") {
            candidate = URL(fileURLWithPath: path).standardizedFileURL
        } else {
            candidate = root.appendingPathComponent(path).standardizedFileURL
        }
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let resolved: URL
        if mustExist {
            guard FileManager.default.fileExists(atPath: candidate.path) else {
                throw wsError("file not found: \(path)")
            }
            resolved = candidate.resolvingSymlinksInPath()
        } else {
            // Walk up from candidate itself using lstat so existing symlinks and dangling symlinks at the target
            // path are caught and cannot escape the workspace root.
            var probe = candidate
            var missing: [String] = []
            while !lstatExists(probe.path) {
                let name = probe.lastPathComponent
                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path { throw wsError("path '\(path)' escapes workspace root") }
                missing.append(name)
                probe = parent
            }
            guard FileManager.default.fileExists(atPath: probe.path) else {
                throw wsError("cannot resolve path '\(path)'")
            }
            let canonical = probe.resolvingSymlinksInPath()
            guard canonical.path == root.path || canonical.path.hasPrefix(rootPrefix) else {
                throw wsError("path '\(path)' escapes workspace root")
            }
            var out = canonical
            for seg in missing.reversed() { out = out.appendingPathComponent(seg) }
            resolved = out.standardizedFileURL
        }
        guard resolved.path == root.path || resolved.path.hasPrefix(rootPrefix) else {
            throw wsError("path '\(path)' escapes workspace root")
        }
        return resolved
    }

    // MARK: - Workspace Tools

    private func runWorkspaceTool(reqId: String, tool: String, args: [String: Any], root: URL, shellPref: String) throws -> String {
        switch tool {
        case "Read":
            guard let p = args["path"] as? String, !p.isEmpty else { throw wsError("path required") }
            let url = try confinedURL(p, root: root, mustExist: true)
            let data = try Data(contentsOf: url)
            if data.prefix(8000).contains(0) { throw wsError("cannot read binary file as text: \(p)") }
            let text = String(decoding: data.prefix(256 * 1024), as: UTF8.self)
            let lines = text.components(separatedBy: "\n")
            let offset = max(1, (args["offset"] as? Int) ?? 1)
            let limit = max(1, min(2000, (args["limit"] as? Int) ?? 2000))
            if offset > lines.count { return "(file has \(lines.count) lines; offset \(offset) is past EOF)" }
            let slice = lines[(offset - 1)..<min(lines.count, offset - 1 + limit)]
            return slice.enumerated().map { String(format: "%6d\t%@", offset + $0.offset, $0.element) }.joined(separator: "\n")

        case "Write":
            guard let p = args["path"] as? String, !p.isEmpty else { throw wsError("path required") }
            let content = (args["content"] as? String) ?? ""
            let initial = try confinedURL(p, root: root, mustExist: false)
            return try withPathLock(initial.path) {
                let url = try confinedURL(p, root: root, mustExist: false)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    throw wsError("cannot write to a directory: \(p)")
                }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let finalUrl = try confinedURL(p, root: root, mustExist: false)
                try Data(content.utf8).write(to: finalUrl, options: .atomic)
                return "Wrote \(content.utf8.count) bytes to \(p)"
            }

        case "Edit":
            guard let p = args["path"] as? String, !p.isEmpty,
                  let oldStr = args["old_string"] as? String, !oldStr.isEmpty,
                  let newStr = args["new_string"] as? String
            else { throw wsError("path, old_string, and new_string required") }
            let replaceAll = (args["replace_all"] as? Bool) ?? false
            let initial = try confinedURL(p, root: root, mustExist: true)
            return try withPathLock(initial.path) {
                let url = try confinedURL(p, root: root, mustExist: true)
                let original = try String(contentsOf: url, encoding: .utf8)
                let parts = original.components(separatedBy: oldStr)
                let count = parts.count - 1
                guard count > 0 else { throw wsError("old_string not found in \(p)") }
                if !replaceAll && count > 1 { throw wsError("old_string matched \(count) times in \(p); set replace_all or provide more context") }
                let updated = replaceAll ? original.replacingOccurrences(of: oldStr, with: newStr)
                    : parts[0] + newStr + parts.dropFirst().joined(separator: oldStr)
                try Data(updated.utf8).write(to: url, options: .atomic)
                return "Updated \(p) (\(replaceAll ? count : 1) replacement\(count > 1 && replaceAll ? "s" : ""))"
            }

        case "Glob":
            let pattern = (args["pattern"] as? String) ?? "*"
            let base = (args["path"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let start = try base.map { try confinedURL($0, root: root, mustExist: true) } ?? root
            let matches = walkFiles(under: start, root: root, maxFiles: 500) { rel in globMatch(pattern: pattern, path: rel) }
            return matches.isEmpty ? "(no matches)" : matches.joined(separator: "\n")

        case "Grep":
            guard let pattern = args["pattern"] as? String, !pattern.isEmpty else { throw wsError("pattern required") }
            let base = (args["path"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let globPat = (args["glob"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let start = try base.map { try confinedURL($0, root: root, mustExist: true) } ?? root
            let regex = try NSRegularExpression(pattern: pattern, options: [])
            var hits: [String] = []
            for rel in walkFiles(under: start, root: root, maxFiles: 2000, predicate: { globPat == nil || globMatch(pattern: globPat!, path: $0) }) {
                let u = root.appendingPathComponent(rel)
                guard let data = try? Data(contentsOf: u), data.count <= 512 * 1024, !data.prefix(2048).contains(0),
                      let text = String(data: data, encoding: .utf8) else { continue }
                for (i, line) in text.components(separatedBy: "\n").enumerated() {
                    let range = NSRange(line.startIndex..., in: line)
                    if regex.firstMatch(in: line, range: range) != nil {
                        hits.append("\(rel):\(i + 1):\(line.prefix(300))")
                        if hits.count >= 200 { break }
                    }
                }
                if hits.count >= 200 { break }
            }
            return hits.isEmpty ? "(no matches)" : hits.joined(separator: "\n")

        case "Bash":
            let cmd = (args["command"] as? String) ?? ""
            let timeoutSec = min(600, max(5, Double((args["timeout_ms"] as? Int) ?? 120_000) / 1000.0))
            let r = try runShellDict(reqId: reqId, command: cmd, root: root, timeoutSec: timeoutSec, shellPref: shellPref)
            let stdout = (r["stdout"] as? String) ?? ""
            let stderr = (r["stderr"] as? String) ?? ""
            let code = (r["exitCode"] as? Int) ?? 0
            var out = stdout
            if !stderr.isEmpty { out += (out.isEmpty ? "" : "\n") + stderr }
            if code != 0 { out += (out.isEmpty ? "" : "\n") + "[exit code \(code)]" }
            return out.isEmpty ? "(no output)" : out

        default:
            throw wsError("unknown workspace tool: \(tool)")
        }
    }

    private func runShellDict(reqId: String, command: String, root: URL, timeoutSec: TimeInterval, shellPref: String) throws -> [String: Any] {
        let proc = Process()
        let shell = shellPref == "bash" ? "/bin/bash" : "/bin/zsh"
        proc.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/sh")
        proc.arguments = ["-lc", command]
        proc.currentDirectoryURL = root
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        lock.lock(); runningProcs[reqId] = proc; lock.unlock()
        defer {
            lock.lock(); runningProcs.removeValue(forKey: reqId); lock.unlock()
            if proc.isRunning { proc.terminate() }
        }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        let timedOutBox = LockedFlag()
        timer.schedule(deadline: .now() + timeoutSec)
        timer.setEventHandler {
            timedOutBox.set()
            if proc.isRunning { proc.terminate() }
        }
        timer.resume()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        timer.cancel()
        let cap = 256 * 1024
        let truncated = outData.count > cap || errData.count > cap
        return [
            "stdout": String(decoding: outData.prefix(cap), as: UTF8.self),
            "stderr": String(decoding: errData.prefix(cap), as: UTF8.self),
            "exitCode": Int(proc.terminationStatus),
            "timedOut": timedOutBox.get(),
            "truncated": truncated,
        ]
    }

    // MARK: - Inspector Browse & Read

    private func runBrowse(path: String, root: URL) throws -> BrowseResult {
        let dir = try confinedURL(path, root: root, mustExist: true)
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(atPath: dir.path)
        var dirs: [String] = []
        var files: [String] = []
        for name in items where !name.hasPrefix(".") {
            var isDir: ObjCBool = false
            let full = dir.appendingPathComponent(name).path
            if fm.fileExists(atPath: full, isDirectory: &isDir) {
                if isDir.boolValue { dirs.append(name) } else { files.append(name) }
            }
        }
        dirs.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        files.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        if files.count > 500 { files = Array(files.prefix(500)) }
        let isGit = fm.fileExists(atPath: dir.appendingPathComponent(".git").path)
        let parent = dir.path == root.path ? nil : dir.deletingLastPathComponent().path
        return BrowseResult(path: dir.path, parent: parent, isGit: isGit, dirs: dirs, files: files)
    }

    private func runReadFile(payload: [String: Any], root: URL) throws -> String {
        guard let p = payload["path"] as? String, !p.isEmpty else { throw wsError("path required") }
        let url = try confinedURL(p, root: root, mustExist: true)
        let data = try Data(contentsOf: url)
        let binary = data.prefix(8000).contains(0)
        if (payload["mode"] as? String) == "base64" {
            let cap = min(32 * 1024 * 1024, (payload["maxBytes"] as? Int) ?? (32 * 1024 * 1024))
            guard data.count <= cap else { throw wsError("file exceeds size limit") }
            return try encodeJson(FileData(path: url.path, size: data.count, mimeType: mimeType(for: url.path), binary: binary, data: data.base64EncodedString()))
        }
        let cap = min(4 * 1024 * 1024, max(1, (payload["maxBytes"] as? Int) ?? (512 * 1024)))
        let slice = data.prefix(cap)
        let text = binary ? nil : String(decoding: slice, as: UTF8.self)
        return try encodeJson(FileText(path: url.path, size: data.count, truncated: data.count > cap, binary: binary, text: text))
    }

    private func runReadFileChunk(payload: [String: Any], root: URL) throws -> FileChunk {
        guard let p = payload["path"] as? String, !p.isEmpty else { throw wsError("path required") }
        let url = try confinedURL(p, root: root, mustExist: true)
        let offset = max(0, (payload["offset"] as? Int) ?? 0)
        let length = min(4 * 1024 * 1024, max(1, (payload["length"] as? Int) ?? (1024 * 1024)))
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? Int) ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(min(offset, size)))
        let chunk = (try? handle.read(upToCount: length)) ?? Data()
        let binary = offset == 0 && chunk.prefix(8000).contains(0)
        return FileChunk(
            path: url.path, size: size, offset: offset, bytes: chunk.count,
            eof: offset + chunk.count >= size || chunk.isEmpty,
            mimeType: mimeType(for: url.path), binary: binary, data: chunk.base64EncodedString()
        )
    }

    private func walkFiles(under start: URL, root: URL, maxFiles: Int, predicate: (String) -> Bool) -> [String] {
        let skip: Set<String> = [".git", "node_modules", "target", ".build", "DerivedData", "build"]
        guard let enumerator = FileManager.default.enumerator(
            at: start, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var out: [String] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if skip.contains(name) { enumerator.skipDescendants(); continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            let rel = url.path.hasPrefix(rootPrefix) ? String(url.path.dropFirst(rootPrefix.count)) : url.lastPathComponent
            if predicate(rel) {
                out.append(rel)
                if out.count >= maxFiles { break }
            }
        }
        return out.sorted()
    }

    private func globMatch(pattern: String, path: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*\\*/", with: "(.*/)?")
            .replacingOccurrences(of: "\\*\\*", with: ".*")
            .replacingOccurrences(of: "\\*", with: "[^/]*")
            .replacingOccurrences(of: "\\?", with: "[^/]")
        let anchored = "^" + (pattern.contains("/") ? "" : "(.*/)?") + escaped + "$"
        return (try? NSRegularExpression(pattern: anchored))?.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }

    private func textResultJson(_ text: String) -> String {
        let obj: [String: Any] = ["content": [["type": "text", "text": text]]]
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func encodeJson<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private func mimeType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "pdf": return "application/pdf"
        case "json": return "application/json"
        case "md": return "text/markdown"
        default: return "application/octet-stream"
        }
    }

    private func wsError(_ message: String) -> Error {
        NSError(domain: "LeashWorkspace", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
