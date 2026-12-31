import Foundation
import SwiftUI
#if os(iOS)
import UIKit

/// The system's finish-what-you-started allowance while `backgroundWork` runs (one at a time).
@MainActor private var remoteBackgroundTask: UIBackgroundTaskIdentifier = .invalid
#endif

/// The ways Leash is driven from outside its own screens: leash:// links (Bark) and notification actions.
/// Notification actions can wake the app in the background with no scene: they connect, do one thing, and let go of
/// the connection again so the bridge's away-detection for Bark stays honest.
extension AppModel {
    enum RemoteOutcome: Equatable {
        case done
        case macUnreachable, alreadyAnswered, locked, changedElsewhere, failed
    }

    // MARK: links

    /// leash://pair?… pairs; leash://session?id=…&agent=… opens that conversation; leash://thread?id=… opens that
    /// Team thread (a Team notification); leash://project?id=…&task=… opens that project (and task); leash://open just
    /// opens the app.
    func open(_ url: URL) {
        guard url.scheme == "leash" else { return }
        switch url.host {
        case "session":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return }
            let s = store(for: id)
            if let agent = items.first(where: { $0.name == "agent" })?.value, !agent.isEmpty,
               knownAgent(of: id) == nil { s.agent = agent }
            openRequest = OpenRequest(sessionId: id)
        case "thread":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return }
            openRequest = OpenRequest(sessionId: "", threadId: id)
        case "project":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return }
            let task = items.first(where: { $0.name == "task" })?.value ?? ""
            openRequest = OpenRequest(sessionId: "", projectId: id, taskId: task.isEmpty ? nil : task)
        case "open":
            break
        default:
            pair(with: url)
        }
    }

    #if os(iOS)
    // MARK: scene

    func scenePhaseChanged(_ phase: ScenePhase) {
        let prev = lastScenePhase
        lastScenePhase = phase
        sceneActive = phase == .active
        chatInView = sceneActive
        link.visible = phase != .background
        switch phase {
        case .active:
            foreground()
            notifier.refresh()
            syncKeepRunning(trigger: .stateUpdate)
            // back to the chat it finished in: that counts as opening it (a tap that brought the app forward to
            // another conversation hasn't shown this one)
            if openRequest == nil { markSeenOnScreen() }
        case .inactive:
            if prev == .active {
                syncKeepRunning(trigger: .backgrounding)
            }
        case .background:
            // Built-in Tailscale: with nothing keeping Leash running, backgroundWork closes the socket and stops the
            // node before iOS suspends the app.
            if tailnet.enabled { Task { await backgroundWork { try? await Task.sleep(for: .seconds(2)) } } }
        default: break
        }
    }

    // MARK: background work

    /// Leash has a reason to be on the network: on screen, kept running by the continued background task, or doing
    /// work it was woken for. Built-in Tailscale runs only then (a node left running in a suspended app comes back stale).
    var connectionWanted: Bool {
        UIApplication.shared.applicationState != .background || keepRunningWanted || backgroundJobs > 0
    }

    /// A continued background task was submitted or is running (syncKeepRunning)…
    private var keepRunningWanted: Bool { BackgroundKeepAlive.shared.isActiveOrPending }
    /// …and is actively running right now.
    private var keptRunning: Bool { BackgroundKeepAlive.shared.isRunning }
    #endif

    /// Connected and `ready` (pending requests and running turns are then current), within `timeout`.
    func awaitConnection(timeout: TimeInterval = 8) async -> Bool {
        #if os(iOS)
        reloadSettings()
        #endif
        guard isConfigured else { return false }
        if isConnected { return true }
        link.ensureConnected()
        // a cold built-in Tailscale node needs a few seconds to register before the socket can even open
        let deadline = Date().addingTimeInterval(tailnet.enabled ? max(timeout, 25) : timeout)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            if isConnected { return true }
            if case .failed = connection { return false }
        }
        return isConnected
    }

    #if os(iOS)
    private func beginRemoteBackgroundTaskIfNeeded() {
        guard remoteBackgroundTask == .invalid else { return }
        remoteBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "leash.remote") {
            MainActor.assumeIsolated {
                UIApplication.shared.endBackgroundTask(remoteBackgroundTask)
                remoteBackgroundTask = .invalid
            }
        }
    }

    /// Run work the system woke us for. A background task (the system's finish-what-you-started allowance, not a
    /// keep-alive) covers it; afterwards, if no scene is on screen and nothing keeps us running, the socket is closed.
    func backgroundWork<T>(_ body: () async -> T) async -> T {
        backgroundJobs += 1
        beginRemoteBackgroundTaskIfNeeded()
        let result = await body()
        backgroundJobs -= 1
        if backgroundJobs == 0 {
            if UIApplication.shared.applicationState == .background {
                // let the last frames go out first
                try? await Task.sleep(for: .milliseconds(600))
                if backgroundJobs == 0 && UIApplication.shared.applicationState == .background && !keptRunning {
                    link.disconnect()
                    tailnet.stop()
                }
            }
            if backgroundJobs == 0 && remoteBackgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(remoteBackgroundTask)
                remoteBackgroundTask = .invalid
            }
        }
        return result
    }

    /// Unified background keep-alive via `BGContinuedProcessingTask`.
    /// Starts when a prompt is sent on iPhone or when leaving active foreground while any turn is running, updates the
    /// Live Activity title/subtitle as state changes, and finishes cleanly once all running turns end.
    func syncKeepRunning(trigger: KeepAliveTrigger = .stateUpdate) {
        let hasRunning = !running.isEmpty
        let wasActive = keepRunningWanted
        let willFinishInBackground = wasActive && (!hasRunning || !BackgroundKeepAlive.isEnabled)
            && backgroundJobs == 0 && UIApplication.shared.applicationState == .background
        if willFinishInBackground {
            // Claim the short finish-what-you-started allowance before completing the continued task so
            // `bridge/noticed` and clean socket/tailnet shutdown can finish before suspension.
            beginRemoteBackgroundTaskIfNeeded()
        }
        BackgroundKeepAlive.shared.apply(
            hasRunningTurns: hasRunning,
            trigger: trigger,
            copy: keepAliveCopy()
        )
        if willFinishInBackground {
            Task { await backgroundWork {} }
        }
    }

    /// Called by `BackgroundKeepAlive` immediately before completing an expired/cancelled task.
    func keepAliveExpired() {
        guard backgroundJobs == 0, UIApplication.shared.applicationState == .background, !keptRunning else { return }
        link.disconnect()
        tailnet.stop()
    }

    private func keepAliveCopy() -> BackgroundKeepAliveCopy {
        let count = running.count
        let singleSid = count == 1 ? running.first : nil
        let singleTitle = singleSid.flatMap { conversationTitle($0) }
        let singleAgentId = singleSid.flatMap { sid in
            existingStore(sid)?.agent ?? sessions.first(where: { $0.id == sid })?.agent
        }
        let label = singleAgentId.map { agentLabel($0) }
        let isPhoneUse = singleSid.map { phoneUseSessions.contains($0) } ?? false
        return BackgroundKeepAliveCopy.make(
            runningCount: count,
            singleTitle: singleTitle,
            agentLabel: label,
            isPhoneUse: isPhoneUse
        )
    }
    #else
    func syncKeepRunning(trigger: KeepAliveTrigger = .stateUpdate) {}
    #endif

    /// Answer a permission request and wait for the bridge to confirm it.
    func answer(key: String, optionId: String?) async -> RemoteOutcome {
        guard await awaitConnection() else { return .macUnreachable }
        guard pending[key] != nil else { return .alreadyAnswered }   // `ready` just refreshed the list
        let outcome: JSON = optionId.map { ["outcome": "selected", "optionId": .string($0)] } ?? ["outcome": "cancelled"]
        do {
            _ = try await link.replyConfirmed(key: key, result: ["outcome": outcome])
            return .done   // the bridge's `resolved` broadcast removes it here too
        } catch let e as BridgeError where e.code == -32002 {
            pending.removeValue(forKey: key)
            return .alreadyAnswered
        } catch let e as BridgeError where e.code == -1 || e.code == -2 {
            return .macUnreachable
        } catch {
            return .failed
        }
    }

    // MARK: notifications

    func conversationTitle(_ sid: String?) -> String? {
        guard let sid else { return nil }
        return sessions.first(where: { $0.id == sid })?.displayTitle
            ?? existingStore(sid)?.title
            ?? projectsBoard?.projects.first(where: { $0.coordinator.sessionId == sid })?.name
    }

    /// A turn ended while Leash runs off screen: say so ourselves and tell the bridge, so Bark doesn't too.
    func turnEndedOffScreen(_ sid: String, agent: String?, stopReason: String?, began: Date?, userPrompted: Bool = false) {
        // a project's sub-tasks end turns silently while the coordinator speaks for them (unless the user wrote into the task)
        guard !ProjectAlerts.shared.coversTurnEnd(of: sid, userPrompted: userPrompted) else { return }
        let agent = agent ?? existingStore(sid)?.agent ?? sessions.first(where: { $0.id == sid })?.agent ?? "agy"
        guard alertsHere, notifier.turnEnded(sessionId: sid, agent: agent, label: agentLabel(agent), conversation: conversationTitle(sid),
                                 stopReason: stopReason, began: began) else { return }
        noticedTurnEnd(of: sid, agent: agent)
    }

    /// Tell the bridge we alerted about what this conversation's turn came to, so Bark doesn't push it too.
    func noticedTurnEnd(of sid: String, agent: String) {
        let p = NoticedParams(key: nil, agent: agent, sessionId: sid, turnEnd: true)
        Task { _ = try? await link.call("bridge/noticed", JSON(encoding: p), timeout: 10) }
    }

    /// Allow / Deny on a notification (the app may have been started in the background for it).
    func answerFromNotification(key: String, optionId: String?, allow: Bool, url: String?) async {
        await backgroundWork {
            let outcome = await answer(key: key, optionId: optionId)
            switch outcome {
            case .done, .alreadyAnswered:
                break
            default:
                notifier.answerFailed(unreachable: outcome == .macUnreachable, url: url)
            }
        }
    }

    /// Tell the bridge we alerted about this request ourselves, so Bark doesn't push it too (newer bridges).
    func noticed(key: String) {
        guard let p = pending[key] else { return }
        let params = NoticedParams(key: key, agent: p.agentId, sessionId: p.sessionId, turnEnd: nil)
        Task { _ = try? await link.call("bridge/noticed", JSON(encoding: params), timeout: 10) }
    }
}
