import Foundation

extension BridgeConnection {
    /// How long `callOnce` waits for the connection to come back.
    private static let onceWait: TimeInterval = 2 * 60
    /// How long the bridge remembers a `once` key (bridge-rs server.rs).
    private static let onceMemory: TimeInterval = 15 * 60

    /// Call a method that changes something. When the connection goes before the answer, the call is made again on the
    /// next one under the same key, and the bridge gives the first one's answer instead of doing it twice. Where the
    /// bridge has forgotten it (it was restarted) or does not come back in time, this throws `unanswered`.
    func callOnce(_ method: String, _ params: JSON = [:], timeout: Double? = 30) async throws -> JSON {
        let asked = OnceCall(method: method, params: params)
        unanswered = unanswered.filter { Date().timeIntervalSince($0.value.at) < Self.onceMemory }
        let earlier = unanswered[asked].flatMap { $0.boot != nil && $0.boot == boot ? $0 : nil }
        let key = earlier?.key ?? UUID().uuidString
        let startedAt = Date()
        let firstBoot = boot
        guard state == .connected else { throw BridgeError.notConnected }
        while true {
            let id = nextId; nextId += 1
            do {
                let r = try await exchange(["op": "call", "id": JSON(id), "method": .string(method), "params": params, "once": .string(key)],
                                           id: id, timeout: timeout)
                unanswered[asked] = nil
                return r
            } catch let e as BridgeError where e.isConnectionLost {
                unanswered[asked] = (key, earlier?.at ?? startedAt, firstBoot)
                while state != .connected {
                    guard !Task.isCancelled, Date().timeIntervalSince(startedAt) < Self.onceWait else { throw BridgeError.unanswered }
                    if case .failed = state { throw BridgeError.unanswered }
                    if state == .idle { throw BridgeError.unanswered }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard let firstBoot, boot == firstBoot else { throw BridgeError.unanswered }
            } catch {
                // a timeout says nothing about what the bridge did; any other error is its answer
                if (error as? BridgeError)?.code == BridgeError.timeout.code { unanswered[asked] = (key, earlier?.at ?? startedAt, firstBoot) }
                else { unanswered[asked] = nil }
                throw error
            }
        }
    }
}
