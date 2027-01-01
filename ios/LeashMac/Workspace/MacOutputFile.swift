import Foundation

/// The output file of a command while it grows: whole lines in UTF-8, from the start up to a limit, and at the end what
/// came last.
final class MacOutputFile: @unchecked Sendable {
    /// How much of the end is kept for the tail and for the end of a file that was too long.
    static let recentBytes = 64 * 1024

    private let lock = NSLock()
    /// Nil once it is finished.
    private var file: Int32?
    private let limit: Int
    private var written = 0
    /// The line that is not complete yet.
    private var pending: [UInt8] = []
    /// The end of what came, and up to as much again before it.
    private var recent: [UInt8] = []
    /// Bytes that came after the file was full.
    private var skipped = 0
    private var lineCount = 0
    private var omitted = 0

    /// Lines in the file, and the bytes it does not have.
    var counts: (lines: Int, leftOut: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (lineCount, omitted)
    }

    /// A new file only this user can read.
    init(_ path: String, limit: Int = 8 * 1024 * 1024) throws {
        self.limit = limit
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MacWorkspaceError("cannot create the output file \(path): \(String(cString: strerror(errno)))") }
        file = fd
    }

    deinit { if let file { close(file) } }

    func add(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard file != nil else { return }
        pending += data
        let whole: Int
        if let end = pending.lastIndex(of: 10) {
            whole = end + 1
        } else if pending.count > 8192 {
            // a line without an end: whole characters of it
            whole = pending.count - MacCapturedOutput.unfinished(pending)
        } else {
            return
        }
        put(Self.text(pending[..<whole]))
        pending.removeFirst(whole)
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return }
        if !pending.isEmpty { put(Self.text(pending[...])) }
        pending = []
        if skipped > 0 {
            let end = lastLines(min(skipped, Self.recentBytes))
            omitted = max(0, skipped - end.count)
            write(Array("\n... [\(omitted) bytes left out] ...\n\n".utf8) + end)
        }
        close(file)
        self.file = nil
    }

    /// The last lines, at most `max` bytes.
    func end(_ max: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: lastLines(max), as: UTF8.self)
    }

    private func lastLines(_ max: Int) -> [UInt8] {
        let all = Self.last(recent, Self.recentBytes) + Self.text(pending[...])
        if all.count <= max { return all }
        let last = Self.last(all, max)
        // a line that is longer than that is shown from the middle
        guard let end = last.firstIndex(of: 10), end < last.count - 1 else { return last }
        return Array(last[(end + 1)...])
    }

    /// `Read` takes text without NUL; a CR before the LF only gets in the way.
    private static func text(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let clean = Array(String(decoding: bytes, as: UTF8.self).utf8)
        guard clean.contains(0) || clean.contains(13) else { return clean }
        return clean.enumerated().filter { at, byte in byte != 0 && !(byte == 13 && at + 1 < clean.count && clean[at + 1] == 10) }.map(\.element)
    }

    private func put(_ bytes: [UInt8]) {
        recent += bytes
        if recent.count > 2 * Self.recentBytes { recent = Self.last(recent, Self.recentBytes) }
        if skipped > 0 || written + bytes.count > limit { skipped += bytes.count } else { write(bytes) }
    }

    private func write(_ bytes: [UInt8]) {
        guard let file else { return }
        var at = 0
        while at < bytes.count {
            let count = bytes[at...].withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            // a full disk must not stop the command
            guard count > 0 else { break }
            at += count
        }
        written += at
        lineCount += bytes[..<at].filter { $0 == 10 }.count
    }

    private static func last(_ bytes: [UInt8], _ max: Int) -> [UInt8] {
        if bytes.count <= max { return bytes }
        return Array(bytes.suffix(max).drop { $0 & 0xC0 == 0x80 })
    }
}
