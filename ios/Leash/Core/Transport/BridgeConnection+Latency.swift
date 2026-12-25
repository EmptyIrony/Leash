import Foundation

extension BridgeConnection {
    /// Sends one prompt ping shortly after connecting while on screen so the status line gets an initial RTT sample
    /// without adding any background wakeups.
    func runInitialLatencyPing(gen: Int) async {
        guard visible else { return }
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, gen == generation, visible, let t = task else { return }
        ping(t, gen: gen, patience: LinkTiming.pong)
    }
}
