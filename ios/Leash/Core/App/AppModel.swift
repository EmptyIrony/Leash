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

    /// What is set right now comes from the settings.
    @ObservationIgnored private var loadingSettings = false
    /// Only a change is written: observers run in `init` too, and a value that could not be read must not replace the real one.
    private func saves<T: Equatable>(_ new: T, _ old: T) -> Bool { persistSettings && !loadingSettings && new != old }

    // persisted connection settings
    var host: String = "" { didSet { if saves(host, oldValue) { UserDefaults.standard.set(host, forKey: "host") } } }
    var port: Int = 8787 { didSet { if saves(port, oldValue) { UserDefaults.standard.set(port, forKey: "port") } } }
    var token: String = "" { didSet { if saves(token, oldValue) { Keychain.set("token", token) } } }
    var macName: String = "" { didSet { if saves(macName, oldValue) { UserDefaults.standard.set(macName, forKey: "macName") } } }
    /// What was typed but not sent in each conversation, by session id, kept across launches (ChatView saves it when
    /// the chat goes away or the app leaves the foreground); the list shows it under the title.
    var drafts: [String: String] = [:] { didSet { if saves(drafts, oldValue) { UserDefaults.standard.set(drafts, forKey: "drafts") } } }

    // live state
    var connection: BridgeConnection.State = .idle
    /// How this device currently reaches the bridge (direct vs Tailscale DERP relay, or local/unknown).
    var linkPath: LinkPathPush?
    /// Smoothed WebSocket ping-to-pong round-trip latency in ms.
    var linkLatencyMs: Int?
    var agentState: String = "unknown"
    var agentError: AgentProblem?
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
    var agents: [AgentInfo] = []
    /// The bridge keeps Team threads (team.mjs) and this is its latest board ({op: "team"}); the Team views draw it.
    var teamSupported = false
    var teamBoard: BoardSnapshot?
    /// Why the last board could not be read (a bridge and app that do not match).
    var teamBoardError: String?
    /// Every project as the bridge last sent them ({op: "projects"}); nil on a bridge without them. ProjectsModel draws it.
    var projectsBoard: ProjectsBoard?
    var projectsBoardError: String?
    /// Online desktop local workspace peers connected to this bridge (`ready.workspaces`, `{op: "workspaces"}`).
    var workspacePeers: [WorkspacePeerSummary] = []
    /// Desktop shell hooks for handling local workspace requests/cancellations over the bridge WebSocket.
    @ObservationIgnored var onWorkspaceRequest: ((WorkspaceRequestPush) -> Void)?
    @ObservationIgnored var onWorkspaceCancel: ((WorkspaceCancelPush) -> Void)?
    @ObservationIgnored var onBridgeReadyForWorkspace: (() -> Void)?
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
    /// Views that need a transcript while they exist, on screen or not (AppModel+Transcripts).
    @ObservationIgnored var transcriptHolds: [TranscriptHold.Ref] = []
    /// How often a conversation was left so far (`ChatStore.leftAt`).
    @ObservationIgnored var leaves = 0
    /// a conversation RootView should show (consumed there)
    var openRequest: OpenRequest?
    /// the app's scene is in the foreground (false while launched in the background for a notification action)
    @ObservationIgnored var sceneActive = false
    /// The chat on screen counts as read (on every device, bridge/read): the app is in front and, on a Mac, someone
    /// is at it (a locked Mac with Leash in front must not clear the phone's unread dots).
    @ObservationIgnored var chatInView = false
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
    /// Sessions the user wrote into directly on this device (so a task conversation behaves like an ordinary one).
    @ObservationIgnored var userPromptedSessions: Set<String> = []
    @ObservationIgnored var backgroundJobs = 0
    /// Conversations started with Phone Use (the bridge says so on create and attach), kept across launches.
    @ObservationIgnored private(set) var phoneUseSessions: Set<String> = [] { didSet { if saves(phoneUseSessions, oldValue) { UserDefaults.standard.set(Array(phoneUseSessions), forKey: "phoneUseSessions") } } }
    var notifier: LocalNotifier { .shared }
    let link: BridgeConnection
    /// The user's messages the bridge has not confirmed (AppModel+Outbox).
    @ObservationIgnored let outbox: Outbox
    /// Of transcripts, on this network.
    @ObservationIgnored var pageSize = PageSize()
    /// Outbox messages whose turn is shown before the bridge says it runs.
    @ObservationIgnored var openingTurns: Set<String> = []
    /// Conversations attached only until their waiting messages are out.
    @ObservationIgnored var borrowed: Set<String> = []
    @ObservationIgnored var deadlineTask: Task<Void, Never>?
    /// Stops the connection swallowed, by conversation: the turn (its `startedAt`) each was for.
    @ObservationIgnored var stops: [String: Double] = [:]
    /// Built-in Tailscale (Settings): the bridge connection goes through the node it runs in-process.
    let tailnet: TailnetController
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

    private static func testBridgeArgs() -> (host: String, port: Int, token: String, project: String?)? {
        let args = ProcessInfo.processInfo.arguments
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let h = value(after: "-leash-test-host"), !h.isEmpty,
              let t = value(after: "-leash-test-token"), !t.isEmpty else { return nil }
        let p = value(after: "-leash-test-port").flatMap(Int.init) ?? 8787
        return (h, p, t, value(after: "-leash-test-project"))
    }

    /// `outboxDisk`: where unsent messages are kept (tests; the app's own place otherwise).
    init(persisting: Bool = true, outboxDisk: OutboxDisk? = nil) {
        let inUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let testArgs = (persisting && !inUnitTests) ? Self.testBridgeArgs() : nil
        let persists = persisting && !inUnitTests && testArgs == nil
        self.persistSettings = persists
        let storedToken = persists ? Keychain.read("token") : .none
        self.tailnet = TailnetController(persisting: persists)
        self.outbox = Outbox(disk: outboxDisk ?? (persists ? OutboxDisk.standard() : nil))
        self.link = BridgeConnection(installId: persists ? Self.installId(with: storedToken) : UUID().uuidString)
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
            NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadSettings() }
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
            if let projectId = testArgs.project, !projectId.isEmpty {
                openRequest = OpenRequest(sessionId: "", projectId: projectId)
            }
        } else if persistSettings {
            loadSettings(token: storedToken)
        }
        link.onState = { [weak self] s in
            guard let self else { return }
            if case .failed = s, self.connection != s { Haptics.error() }   // e.g. token rejected
            let wasUp = self.connection == .connected
            self.connection = s
            if s != .connected {
                self.linkPath = nil
                self.linkLatencyMs = nil
            }
            if wasUp { self.linkWentDown() }
        }
        link.onLatency = { [weak self] ms in
            guard let self else { return }
            if self.linkLatencyMs != ms { self.linkLatencyMs = ms }
        }
        link.onNetworkChange = { [weak self] in
            self?.tailnet.networkChanged()
            self?.pageSize.reset()
        }
        link.onMessage = { [weak self] m in self?.handle(m) }
        link.agentLabel = { [weak self] id in self?.agentLabel(id) ?? id }
        if isConfigured { reconfigure() }
    }

    private func loadSettings(token stored: Keychain.Reading) {
        loadingSettings = true
        defer { loadingSettings = false }
        let d = UserDefaults.standard
        host = d.string(forKey: "host") ?? ""
        let p = d.integer(forKey: "port")
        port = p == 0 ? 8787 : p
        if case .value(let kept) = stored { token = kept }
        macName = d.string(forKey: "macName") ?? ""
        drafts = d.dictionary(forKey: "drafts") as? [String: String] ?? [:]
        phoneUseSessions = Set(d.stringArray(forKey: "phoneUseSessions") ?? [])
    }

    #if os(iOS)
    /// Reads the settings again if Leash knows no bridge. A Live Activity button or a notification can start it before
    /// the iPhone was unlocked for the first time, when neither the Keychain nor the preferences can be read.
    func reloadSettings() {
        guard persistSettings, !isConfigured else { return }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let stored = Keychain.read("token")
        loadSettings(token: stored)
        link.installId = Self.installId(with: stored)
        tailnet.loadSettings()
        if isConfigured { reconfigure() }
    }
    #endif

    /// Tells this installation from the user's other devices, on the bridge. A new one is not kept while the settings
    /// cannot be read: the real one is still there.
    private static func installId(with token: Keychain.Reading) -> String {
        if let id = UserDefaults.standard.string(forKey: "installId") { return id }
        let id = UUID().uuidString
        if case .unreadable = token { return id }
        UserDefaults.standard.set(id, forKey: "installId")
        return id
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
        #if os(iOS)
        reloadSettings()
        #endif
        guard isConfigured else { return }
        link.check()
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
            let r = try await link.call("bridge/quota", JSON(encoding: QuotaParams(force: force, agent: id)), timeout: 75)
            let result = try r.decoded(as: QuotaResult.self, what: "bridge/quota result")
            // an unchanged answer is not written: every view reading quotas would update for nothing
            if let q = result.quota, quotas[id] != q { quotas[id] = q }
            if quotaErrors[id] != result.error { quotaErrors[id] = result.error }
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
