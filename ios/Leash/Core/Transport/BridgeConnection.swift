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
}

/// Why built-in Tailscale could not provide a route to the bridge. `retry` false: only the user can fix it (a new
/// auth key), so the connection stops with `.failed` instead of backing off and trying again.
struct TunnelError: LocalizedError {
    let message: String
    let retry: Bool
    var errorDescription: String? { message }
}

/// WebSocket link to the bridge. Reconnects with backoff.
@MainActor
final class BridgeConnection: NSObject {
    enum State: Equatable {
        case idle
        case connecting
        case connected
        case waiting(String)    // will retry
        case failed(String)     // will not retry (bad token etc.)
    }

    var onMessage: (@MainActor (JSON) -> Void)?
    /// The app's name for an agent id, for the bridge's errors about one.
    var agentLabel: @MainActor (String) -> String = { $0 }
    var onState: (@MainActor (State) -> Void)?

    private(set) var state: State = .idle { didSet { if state != oldValue { onState?(state) } } }
    /// Leash is on screen. The bridge holds Bark pushes back only for a client on screen, so it has to hear when a
    /// Leash kept running in the background (BackgroundKeepAlive) is not.
    var visible = false { didSet { if visible != oldValue { sendPresence() } } }
    /// Mac only: someone is at it and it alerts, so the phones' Leash holds its own notifications back (nil: an iPhone).
    var desk: Bool? { didSet { if desk != oldValue { sendPresence() } } }
    /// Mac only: why it doesn't count as attended (locked, display asleep, no notification permission…), for the bridge's log.
    var deskWhy: String? { didSet { if deskWhy != oldValue { sendPresence() } } }
    private var task: URLSessionWebSocketTask?
    private lazy var urlSession = URLSession(configuration: {
        let c = URLSessionConfiguration.default
        c.waitsForConnectivity = false
        // For WebSocket tasks this acts as an idle timeout; keep it far above the ping interval.
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 7 * 24 * 3600
        return c
    }())
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var nextId = 1
    private var generation = 0
    private var retryDelay: Double = 1
    private var retryTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var lastInboundAt = Date.distantPast
    private var endpoint: (url: URL, token: String, host: String, port: Int)?
    /// Built-in Tailscale: the loopback port that reaches `host:port` through the tailnet, or nil to connect to the
    /// bridge directly. Asked on every attempt, because the port changes whenever the node restarts.
    var route: (@MainActor (String, Int) async throws -> Int?)?

    func configure(host: String, port: Int, token: String) {
        var comps = URLComponents()
        comps.scheme = "ws"
        let host = host.trimmingCharacters(in: .whitespaces)
        comps.host = host
        comps.port = port
        comps.path = "/ws"
        guard let url = comps.url, !token.isEmpty, !host.isEmpty else {
            endpoint = nil
            disconnect()
            state = .failed("Set the bridge address and token in Settings")
            return
        }
        endpoint = (url, token, host, port)
    }

    func connect() {
        guard let endpoint else { state = .failed("Set the bridge address and token in Settings"); return }
        retryTask?.cancel(); retryTask = nil
        teardown(reason: nil)
        generation += 1
        let gen = generation
        guard let route else { openSocket(endpoint.url, token: endpoint.token, gen: gen); return }
        // With built-in Tailscale the node may have to start first; the watchdog runs only once the socket is open.
        state = .connecting
        Task { [weak self] in
            do {
                let tunnel = try await route(endpoint.host, endpoint.port)
                guard let self, gen == self.generation else { return }
                var url = endpoint.url
                if let tunnel {
                    var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                    comps?.host = "127.0.0.1"
                    comps?.port = tunnel
                    url = comps?.url ?? url
                }
                self.openSocket(url, token: endpoint.token, gen: gen)
            } catch {
                guard let self, gen == self.generation else { return }
                if let e = error as? TunnelError, !e.retry {
                    self.state = .failed(e.message)
                } else {
                    self.scheduleRetry(error.localizedDescription)
                }
            }
        }
    }

