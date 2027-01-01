import Darwin
import Foundation

/// Runs one child process to its end: the shell, git and MCP servers over stdio all go through here.
///
/// - stdout and stderr are read at the same time and kept up to a cap; what comes after it is read and dropped, so a child
///   never blocks on a full pipe.
/// - stdin is /dev/null, a text, or a conversation (`Talk`).
/// - The child leads a process group of its own. Time limit and cancel end the whole group, and what the child started
///   outside of it: SIGTERM, then SIGKILL.
/// - Once the child itself has exited, the call returns, also when something it left in the background holds the pipes.
///   That process lives on, and its output is still read (and dropped).
///
/// Blocks the calling thread: use it from `MacWorkerThread`.
enum MacProcessRunner {
    struct Command: Sendable {
        var executable: String
        var arguments: [String] = []
        var directory: String?
        var environment: [String: String]
        var timeout: TimeInterval
        /// For its stdin.
        var input: Data?
        /// Bytes kept of each of the two outputs.
        var cap = 128 * 1024
        /// stderr goes where stdout goes, in the order it is written.
        var mergesErrors = false
        /// How long a cancel may take to be seen.
        var patience: TimeInterval = 0.05
    }

    struct Captured: Sendable {
        var data = Data()
        var truncated = false
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    struct Output: Sendable {
        /// 128 and the signal when one ended it, as a shell has it. Nil when the time ran out or it was cancelled.
        var exitCode: Int32?
        var stdout = Captured()
        var stderr = Captured()
        var timedOut = false
        var cancelled = false
        /// What went wrong while stopping it.
        var notes: [String] = []
    }

    /// A conversation over stdin and stdout. stdin stays open until `done`.
    struct Talk {
        struct Reply {
            var send = Data()
            /// Nothing more is wanted: the call returns, and the child is ended behind its back.
            var done = false
        }
        var opening: Data
        var receive: (Data) throws -> Reply
    }

    /// How long a group may take to end after SIGTERM, and after SIGKILL.
    static let termGrace: TimeInterval = 2
    static let killGrace: TimeInterval = 2
    /// How long output may still come after the child has exited.
    static let drainGrace: TimeInterval = 1
    /// How often what the child has started is noted: often at first, for a shell that only starts something is soon gone.
    private static let lookFirst: TimeInterval = 0.02
    private static let lookEvery: TimeInterval = 0.5

    /// `receive` gets stdout piece by piece, all of it, and the result has none.
    static func run(_ command: Command, cancel: MacCancelToken, talk: Talk? = nil, receive: ((Data) -> Void)? = nil) throws -> Output {
        if cancel.isCancelled { return Output(cancelled: true) }
        return try follow(try MacChildProcess(command, keepsInput: talk != nil || command.input != nil), command, cancel: cancel, talk: talk, receive: receive)
    }

    /// The same for a child that was started before.
    static func follow(_ child: MacChildProcess, _ command: Command, cancel: MacCancelToken, talk: Talk? = nil, receive: ((Data) -> Void)? = nil) throws -> Output {
        var output = Output()
        var unsent = talk?.opening ?? command.input ?? Data()
        let deadline = now() + command.timeout
        var stoppedAt: TimeInterval?
        var exitedAt: TimeInterval?
        var pause = lookFirst
        var lookAt = now() + pause

        while true {
            let time = now()
            if exitedAt == nil {
                let exited = child.hasExited()
                if exited { exitedAt = time }
                // the last time while its group is still sure to be its own
                if exited || time >= lookAt {
                    child.look()
                    pause = min(pause * 2, lookEvery)
                    lookAt = time + pause
                }
            }
            if stoppedAt == nil {
                if cancel.isCancelled { output.cancelled = true } else if exitedAt == nil, time >= deadline { output.timedOut = true }
                if output.cancelled || output.timedOut {
                    stoppedAt = time
                    child.signalAll(SIGTERM)
                }
            }
            if let stoppedAt {
                if (exitedAt != nil && child.outputsClosed) || time >= stoppedAt + termGrace { break }
            } else if let exitedAt {
                if child.outputsClosed { break }
                if time >= exitedAt + drainGrace {
                    // something it left in the background holds the pipe
                    if child.out != nil { output.stdout.truncated = true }
                    if child.err != nil { output.stderr.truncated = true }
                    break
                }
            }

            if talk == nil, unsent.isEmpty { child.closeInput() }
            let patience = min(command.patience * (child.outputsClosed ? 0.2 : 1), exitedAt == nil ? max(0.001, lookAt - time) : 1)
            let ready = child.wait(milliseconds: Int32((patience * 1000).rounded(.up)), wantsToWrite: !unsent.isEmpty)
            if ready.err, let data = child.read(.err) { keep(data, in: &output.stderr, cap: command.cap) }
            if ready.out, let data = child.read(.out) {
                if let talk, stoppedAt == nil {
                    let reply: Talk.Reply
                    do { reply = try talk.receive(data) } catch { child.endInBackground(); throw error }
                    unsent.append(reply.send)
                    if reply.done { child.endInBackground(); return output }
                } else if let receive {
                    receive(data)
                } else {
                    keep(data, in: &output.stdout, cap: command.cap)
                }
            }
            if ready.input { child.write(&unsent) }
        }

        // the child is not waited for yet, so its id still names this group and nobody else's
        if stoppedAt != nil { child.signalAll(SIGKILL) }
        let status = child.reap(within: killGrace)
        if status == nil { output.notes.append("the process did not exit within \(Int(killGrace * 1000)) ms after the kill request") }
        if stoppedAt == nil, let status { output.exitCode = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + status & 0x7f }
        child.letGo()
        return output
    }

    private static func keep(_ data: Data, in captured: inout Captured, cap: Int) {
        let room = cap - captured.data.count
        captured.data.append(data.prefix(max(0, room)))
        if data.count > room { captured.truncated = true }
    }

    static func now() -> TimeInterval { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
}
