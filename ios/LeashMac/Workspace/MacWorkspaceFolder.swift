import Darwin
import Foundation

/// The files of one workspace, never outside its root. Follows bridge-rs/src/workspace/mod.rs, which is the reference.
struct MacWorkspaceFolder: Sendable {
    /// Canonical.
    let root: String

    /// Largest file read as a whole or searched.
    static let maxFileBytes = 16 * 1024 * 1024

    // MARK: paths

    /// Where `input` really is, links followed. It need not exist, but what does exist of it must be inside the root.
    /// Relative to the root; an absolute path is taken as well, when it is inside.
    func resolve(_ input: String) throws -> String {
        guard !input.isEmpty else { throw MacWorkspaceError("path must not be empty") }
        guard !input.contains("\0") else { throw MacWorkspaceError("path must not contain a NUL byte") }
        let escapes = MacWorkspaceError("path escapes workspace root: \(input)")
        let absolute = input.hasPrefix("/")
        var parts: [Substring] = []
        for part in input.split(separator: "/") where part != "." {
            guard part == ".." else { parts.append(part); continue }
            if parts.popLast() == nil, !absolute { throw escapes }
        }
        var probe = (absolute ? "" : root == "/" ? "" : root) + parts.map { "/" + $0 }.joined()
        var missing: [String] = []
        while !probe.isEmpty, !MacPath.hasEntry(probe) {
            missing.append((probe as NSString).lastPathComponent)
            probe = String(probe[..<(probe.lastIndex(of: "/") ?? probe.startIndex)])
        }
        guard let canonical = MacPath.canonical(probe.isEmpty ? "/" : probe) else {
            throw MacWorkspaceError("cannot resolve path '\(input)': a link in it leads nowhere")
        }
        guard MacPath.isInside(canonical, root) else { throw escapes }
        return missing.reversed().reduce(canonical) { ($0 == "/" ? "" : $0) + "/" + $1 }
    }

    /// Relative to the root, "." for the root itself.
    func relative(_ path: String) -> String { path == root ? "." : Self.relative(path, to: root) }

    static func relative(_ path: String, to base: String) -> String {
        guard path != base, MacPath.isInside(path, base) else { return path == base ? "" : path }
        return String(path.dropFirst(base == "/" ? 1 : base.count + 1))
    }

    enum Kind { case file, folder, other }

    /// Follows a link at the end.
    static func info(_ path: String) -> (kind: Kind, size: Int, mode: mode_t)? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let type = info.st_mode & S_IFMT
        return (type == S_IFREG ? .file : type == S_IFDIR ? .folder : .other, Int(info.st_size), info.st_mode & 0o7777)
    }

    // MARK: walking

    private static let skipped: Set<String> = [".git", "target", "node_modules"]

    /// Every regular file under `base` (or `base` itself), without following links.
    func files(under base: String, cancel: MacCancelToken) throws -> [String] {
        if Self.info(base)?.kind == .file { return [base] }
        var found: [String] = []
        var stack = [base]
        while let folder = stack.popLast() {
            if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: folder) } catch {
                if folder == base { throw MacWorkspaceError("cannot read directory \(folder): \(error.localizedDescription)") }
                continue
            }
            for name in names {
                let path = (folder == "/" ? "" : folder) + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: if !Self.skipped.contains(name.lowercased()) { stack.append(path) }
                case S_IFREG: found.append(path)
                default: break
                }
            }
        }
        return found
    }

    // MARK: writing

    /// Replaces the file in one step, through a new one beside it. The file keeps its permissions; `mode` sets them.
    static func write(_ data: Data, to path: String, mode: mode_t? = nil) throws {
        let old = info(path)
        if old?.kind == .folder { throw MacWorkspaceError("cannot write \(path): it is a directory") }
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let temporary = "\(folder)/.\(name.prefix(60)).\(UUID().uuidString.prefix(12)).tmp"
        func failure(_ what: String) -> MacWorkspaceError {
            let reason = String(cString: strerror(errno))
            unlink(temporary)
            return MacWorkspaceError("cannot \(what) \(path): \(reason)")
        }
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode ?? 0o666)
        guard fd >= 0 else { throw failure("write") }
        defer { close(fd) }
        if let keep = mode ?? old?.mode, fchmod(fd, keep) != 0 { throw failure("set the permissions of") }
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw failure("write") }
            rest = rest.dropFirst(count)
        }
        guard fsync(fd) == 0 else { throw failure("write") }
        guard rename(temporary, path) == 0 else { throw failure("replace") }
    }
}

/// One change to a file at a time: a lost update otherwise lets two edits overwrite each other.
final class MacPathLocks: @unchecked Sendable {
    private final class Entry { let lock = NSLock(); var users = 0 }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func withLock<T>(_ path: String, _ body: () throws -> T) rethrows -> T {
        // the file system of a Mac takes "Foo" and "foo" for the same file
        let key = path.lowercased()
        lock.lock()
        let entry = entries[key] ?? Entry()
        entries[key] = entry
        entry.users += 1
        lock.unlock()
        entry.lock.lock()
        defer {
            entry.lock.unlock()
            lock.lock()
            entry.users -= 1
            if entry.users == 0 { entries[key] = nil }
            lock.unlock()
        }
        return try body()
    }
}
