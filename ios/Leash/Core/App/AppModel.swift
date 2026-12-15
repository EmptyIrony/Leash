import Foundation
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif
import Security

@Observable
@MainActor
final class AppModel {
    /// One model for the process: Live Activity buttons and the watch can start the app in the background with no
    /// scene, and need it from launch (LeashApp.init).
    static let shared = AppModel()

    /// Controls whether connection/session preferences read/write UserDefaults & Keychain (false in isolated tests).
    @ObservationIgnored private let persistSettings: Bool
    /// Skips built-in Tailscale routing during local fake-bridge UI smoke tests without mutating saved settings.
    @ObservationIgnored var bypassTailnetForTesting = false

    // persisted connection settings
    var host: String = "" { didSet { if persistSettings { UserDefaults.standard.set(host, forKey: "host") } } }
    var port: Int = 8787 { didSet { if persistSettings { UserDefaults.standard.set(port, forKey: "port") } } }
    var token: String = "" { didSet { if persistSettings { Keychain.set("token", token) } } }
    var macName: String = "" { didSet { if persistSettings { UserDefaults.standard.set(macName, forKey: "macName") } } }
    /// What was typed but not sent in each conversation, by session id, kept across launches (ChatView saves it when
    /// the chat goes away or the app leaves the foreground); the list shows it under the title.
    var drafts: [String: String] = [:] { didSet { if persistSettings { UserDefaults.standard.set(drafts, forKey: "drafts") } } }
    /// When each conversation was last on screen, and the ones marked unread by hand (both persisted): a turn that
    /// ended after the visit gets the list's unread dot.
    var lastSeen: [String: Date] = [:] { didSet { if persistSettings { UserDefaults.standard.set(lastSeen, forKey: "lastSeen") } } }
    var markedUnread: Set<String> = [] { didSet { if persistSettings { UserDefaults.standard.set(Array(markedUnread), forKey: "markedUnread") } } }
    /// Turns that ended before the first launch with unread dots don't count (no old conversation starts out unread).
    @ObservationIgnored var unreadSince = Date()

    // live state
    var connection: BridgeConnection.State = .idle
    var agentState: String = "unknown"
    var agentError: String?
    var agentName: String?
    var bridgeHome: String?
    var bridgeHostname: String?
    var bridgePlatform: String?
    var imageInput = false
    var sessions: [SessionSummary] = []
    var sessionsLoading = false
    var sessionsError: String?
    var pending: [String: PendingRequest] = [:]
    var running: Set<String> = []
    var lastAttention: PendingRequest?
    /// counts successful attaches: an image the bridge couldn't serve before one (it had restarted) is asked again
    var attachCount = 0
    /// the conversation currently on screen (set by ChatView)
    @ObservationIgnored var visibleSessionId: String?
    var agents: [AgentInfo] = []
    /// The bridge keeps Team threads (team.mjs) and this is its latest board ({op: "team"}); the Team views draw it.
    var teamSupported = false
    var teamBoard: JSON?
    var quotas: [String: QuotaInfo] = [:]
    var quotaErrors: [String: String] = [:]
    var usageSupported = false
    var usageReports: [UsagePeriod: UsageReport] = [:]
    var usageLoading = false
    var usageError: String?
    /// Incremented whenever the bridge broadcasts `usage_changed` so open Usage panels refresh live.
    var usageVersion = 0
    /// Optimistic local USD quota cap drafts while adjusting sliders (synced via `bridge/usageBudget`).
    var quotaBudgetDrafts: [String: QuotaBudgetAdjustment] = [:]
    /// legacy single-agent accessors (Antigravity)
    var quota: QuotaInfo? { quotas["agy"] ?? quotas.values.first }
    var quotaError: String? { quotaErrors["agy"] }

