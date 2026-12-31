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
        switch try follow(input) {
        case .found(let path): return path
        case .missing(let existing, let rest): return rest.reduce(existing) { ($0 == "/" ? "" : $0) + "/" + $1 }
        case .deadLink, .elsewhere: throw MacWorkspaceError("path escapes workspace root: \(input)")
        }
    }

    /// The same for something that must be there.
    func existing(_ input: String) throws -> String {
        guard case .found(let path) = try follow(input) else { throw MacWorkspaceError("File does not exist: \(input)") }
        return path
    }

    private func follow(_ input: String) throws -> MacPathWalk.End {
        guard !input.isEmpty else { throw MacWorkspaceError("path must not be empty") }
        guard !input.contains("\0") else { throw MacWorkspaceError("path must not contain a NUL byte") }
        let escapes = MacWorkspaceError("path escapes workspace root: \(input)")
        var spelled = input
        if !input.hasPrefix("/") {
            var depth = 0
            for part in input.split(separator: "/") where part != "." {
                depth += part == ".." ? -1 : 1
                if depth < 0 { throw escapes }
            }
            spelled = root + "/" + input
        }
        let end = MacPathWalk.follow(MacPathWalk.normalized(spelled), near: [root])
        switch end {
        case .found(let real), .missing(let real, _): guard MacPath.isInside(real, root) else { throw escapes }
        case .deadLink: throw MacWorkspaceError("cannot resolve path '\(input)': a link in it leads nowhere")
        case .elsewhere: throw escapes
        }
        return end
    }

    /// Relative to the root, "." for the root itself.
    func relative(_ path: String) -> String { path == root ? "." : Self.relative(path, to: root) }

    static func relative(_ path: String, to base: String) -> String {
        guard path != base, MacPath.isInside(path, base) else { return path == base ? "" : path }
        return String(path.dropFirst(base == "/" ? 1 : base.count + 1))
    }

    enum Kind { case file, folder, link, other }

    struct Info {
        let kind: Kind
        let size: Int
        let mode: mode_t
        /// Seconds since 1970.
        let modified: TimeInterval
        /// See `MacCloudFiles`.
        let isNotHere: Bool

        init(_ info: stat) {
            switch info.st_mode & S_IFMT {
            case S_IFREG: kind = .file
            case S_IFDIR: kind = .folder
            case S_IFLNK: kind = .link
            default: kind = .other
            }
            size = Int(info.st_size)
            mode = info.st_mode & 0o7777
            modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
            isNotHere = MacCloudFiles.isNotHere(info)
        }
    }

    /// Follows a link at the end, unless `link` asks for the link itself.
    static func info(_ path: String, link: Bool = false) -> Info? {
        var info = stat()
        return (link ? lstat(path, &info) : stat(path, &info)) == 0 ? Info(info) : nil
    }

    /// The first `count` bytes of a file; nil when it does not open. Does not wait for a pipe that took its place.
    static func head(_ path: String, _ count: Int) -> [UInt8]? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var bytes = [UInt8](repeating: 0, count: count)
        var end = 0
        while end < count {
            let got = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + end, count - end) }
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { return nil }
            if got == 0 { break }
            end += got
        }
        return Array(bytes[..<end])
    }

    /// Refuses a file that would have to be downloaded first.
    static func checkIsHere(_ info: Info, _ name: String) throws {
        guard info.isNotHere else { return }
        throw MacWorkspaceError("\(name) is in the cloud and not downloaded to this Mac. Download it first: `brctl download <path>` through Bash for iCloud Drive, or the user does it in Finder.")
    }

    // MARK: walking

    struct Found {
        let path: String
        let info: Info
    }

    /// Folders of files nobody wrote, left out of a search unless it names them.
    private static let skipped: Set<String> = [".git", "node_modules", "target", ".gradle", "build", ".idea", "DerivedData"]

    /// The regular files under `base` whose path from there `fits`, without following links or entering another volume.
    /// `asked`: what the search named. `unfinished`: not every file was looked at.
    func files(under base: String, asked: String, limit: Int = 200_000, cancel: MacCancelToken, fits: (String) -> Bool) throws -> (files: [Found], unfinished: Bool) {
        let skipped = Self.skipped.filter { !asked.contains($0) }
        let place = MacPathWalk.remotePlace(base)
        var found: [Found] = []
        var unfinished = false
        var seen = 0
        var open = [base]
        while let folder = open.popLast() {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder))?.sorted() ?? [] {
                if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
                let path = (folder == "/" ? "" : folder) + "/" + name
                guard !skipped.contains(name), MacPathWalk.remotePlace(path) == place, let info = Self.info(path, link: true) else { continue }
                switch info.kind {
                case .folder:
                    if info.isNotHere { unfinished = true } else { open.append(path) }
                case .file:
                    seen += 1
                    if seen > limit { return (found, true) }
                    if fits(Self.relative(path, to: base)) { found.append(Found(path: path, info: info)) }
                case .link, .other: break
                }
            }
        }
        return (found, unfinished)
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
