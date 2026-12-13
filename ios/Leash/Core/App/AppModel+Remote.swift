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
    /// Team thread (a Team notification); leash://open just opens the app.
    func open(_ url: URL) {
        guard url.scheme == "leash" else { return }
        switch url.host {
        case "session":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return }
            let s = store(for: id)
            if let agent = items.first(where: { $0.name == "agent" })?.value, !agent.isEmpty,
               !sessions.contains(where: { $0.id == id }) { s.agent = agent }
            openRequest = OpenRequest(sessionId: id)
        case "thread":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return }
            openRequest = OpenRequest(sessionId: "", threadId: id)
        case "open":
            break
        default:
            pair(with: url)
        }
    }

    #if os(iOS)
    // MARK: scene

    func scenePhaseChanged(_ phase: ScenePhase) {
        sceneActive = phase == .active
        link.visible = phase != .background
        switch phase {
        case .active:
            foreground()
            notifier.refresh()
            // a Phone Use turn gets what only the foreground can start: its background task, location updates
            syncKeepRunning()
            // back to the chat it finished in: that counts as opening it
            if let sid = visibleSessionId {
                // a tap that brought the app forward to another conversation hasn't shown this one
                if openRequest == nil { markSeen(sid) }
            }
        case .background:
            // Built-in Tailscale: with nothing keeping Leash running, backgroundWork closes the socket and stops the
            // node before iOS suspends the app.
            if tailnet.enabled { Task { await backgroundWork { try? await Task.sleep(for: .seconds(2)) } } }
        default: break
        }
    }

    // MARK: background work

    /// Leash has a reason to be on the network: on screen, kept running by the Live Activity, or doing work it was
    /// woken for. Built-in Tailscale runs only then (a node left running in a suspended app comes back stale).
    var connectionWanted: Bool {
        UIApplication.shared.applicationState != .background || keepRunningWanted || backgroundJobs > 0
    }

    /// Something was asked to keep Leash running in the background (syncKeepRunning)…
    private var keepRunningWanted: Bool { backgroundAudio.isOn || PhoneUseTask.shared.isOn || BackgroundLocation.shared.isOn }
    /// …and something does.
    private var keptRunning: Bool { backgroundAudio.isPlaying || PhoneUseTask.shared.isRunning || BackgroundLocation.shared.isRunning }
    #endif

    /// Connected and `ready` (pending requests and running turns are then current), within `timeout`.
    func awaitConnection(timeout: TimeInterval = 8) async -> Bool {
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
    /// Run work the system woke us for. A background task (the system's finish-what-you-started allowance, not a
    /// keep-alive) covers it; afterwards, if no scene is on screen and nothing keeps us running, the socket is closed.
    func backgroundWork<T>(_ body: () async -> T) async -> T {
        backgroundJobs += 1
        if remoteBackgroundTask == .invalid {
            remoteBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "leash.remote") {
                MainActor.assumeIsolated {
                    UIApplication.shared.endBackgroundTask(remoteBackgroundTask)
                    remoteBackgroundTask = .invalid
                }
            }
        }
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

    /// Keep running in the background through a turn whose agent may operate this iPhone (Phone Use): Leash is then
    /// behind the app the agent works in, and a suspended Leash relays nothing. Such a turn has three ways of running
    /// on, each with its switch in Settings (PhoneUseKeepAlive.swift). When all of it stops with Leash in the
    /// background, let the final update land under a background task, then close the socket before iOS suspends us.
    func syncKeepRunning() {
        let phoneTurn = PhoneUse.isSetUp && !running.isDisjoint(with: phoneUseSessions)
        let was = keepRunningWanted
        backgroundAudio.set(phoneTurn && PhoneUse.keepsWithAudio)
        PhoneUseTask.shared.set(phoneTurn && PhoneUse.keepsWithTask)
        BackgroundLocation.shared.set(phoneTurn && PhoneUse.keepsWithLocation)
        guard was && !keepRunningWanted, backgroundJobs == 0, UIApplication.shared.applicationState == .background else { return }
        Task { await backgroundWork {} }
    }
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
        return sessions.first(where: { $0.id == sid })?.displayTitle ?? existingStore(sid)?.title
    }

    /// A turn ended while Leash runs off screen: say so ourselves and tell the bridge, so Bark doesn't too.
    func turnEndedOffScreen(_ sid: String, agent: String?, stopReason: String?, began: Date?) {
        let agent = agent ?? existingStore(sid)?.agent ?? sessions.first(where: { $0.id == sid })?.agent ?? "agy"
        guard alertsHere, notifier.turnEnded(sessionId: sid, agent: agent, label: agentLabel(agent), conversation: conversationTitle(sid),
                                 stopReason: stopReason, began: began) else { return }
        Task { _ = try? await link.call("bridge/noticed", ["agent": .string(agent), "sessionId": .string(sid), "turnEnd": .bool(true)], timeout: 10) }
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
        var params: [String: JSON] = ["key": .string(key), "agent": .string(p.agentId)]
        if let sid = p.sessionId { params["sessionId"] = .string(sid) }
        Task { _ = try? await link.call("bridge/noticed", .object(params), timeout: 10) }
    }
}