    @ObservationIgnored var stores: [String: ChatStore] = [:]
    /// Views showing a conversation: its chat, and a subagent's transcript pushed on top of it (which hides the chat).
    @ObservationIgnored var watchers: [String: Int] = [:]
    /// a conversation RootView should show (consumed there)
    var openRequest: OpenRequest?
    /// the app's scene is in the foreground (false while launched in the background for a notification action)
    @ObservationIgnored var sceneActive = false
    /// previous scene phase, used to detect `.active -> .inactive` transitions when leaving foreground
    @ObservationIgnored var lastScenePhase: ScenePhase?
    /// A Mac someone is at (unlocked) runs Leash and takes the alerts; the bridge says so (`desk` in ready, {op: "desk"}).
    @ObservationIgnored var deskAttended = false
    /// Leash posts its own alerts here while off screen. One device does, never two: a Mac while someone is at it
    /// (locked or asleep, it stays quiet and the phone is alerted); an iPhone unless such a Mac has them.
    var alertsHere: Bool {
        #if os(iOS)
        return !deskAttended
        #else
        return Platform.userIsPresent
        #endif
    }
    /// when each running turn began
    @ObservationIgnored var turnStarts: [String: Date] = [:]
    @ObservationIgnored var backgroundJobs = 0
    /// Conversations started with Phone Use (the bridge says so on create and attach), kept across launches.
    @ObservationIgnored private(set) var phoneUseSessions: Set<String> = [] { didSet { if persistSettings { UserDefaults.standard.set(Array(phoneUseSessions), forKey: "phoneUseSessions") } } }
    var notifier: LocalNotifier { .shared }
    let link = BridgeConnection()
    /// Built-in Tailscale (Settings): the bridge connection goes through the node it runs in-process.
    let tailnet = TailnetController()
    @ObservationIgnored var nextCursor: String?
    /// moves with every list asked for or pushed: only the newest one is applied
    @ObservationIgnored var listVersion = 0
    /// Coalesced rapid streaming text chunks per session so high-throughput token bursts apply once per frame.
    @ObservationIgnored var bufferedChunks: [String: [(seq: Int, update: JSON)]] = [:]
    @ObservationIgnored var chunkFlushScheduled = false

    var isConfigured: Bool { !host.isEmpty && !token.isEmpty }
    var isConnected: Bool { connection == .connected }
    /// at least one agent can take work
    var agentReady: Bool { isConnected && (agents.isEmpty ? agentState == "ready" : agents.contains { $0.isReady }) }
    func agent(_ id: String) -> AgentInfo? { agents.first { $0.id == id } }
    func isReady(_ agentId: String) -> Bool { isConnected && (agent(agentId)?.isReady ?? (agentId == "agy" && agentState == "ready")) }
    func steers(_ agentId: String) -> Bool { agent(agentId)?.steering ?? false }
    func hasTurbo(_ agentId: String) -> Bool { agent(agentId)?.turbo ?? false }
    func supportsOrchestrator(_ agentId: String) -> Bool { agent(agentId)?.orchestrator != nil }
    func orchestratorEnabled(_ agentId: String) -> Bool { agent(agentId)?.orchestrator ?? true }
    func asksSideQuestions(_ agentId: String) -> Bool { agent(agentId)?.btw ?? false }
    /// A new conversation can have Phone Use: the agent takes it, and this is an iPhone with Swipt set up (Settings).
    func offersPhoneUse(_ agentId: String) -> Bool {
        #if os(iOS)
        return PhoneUse.isSetUp && (agent(agentId)?.phoneUse ?? false)
        #else
        return false
        #endif
    }

    func notePhoneUse(_ sessionId: String, _ on: Bool) {
        guard phoneUseSessions.contains(sessionId) != on else { return }
        if on { phoneUseSessions.insert(sessionId) } else { phoneUseSessions.remove(sessionId) }
        syncKeepRunning()
    }
    func agentLabel(_ id: String) -> String { agent(id)?.label ?? (id == "claude" ? "Claude Code" : "Antigravity") }

    private static func testBridgeArgs() -> (host: String, port: Int, token: String)? {
        let args = ProcessInfo.processInfo.arguments
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let h = value(after: "-leash-test-host"), !h.isEmpty,
              let t = value(after: "-leash-test-token"), !t.isEmpty else { return nil }
        let p = value(after: "-leash-test-port").flatMap(Int.init) ?? 8787
        return (h, p, t)
    }

