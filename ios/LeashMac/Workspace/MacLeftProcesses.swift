import Darwin
import Foundation

/// What a child left running when it ended, as `npm run watch &` does.
final class MacLeftProcesses: @unchecked Sendable {
    private let lock = NSLock()
    private var tree: MacProcessTree
    /// The pipes that something still holds open.
    private var outputs: [any DispatchSourceRead]
    private var isStopped = false

    init(_ tree: MacProcessTree, outputs: [any DispatchSourceRead]) { (self.tree, self.outputs) = (tree, outputs) }

    /// Whether all of it has ended. What holds the output open counts, seen or not; but one that was never seen cannot be
    /// stopped, so it does not count any more after `stop`.
    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        outputs.removeAll(where: \.isCancelled)
        tree.look()
        return tree.isEmpty && (isStopped || outputs.isEmpty)
    }

    /// Ends it, behind the caller's back.
    func stop() {
        lock.lock()
        isStopped = true
        lock.unlock()
        Thread.detachNewThread { [self] in
            signal(SIGTERM)
            let deadline = MacProcessRunner.now() + MacProcessRunner.termGrace
            while !isEmpty {
                guard MacProcessRunner.now() < deadline else {
                    // the second time for what was started during the first
                    for _ in 0..<2 { signal(SIGKILL) }
                    return
                }
                usleep(20_000)
            }
        }
    }

    private func signal(_ signal: Int32) {
        lock.lock()
        defer { lock.unlock() }
        tree.look()
        tree.signalEach(signal)
    }
}
