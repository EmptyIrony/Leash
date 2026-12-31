import Foundation

/// Tells work on another thread to stop. Made before the work starts, so a cancel can never come too early to count.
final class MacCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [@Sendable () -> Void] = []

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        let run = handlers
        cancelled = true
        handlers = []
        lock.unlock()
        for handler in run { handler() }
    }

    /// Runs `handler` once: when the cancel comes, or now if it has come.
    func onCancel(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        let late = cancelled
        if !late { handlers.append(handler) }
        lock.unlock()
        if late { handler() }
    }
}

/// The bridge's requests this Mac is working on.
final class MacRequestRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: MacCancelToken] = [:]

    /// The token of a request: called as it arrives, before anything is started for it, and again by whoever runs it.
    @discardableResult
    func begin(_ id: String) -> MacCancelToken {
        lock.lock()
        defer { lock.unlock() }
        if let token = tokens[id] { return token }
        let token = MacCancelToken()
        tokens[id] = token
        return token
    }

    func end(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        tokens[id] = nil
    }

    func cancel(_ id: String) {
        lock.lock()
        let token = tokens[id]
        lock.unlock()
        token?.cancel()
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tokens.isEmpty
    }

    func cancelAll() {
        lock.lock()
        let all = Array(tokens.values)
        lock.unlock()
        for token in all { token.cancel() }
    }
}

/// Blocking work (a child process, a walk through a big folder) on a thread of its own: never on the main thread, and
/// never on Swift's few shared ones.
enum MacWorkerThread {
    static func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                MacCloudFiles.neverDownload()
                continuation.resume(with: Result(catching: body))
            }
            thread.name = "dev.leash.workspace"
            thread.qualityOfService = .userInitiated
            thread.stackSize = 1 << 20
            thread.start()
        }
    }
}