    init(persisting: Bool = true) {
        let inUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let testArgs = (persisting && !inUnitTests) ? Self.testBridgeArgs() : nil
        self.persistSettings = persisting && !inUnitTests && testArgs == nil
        self.bypassTailnetForTesting = !persisting || inUnitTests || testArgs != nil
        if !inUnitTests {
            Task.detached(priority: .utility) { FetchedFile.cleanupStaleTempFiles() }
        }
        #if os(iOS)
        if !inUnitTests {
            BackgroundKeepAlive.shared.onBegan = { [weak self] in
                guard let self, self.isConfigured else { return }
                self.link.ensureConnected()
            }
            BackgroundKeepAlive.shared.onExpired = { [weak self] in
                self?.keepAliveExpired()
            }
        }
        IOSPowerPolicy.shared.registerMemoryTrim {
            MarkdownView.trimCaches()
            IOSMarkdownText.trimCaches()
            IOSTranscriptCoordinator.trimSnapshots()
            LineDiff.trimCache()
            RemoteImageLoader.shared.trimCache()
        }
        #endif
        if let testArgs {
            host = testArgs.host
            port = testArgs.port
            token = testArgs.token
            macName = "Fake Bridge"
        } else if persistSettings {
            let d = UserDefaults.standard
            host = d.string(forKey: "host") ?? ""
            let p = d.integer(forKey: "port")
            port = p == 0 ? 8787 : p
            token = Keychain.get("token") ?? ""
            macName = d.string(forKey: "macName") ?? ""
            drafts = d.dictionary(forKey: "drafts") as? [String: String] ?? [:]
            lastSeen = d.dictionary(forKey: "lastSeen") as? [String: Date] ?? [:]
            markedUnread = Set(d.stringArray(forKey: "markedUnread") ?? [])
            phoneUseSessions = Set(d.stringArray(forKey: "phoneUseSessions") ?? [])
            if let since = d.object(forKey: "unreadSince") as? Date { unreadSince = since } else { d.set(unreadSince, forKey: "unreadSince") }
        }
        link.onState = { [weak self] s in
            guard let self else { return }
            if case .failed = s, self.connection != s { Haptics.error() }   // e.g. token rejected
            self.connection = s
        }
        link.onMessage = { [weak self] m in self?.handle(m) }
        if isConfigured { reconfigure() }
    }

    func reconfigure() {
        tailnet.configChanged()
        if tailnet.enabled && !bypassTailnetForTesting {
            link.route = { [weak self] host, port in
                guard let self else { return nil }
                // the node runs only while Leash has a reason to (see AppModel.backgroundWork): no restart from the background
                guard self.connectionWanted else {
                    throw TunnelError(message: String(localized: "Paused while Leash is in the background"), retry: true)
                }
                return try await self.tailnet.proxyPort(host: host, port: port)
            }
        } else {
            link.route = nil
        }
        link.configure(host: host, port: port, token: token)
        if isConfigured { link.connect() } else { tailnet.warmUp() }
    }

    /// Restarts built-in Tailscale and the bridge link for a fresh attempt (e.g. cold-start retry).
    func retryTailnet() {
        tailnet.stop()
        reconfigure()
    }

    func foreground() {
        guard isConfigured else { return }
        link.ensureConnected()
        if isConnected {
            Task { await refreshSessions() }
            Task { await refreshQuota() }
        }
    }

    /// Asks the bridge for quota (it reuses data younger than 2 min unless forced).
    func refreshQuota(force: Bool = false) async {
        guard isConnected else { return }
        quotaRefreshedAt = Date()
        let ids = agents.isEmpty ? ["agy"] : agents.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { await self.refreshQuota(agent: id, force: force) }
            }
        }
    }

    func refreshQuota(agent id: String, force: Bool = false) async {
        do {
            let r = try await link.call("bridge/quota", ["force": .bool(force), "agent": .string(id)], timeout: 75)
            // an unchanged answer is not written: every view reading quotas would update for nothing
            if let q = QuotaInfo(r["quota"]), quotas[id] != q { quotas[id] = q }
            let err = r["error"]?.string
            if quotaErrors[id] != err { quotaErrors[id] = err }
        } catch {
            if quotaErrors[id] != error.localizedDescription { quotaErrors[id] = error.localizedDescription }
        }
    }

    @ObservationIgnored private var quotaRefreshedAt = Date.distantPast

    /// Opening a conversation: the quota is the agents', not the conversation's, so once a minute is plenty (each
    /// answer landed as its own update while a switch was still drawing).
    func refreshQuotaIfStale(olderThan age: TimeInterval = 60) async {
        guard Date().timeIntervalSince(quotaRefreshedAt) >= age else { return }
        await refreshQuota()
    }

    /// The tightest quota pool across all agents (for the list's rings).
    var tightestPool: QuotaPool? {
        quotas.values.compactMap(\.mostConstrained).min { ($0.minFraction ?? 1) < ($1.minFraction ?? 1) }
    }

    /// leash://pair?host=..&port=..&token=..&name=..
    @discardableResult
    func pair(with url: URL) -> Bool {
        guard url.scheme == "leash", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let q = Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).compactMap { i in i.value.map { (i.name, $0) } })
        guard let h = q["host"], let t = q["token"] else { return false }
        host = h
        port = Int(q["port"] ?? "") ?? 8787
        token = t
        macName = q["name"] ?? h
        reconfigure()
        return true
    }
}