    /// Open the WebSocket to `url` (the bridge, or its loopback port through the tailnet). The Authorization header is
    /// the bridge's own token either way.
    private func openSocket(_ url: URL, token: String, gen: Int) {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        #if os(iOS)
        req.setValue("ios", forHTTPHeaderField: "X-Leash-Client")
        #else
        req.setValue("mac", forHTTPHeaderField: "X-Leash-Client")
        #endif
        req.timeoutInterval = 300
        let t = urlSession.webSocketTask(with: req)
        t.maximumMessageSize = 64 * 1024 * 1024
        task = t
        state = .connecting
        t.resume()
        receive(t, gen: gen)
        // Watchdog: the bridge sends "ready" right after the upgrade.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await MainActor.run {
                guard let self, gen == self.generation, self.state == .connecting, self.task === t else { return }
                self.handleFailure(t, error: BridgeError(code: -4, message: "The bridge did not answer (is it running and reachable?)"), gen: gen)
            }
        }
    }

    /// Reconnect right away if we are not connected (e.g. app came to foreground).
    func ensureConnected() {
        switch state {
        case .connected, .connecting: return
        case .failed where endpoint == nil: return
        default: retryDelay = 1; connect()
        }
    }

    func disconnect() {
        retryTask?.cancel(); retryTask = nil
        generation += 1
        teardown(reason: nil)
        state = .idle
    }

    private func teardown(reason: String?) {
        pingTask?.cancel(); pingTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        let err = BridgeError(code: -1, message: reason ?? "Connection closed")
        let p = pending; pending.removeAll()
        for (_, c) in p { c.resume(throwing: err) }
    }

    private func receive(_ t: URLSessionWebSocketTask, gen: Int) {
        t.receive { [weak self] result in
            switch result {
            case .success(let msg):
                // Decode JSON off the main actor so multi-megabyte attach replays never stall UI frames.
                let data: Data?
                switch msg {
                case .data(let d): data = d
                case .string(let s): data = s.data(using: .utf8)
                @unknown default: data = nil
                }
                let decoded = data.flatMap { try? JSON.decode($0) }
                Task { @MainActor [weak self] in
                    guard let self, gen == self.generation else { return }
                    if let decoded { self.handle(decoded) }
                    self.receive(t, gen: gen)
                }
            case .failure(let error):
                Task { @MainActor [weak self] in
                    guard let self, gen == self.generation else { return }
                    self.handleFailure(t, error: error, gen: gen)
                }
            }
        }
    }

    private func handleFailure(_ t: URLSessionWebSocketTask, error: Error, gen: Int) {
        guard t === task, gen == generation else { return }   // already handled
        let status = (t.response as? HTTPURLResponse)?.statusCode
        teardown(reason: error.localizedDescription)
        if status == 401 {
            state = .failed("Token rejected by the bridge (401). Re-pair in Settings.")
            return
        }
        scheduleRetry(error.localizedDescription)
    }

    private func scheduleRetry(_ message: String) {
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 15)
        state = .waiting(message)
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.connect() }
        }
    }

    private func handle(_ m: JSON) {
        lastInboundAt = Date()
        let op = m["op"]?.string
        if op == "ready" {
            state = .connected
            retryDelay = 1
            startPings()
            sendPresence()
        }
        if op == "result", let id = m["id"]?.int, let c = pending.removeValue(forKey: id) {
            if let e = m["error"], !e.isNull {
                let problem: CallProblem?
                do { problem = try e["problem"].decodedIfPresent(as: CallProblem.self, what: "error") } catch { c.resume(throwing: error); return }
                c.resume(throwing: BridgeError(code: e["code"]?.int ?? -32603, message: e["message"]?.string ?? "error",
                                               problem: problem, agentName: problem?.agent.map { agentLabel($0) }))
            } else {
                c.resume(returning: m["result"] ?? .null)
            }
            return
        }
        onMessage?(m)
    }

    private func startPings() {
        pingTask?.cancel()
        let gen = generation
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                #if os(iOS)
                let interval = await MainActor.run { () -> TimeInterval in
                    guard let self else { return 30 }
                    return IOSPowerPolicy.shared.pingIntervalSeconds(visible: self.visible)
                }
                // Timer tolerance lets iOS coalesce radio wakeups so 5G/LTE and Wi-Fi enter DRX/RRC_IDLE sleep.
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(3))
                #else
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                #endif
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, gen == self.generation, let t = self.task else { return }
                    #if os(iOS)
                    // Skip redundant ping if inbound traffic already proved the socket alive recently.
                    if Date().timeIntervalSince(self.lastInboundAt) < interval * 0.6 { return }
                    #endif
                    t.sendPing { err in
                        if let err {
                            Task { @MainActor in
                                guard gen == self.generation else { return }
                                self.handleFailure(t, error: err, gen: gen)
                            }
                        }
                    }
                }
            }
        }
    }

    private func sendPresence() {
        guard state == .connected else { return }
        guard let frame = try? JSON(encoding: PresenceFrame(visible: visible, desk: desk, why: deskWhy)) else { return }
        try? sendRaw(frame.with("op", "presence"))
    }

    private func sendRaw(_ obj: JSON) throws {
        guard let task, state == .connected else { throw BridgeError.notConnected }
        let data = try obj.encoded()
        guard let s = String(data: data, encoding: .utf8) else { return }
        task.send(.string(s)) { _ in }
    }

    /// Call a bridge / ACP method. `timeout` nil = wait forever (session/prompt).
    func call(_ method: String, _ params: JSON = [:], timeout: Double? = 30) async throws -> JSON {
        let id = nextId; nextId += 1
        return try await exchange(["op": "call", "id": JSON(id), "method": .string(method), "params": params], id: id, timeout: timeout)
    }

    /// Answer a permission / elicitation and wait for the bridge to confirm it (-32002: already resolved).
    /// Live Activity buttons and the watch need the outcome; the in-app trays use the fire-and-forget `reply`.
    func replyConfirmed(key: String, result: JSON, timeout: Double = 10) async throws -> JSON {
        let id = nextId; nextId += 1
        return try await exchange(["op": "reply", "id": JSON(id), "key": .string(key), "result": result], id: id, timeout: timeout)
    }

    /// Send `msg` and resume with the bridge's `result` frame for `id`.
    private func exchange(_ msg: JSON, id: Int, timeout: Double?) async throws -> JSON {
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSON, Error>) in
            pending[id] = c
            do { try sendRaw(msg) } catch {
                pending.removeValue(forKey: id)
                c.resume(throwing: error)
                return
            }
            if let timeout {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    await MainActor.run {
                        if let c = self?.pending.removeValue(forKey: id) { c.resume(throwing: BridgeError.timeout) }
                    }
                }
            }
        }
    }

    /// A frame that is neither a call nor a reply (Phone Use: whether this phone reaches Swipt, and its answers to
    /// what the bridge asked it to post there).
    func send(_ frame: JSON) throws { try sendRaw(frame) }

    /// Answer an agent -> client request (permission, elicitation).
    func reply(key: String, result: JSON) throws {
        try sendRaw(["op": "reply", "key": .string(key), "result": result])
    }
}
