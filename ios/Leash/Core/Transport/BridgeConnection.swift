import Foundation
import Network

/// WebSocket link to the bridge. Reconnects with backoff, and replaces a link that no longer answers (LinkTiming).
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
    /// Smoothed WebSocket ping-to-pong latency in ms (nil when disconnected or before the first pong).
    var onLatency: (@MainActor (Int?) -> Void)?

    private(set) var state: State = .idle { didSet { if state != oldValue { onState?(state) } } }
    /// Leash is on screen. The bridge holds Bark pushes back only for a client on screen, so it has to hear when a
    /// Leash kept running in the background (BackgroundKeepAlive) is not.
    var visible = false { didSet { if visible != oldValue { sendPresence() } } }
    /// Mac only: someone is at it and it alerts, so the phones' Leash holds its own notifications back (nil: an iPhone).
    var desk: Bool? { didSet { if desk != oldValue { sendPresence() } } }
    /// Mac only: why it doesn't count as attended (locked, display asleep, no notification permission…), for the bridge's log.
    var deskWhy: String? { didSet { if deskWhy != oldValue { sendPresence() } } }
    var task: URLSessionWebSocketTask?
    private lazy var urlSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.waitsForConnectivity = false
        // For WebSocket tasks this acts as an idle timeout; keep it far above the ping interval.
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 7 * 24 * 3600
        let events = SocketEvents { [weak self] task in
            Task { @MainActor in
                guard let self, self.task === task else { return }
                self.openedAt = Date()
            }
        }
        return URLSession(configuration: c, delegate: events, delegateQueue: nil)
    }()
    /// This app process to the bridge: a new connection of it ends the one it replaces, which the bridge may not have
    /// noticed is gone. The part before the slash is this installation.
    private var device: String { installId + "/" + process }
    private let process = UUID().uuidString
    /// Stable for this installation.
    var installId: String
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    var nextId = 1
    var generation = 0
    private var retryDelay: Double = 1
    private var retryTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var lastInboundAt = Date.distantPast
    private var timing = LinkTiming()
    private var latency = LinkLatency()
    /// When the WebSocket opened (the bridge's `ready` is still to come).
    private var openedAt: Date?
    /// Waits for the answer to a ping…
    private var pongTask: Task<Void, Never>?
    /// …the one whose answer is due first: later pings do not move that.
    private var pongDue: (pinged: Date, patience: TimeInterval, mostExtra: TimeInterval)?
    private var pingNumber = 0
    private var networkMonitor: NWPathMonitor?
    private var network = NetworkChanges()
    private var networkOnline = true
    private var networkTask: Task<Void, Never>?
    /// The network changed (after the changes have settled), for built-in Tailscale.
    var onNetworkChange: (@MainActor () -> Void)?
    /// The bridge process this link leads to (`ready.bridge.boot`): its memory of `once` keys ends with it.
    var boot: String?
    /// Calls whose answer got lost, by what was asked: asking the same again uses the same key.
    var unanswered: [OnceCall: (key: String, at: Date, boot: String?)] = [:]
    struct OnceCall: Hashable { let method: String; let params: JSON }
    private var endpoint: (url: URL, token: String, host: String, port: Int)?
    /// Built-in Tailscale: the loopback port that reaches `host:port` through the tailnet, or nil to connect to the
    /// bridge directly. Asked on every attempt, because the port changes whenever the node restarts.
    var route: (@MainActor (String, Int) async throws -> Int?)?

    init(installId: String = UUID().uuidString) {
        self.installId = installId
        super.init()
    }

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
        watchNetwork()
        guard let route else { openSocket(endpoint.url, token: endpoint.token, gen: gen); return }
        // With built-in Tailscale the node may have to start first; the watchdog runs only once the socket is being opened.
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
        req.setValue(device, forHTTPHeaderField: "X-Leash-Device")
        req.timeoutInterval = 300
        let t = urlSession.webSocketTask(with: req)
        t.maximumMessageSize = 64 * 1024 * 1024
        task = t
        timing = LinkTiming()
        openedAt = nil
        state = .connecting
        t.resume()
        receive(t, gen: gen)
        watchOpening(t, gen: gen)
    }

    /// Gives up on a link that does not open, or that opens and brings no `ready`. A slow one that gets on has more time
    /// than an address where nothing answers.
    private func watchOpening(_ t: URLSessionWebSocketTask, gen: Int) {
        let started = Date()
        Task { [weak self] in
            while true {
                guard let self, gen == self.generation, self.state == .connecting, self.task === t else { return }
                let left = self.timing.openingDeadline(started: started, opened: self.openedAt).timeIntervalSinceNow
                if left <= 0 {
                    self.handleFailure(t, error: BridgeError(code: -4, message: "The bridge did not answer (is it running and reachable?)"), gen: gen)
                    return
                }
                try? await Task.sleep(for: .seconds(left + 0.05))
            }
        }
    }

    /// Reconnect right away if we are not connected.
    func ensureConnected() {
        switch state {
        case .connected, .connecting: return
        case .failed where endpoint == nil: return
        default: retryDelay = 1; connect()
        }
    }

    /// There is a reason to doubt the link (the app came to the front, the network changed): connect if it is down, and
    /// if it looks up, have it prove that soon. One that answers stays.
    func check() {
        guard state == .connected else { ensureConnected(); return }
        guard let task else { return }
        ping(task, gen: generation, patience: route == nil ? LinkTiming.check : LinkTiming.checkThroughTailnet, mostExtra: LinkTiming.mostExtraForCheck)
    }

    // MARK: network

    var isWatchingNetwork: Bool { networkMonitor != nil }
    var hasReportedNetworkPath: Bool { network.hasPath }

    private func watchNetwork() {
        guard networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        networkMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            // the interfaces in use and where they lead: another Wi-Fi keeps the interface's name
            let name = "\(online) " + path.availableInterfaces.map(\.name).joined(separator: ",")
                + " " + path.gateways.map { "\($0)" }.joined(separator: ",")
            Task { @MainActor in self?.networkReported(name, online: online) }
        }
        monitor.start(queue: DispatchQueue(label: "dev.leash.network", qos: .utility))
    }

    func networkReported(_ path: String, online: Bool) {
        networkOnline = online
        guard network.note(path) else { return }
        networkTask?.cancel()
        networkTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NetworkChanges.settle))
            guard !Task.isCancelled else { return }
            self?.networkSettled()
        }
    }

    private func networkSettled() {
        guard endpoint != nil, state != .idle else { return }
        if case .failed = state { return }
        onNetworkChange?()
        // open, and only `ready` is missing: it gets its time
        if state == .connecting, openedAt != nil { return }
        switch network.act(online: networkOnline, connected: state == .connected, now: Date()) {
        case .none: break
        case .check: check()
        case .connect(let wait):
            networkTask = Task { [weak self] in
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled, let self else { return }
                // what was being opened started on the network that is gone
                switch self.state {
                case .waiting: break
                case .connecting where self.openedAt == nil: break
                default: return
                }
                self.retryDelay = 1
                self.connect()
            }
        }
    }

    func disconnect() {
        retryTask?.cancel(); retryTask = nil
        networkTask?.cancel(); networkTask = nil
        networkMonitor?.cancel(); networkMonitor = nil
        network = NetworkChanges()
        generation += 1
        teardown(reason: nil)
        state = .idle
    }

    private func teardown(reason: String?) {
        pingTask?.cancel(); pingTask = nil
        pongAnswered()
        latency.reset()
        onLatency?(nil)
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
                let size = data?.count ?? 0
                Task { @MainActor [weak self] in
                    guard let self, gen == self.generation else { return }
                    self.timing.arrived(size)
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
        if op == "bulk" {
            // a large frame follows
            if let push = try? m.decoded(as: BulkPush.self, what: "bulk push") { timing.bulk(push.bytes) }
            return
        }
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
            await self?.runInitialLatencyPing(gen: gen)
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
                    self.ping(t, gen: gen, patience: LinkTiming.pong)
                }
            }
        }
    }

    /// Pings, and replaces the link when nothing comes back in time.
    func ping(_ t: URLSessionWebSocketTask, gen: Int, patience: TimeInterval, mostExtra: TimeInterval = LinkTiming.mostExtra) {
        pingNumber += 1
        let number = pingNumber
        let mark = timing.sent
        let sentAt = ProcessInfo.processInfo.systemUptime
        t.sendPing { [weak self] err in
            let rttMs = (ProcessInfo.processInfo.systemUptime - sentAt) * 1000
            Task { @MainActor in
                guard let self, gen == self.generation, self.task === t else { return }
                if let err { self.replace(t, error: err, gen: gen); return }
                self.lastInboundAt = Date()
                self.timing.confirmedUp(to: mark)
                if let smoothed = self.latency.record(rttMs) { self.onLatency?(smoothed) }
                if number == self.pingNumber { self.pongAnswered() }
            }
        }
        let now = Date()
        if let due = pongDue, due.mostExtra <= mostExtra, due.pinged.addingTimeInterval(due.patience) <= now.addingTimeInterval(patience) { return }
        pongAnswered()
        pongDue = (now, patience, mostExtra)
        pongTask = Task { [weak self] in
            while true {
                guard !Task.isCancelled, let self, gen == self.generation, self.task === t else { return }
                let deadline = self.timing.deadline(pinged: now, heard: self.lastInboundAt, patience: patience, mostExtra: mostExtra)
                let late = -deadline.timeIntervalSinceNow
                if late >= 0 {
                    // The app (or the computer) slept through the deadline: the answer may just not have been read yet.
                    if late > 3 { self.pongDue = nil; self.ping(t, gen: gen, patience: LinkTiming.check, mostExtra: LinkTiming.mostExtraForCheck); return }
                    self.replace(t, error: BridgeError(code: -4, message: "The bridge stopped answering"), gen: gen)
                    return
                }
                try? await Task.sleep(for: .seconds(0.05 - late))
            }
        }
    }

    private func pongAnswered() {
        pongTask?.cancel(); pongTask = nil
        pongDue = nil
    }

    /// The link was up and is dead: a new one at once; the back-off starts if that fails too.
    private func replace(_ t: URLSessionWebSocketTask, error: Error, gen: Int) {
        guard t === task, gen == generation else { return }
        guard state == .connected else { handleFailure(t, error: error, gen: gen); return }
        retryDelay = 1
        teardown(reason: error.localizedDescription)
        connect()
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
        timing.sending(data.count)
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
    func exchange(_ msg: JSON, id: Int, timeout: Double?) async throws -> JSON {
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
                    // the question or its answer may still be on its way over a slow link
                    var extra = 0.0
                    while let self, self.pending[id] != nil, self.timing.extra > 1, extra < LinkTiming.mostExtra {
                        extra += 5
                        try? await Task.sleep(for: .seconds(5))
                    }
                    if let c = self?.pending.removeValue(forKey: id) { c.resume(throwing: BridgeError.timeout) }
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

/// Tells when a WebSocket is open: only a session's delegate hears that.
private final class SocketEvents: NSObject, URLSessionWebSocketDelegate {
    private let opened: @Sendable (URLSessionWebSocketTask) -> Void
    init(opened: @escaping @Sendable (URLSessionWebSocketTask) -> Void) { self.opened = opened }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opened(webSocketTask)
    }
}
