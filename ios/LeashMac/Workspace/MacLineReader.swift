import Darwin
import Foundation

/// Reads a text file line by line, a big one without holding all of it. Lines come without their "\n" or "\r\n". UTF-16 with
/// its mark, as some Windows programs write it, is read as well.
final class MacLineReader {
    struct Line {
        var bytes: [UInt8]
        /// It is longer than was asked for: the rest was skipped.
        var truncated: Bool

        var text: String { String(decoding: bytes, as: UTF8.self) }
    }

    /// The first 8 KB as they are in the file.
    let head: [UInt8]
    /// Something in them that text does not have.
    let isBinary: Bool
    /// Whether the last line that was read had a line break behind it.
    private(set) var endedWithBreak = false

    private let fd: Int32
    private let limit: Int
    private var buffer: [UInt8]
    private var start = 0
    private var end = 0
    private var total = 0
    /// Everything is in `buffer`.
    private var isWhole = false

    init(_ path: String, limit: Int = MacWorkspaceFolder.maxFileBytes) throws {
        // a pipe that takes the file's place meanwhile must not hold this up
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        self.fd = fd
        self.limit = limit
        buffer = [UInt8](repeating: 0, count: 64 * 1024)
        guard fd >= 0 else {
            (head, isBinary) = ([], false)
            throw MacWorkspaceError(String(cString: strerror(errno)))
        }
        var first = [UInt8](repeating: 0, count: 8192)
        var count = 0
        while count < first.count {
            let got = first.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + count, $0.count - count) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { break }
            count += got
        }
        head = Array(first[..<count])
        let isUTF16 = head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF])
        isBinary = !isUTF16 && head.contains(0)
        buffer.replaceSubrange(0..<count, with: head)
        (end, total) = (count, count)
        if isUTF16 {
            try readWhole()
        } else if head.starts(with: [0xEF, 0xBB, 0xBF]) {
            start = 3 // the mark of a UTF-8 file is not part of its first line
        }
    }

    deinit { if fd >= 0 { close(fd) } }

    private func readWhole() throws {
        var all: [UInt8] = []
        repeat {
            all += buffer[start..<end]
            start = end
        } while try fill()
        buffer = Array((String(data: Data(all), encoding: .utf16) ?? "").utf8)
        (start, end, isWhole) = (0, buffer.count, true)
    }

    /// Reads more behind what is there; false at the end of the file.
    private func fill() throws -> Bool {
        if isWhole { return false }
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
    func next(cap: Int = .max) throws -> Line? {
        var line = Line(bytes: [], truncated: false)
        var any = false
        while true {
            if start == end, try !fill() { break }
            any = true
            let newline = buffer[start..<end].firstIndex(of: 10)
            let stop = newline ?? end
            let room = min(stop - start, max(0, cap - line.bytes.count))
            line.bytes.append(contentsOf: buffer[start..<(start + room)])
            if stop - start > room { line.truncated = true }
            start = newline.map { $0 + 1 } ?? end
            endedWithBreak = newline != nil
            if endedWithBreak { break }
        }
        guard any else { return nil }
        if !line.truncated, line.bytes.last == 13 { line.bytes.removeLast() }
        return line
    }
}
