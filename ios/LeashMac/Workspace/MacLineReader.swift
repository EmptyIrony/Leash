import Darwin
import Foundation

/// Reads a text file line by line without holding all of it. Lines come without their "\n" or "\r\n".
final class MacLineReader {
    struct Line {
        var bytes: [UInt8]
        /// It is longer than was asked for: the rest was skipped.
        var truncated: Bool
    }

    private let fd: Int32
    private let limit: Int
    private var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var start = 0
    private var end = 0
    private var total = 0
    /// Something in the first 8 KB that text does not have.
    private(set) var isBinary = false

    init(_ path: String, limit: Int = MacWorkspaceFolder.maxFileBytes) throws {
        fd = open(path, O_RDONLY | O_CLOEXEC)
        self.limit = limit
        guard fd >= 0 else { throw MacWorkspaceError(String(cString: strerror(errno))) }
        while end < 8192, try fill() {}
        isBinary = buffer[..<min(end, 8192)].contains(0)
    }

    deinit { if fd >= 0 { close(fd) } }

    /// Reads more behind what is there; false at the end of the file.
    private func fill() throws -> Bool {
        if start == end { start = 0; end = 0 }
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + end, $0.count - end) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw MacWorkspaceError("read failed: " + String(cString: strerror(errno))) }
            end += count
            total += count
            guard total <= limit else { throw MacWorkspaceError("file grew past the \(limit) byte limit while reading") }
            return count > 0
        }
    }

    /// The next line, at most `cap` bytes of it; nil at the end of the file.
    func next(cap: Int) throws -> Line? {
        var line = Line(bytes: [], truncated: false)
        var any = false
        while true {
            if start == end, try !fill() { break }
            any = true
            let newline = buffer[start..<end].firstIndex(of: 10)
            let stop = newline ?? end
            let room = max(0, cap - line.bytes.count)
            line.bytes.append(contentsOf: buffer[start..<min(stop, start + room)])
            if stop - start > room { line.truncated = true }
            start = newline.map { $0 + 1 } ?? end
            if newline != nil { break }
        }
        guard any else { return nil }
        if !line.truncated, line.bytes.last == 13 { line.bytes.removeLast() }
        return line
    }
}
