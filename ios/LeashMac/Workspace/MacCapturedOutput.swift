import Foundation

/// The start and the end of what a command writes, at most `cap` bytes in all.
struct MacCapturedOutput {
    private let headCap: Int
    private let tailCap: Int
    private var head: [UInt8] = []
    /// The end of what came after the head, and up to as much again before it.
    private var tail: [UInt8] = []
    private var afterHead = 0

    init(cap: Int) {
        headCap = max(1, cap / 2)
        tailCap = max(1, cap - cap / 2)
    }

    mutating func add(_ data: Data) {
        let first = min(headCap - head.count, data.count)
        head += data.prefix(first)
        let rest = data.dropFirst(first)
        afterHead += rest.count
        tail += rest.suffix(tailCap)
        if tail.count > 2 * tailCap { tail.removeFirst(tail.count - tailCap) }
    }

    func result(exitCode: Int32?, timedOut: Bool) -> WorkspaceBashResult {
        let end = Array(tail.suffix(tailCap))
        let gap = afterHead - end.count
        guard gap > 0 else {
            return WorkspaceBashResult(output: String(decoding: head + end, as: UTF8.self), tail: nil, leftOut: 0, exitCode: exitCode, timedOut: timedOut)
        }
        // a character cut in two at either end of the gap is left out whole
        let torn = end.prefix(3).prefix { $0 & 0xC0 == 0x80 }.count
        let unfinished = Self.unfinished(head)
        return WorkspaceBashResult(output: String(decoding: head.dropLast(unfinished), as: UTF8.self), tail: String(decoding: end.dropFirst(torn), as: UTF8.self),
                                   leftOut: gap + unfinished + torn, exitCode: exitCode, timedOut: timedOut)
    }

    /// How many bytes at the end begin a UTF-8 character that is not complete.
    static func unfinished(_ bytes: [UInt8]) -> Int {
        for (back, byte) in bytes.suffix(3).reversed().enumerated() where byte & 0xC0 != 0x80 {
            let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return length > back + 1 ? back + 1 : 0
        }
        return 0
    }
}
