import Foundation

struct BridgeError: LocalizedError {
    let code: Int
    /// With `problem`: the bridge's English, for logs only; the app words the problem itself.
    let message: String
    /// A call the bridge failed itself, as a kind (bridge-rs protocol/errors.rs); nil for an agent's own error.
    var problem: CallProblem? = nil
    /// The name this app shows for `problem`'s agent.
    var agentName: String? = nil
    /// -32020 (conversation open elsewhere): who holds it ("cli", "claude-desktop", …)
    var holder: String? { problem?.holder?.entrypoint }
    var errorDescription: String? { problem.map { $0.text(agentName: agentName) } ?? message }
    static let lockedElsewhere = -32020
    static let changedElsewhere = -32021
    /// bridge/unqueue: the queued message already went out
    static let alreadySent = -32024
    static let notConnected = BridgeError(code: -1, message: "Not connected to the bridge")
    static let timeout = BridgeError(code: -2, message: "Request timed out")
    /// `callOnce`: the connection went before the answer came, and the bridge can no longer say what became of the call.
    static var unanswered: BridgeError {
        BridgeError(code: -5, message: String(localized: "The connection dropped before the answer came. Check whether it went through."))
    }
    /// The connection went (or was not there): nobody answered.
    var isConnectionLost: Bool { code == Self.notConnected.code }
}

/// Why built-in Tailscale could not provide a route to the bridge. `retry` false: only the user can fix it (a new
/// auth key), so the connection stops with `.failed` instead of backing off and trying again.
struct TunnelError: LocalizedError {
    let message: String
    let retry: Bool
    var errorDescription: String? { message }
}
