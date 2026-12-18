import AppKit

/// What the iPhone app ties to its scene phase and to iOS suspending it, as it is on a Mac: the app keeps running
/// whether or not it is in front (or has its window open), so there is nothing to keep alive and nothing to close
/// before a suspension.
extension AppModel {
    /// Leash is in front with its window open: the chat shows what happens. Otherwise it posts its own
    /// notifications (LocalNotifier). Called when the app becomes active or resigns, and by the presence clock.
    func refreshActivity() {
        let active = NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        let wasActive = sceneActive
        sceneActive = active
        // The bridge holds Bark pushes to the phone back only for a client that is on screen. A Mac counts while
        // someone is at it (unlocked); locked with Leash in front, it must not keep the phone quiet.
        let away = DeskPresence.shared.reasonAway
        let present = away == nil
        let couldSee = chatInView
        chatInView = active && present
        link.visible = active && present
        // Someone is at this Mac and it can show alerts (or the chat is in front): the phone's own Leash holds back.
        link.desk = present && (active || notifier.canAlert)
        link.deskWhy = away ?? (active || notifier.canAlert ? nil : "notifications off")
        // back to the chat a turn finished in (the app forward again, or someone back at the Mac): that counts as
        // opening it (a notification click that brought the app forward to another conversation hasn't shown this one)
        if chatInView, !couldSee, let sid = visibleSessionId, openRequest == nil { markSeen(sid) }
        guard active, !wasActive else { return }
        foreground()
        notifier.refresh()
    }

    /// Nothing tells an app that its last window closed, and a lock may go unannounced: look every few seconds too.
    func startPresenceClock() {
        DeskPresence.shared.start { [weak self] in self?.refreshActivity() }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.refreshActivity()
            }
        }
    }

    /// A Mac app is never suspended: the connection (and a tailnet node) can always run.
    var connectionWanted: Bool { true }

    /// On iPhone this holds a background task around work the system woke the app for. Nothing to hold here.
    func backgroundWork<T>(_ body: () async -> T) async -> T {
        await body()
    }

    /// Awaits applying a config option (model / effort) on a newly created session so the first prompt runs with it.
    func setConfigAsync(_ s: ChatStore, option: ConfigOption, value: JSON) async {
        s.setLocalConfigValue(option.id, value)
        var params: [String: JSON] = ["sessionId": .string(s.sessionId), "configId": .string(option.id), "value": value, "agent": .string(s.agent)]
        if option.type == "boolean" { params["type"] = "boolean" }
        if let r = try? await link.call("session/set_config_option", .object(params)) {
            s.setConfigOptions(r["configOptions"])
        }
    }

    /// Awaits applying a permission mode on a newly created session before sending the initial prompt.
    func chooseModeAsync(_ mode: String, for s: ChatStore) async {
        let turbo = mode == "turbo" && hasTurbo(s.agent)
        if turbo != s.autoApprove {
            s.autoApprove = turbo
            _ = try? await link.call("bridge/setAutoApprove", JSON(encoding: AutoApproveParams(sessionId: s.sessionId, enabled: turbo, agent: s.agent)))
        }
        let target = turbo ? "auto" : mode
        if let opt = s.modeOption {
            if opt.current.string != target, opt.choices.contains(where: { $0.value == target }) {
                await setConfigAsync(s, option: opt, value: .string(target))
            }
        } else if s.currentMode != target, s.modes.contains(where: { $0.id == target }) {
            if (try? await link.call("session/set_mode", ["sessionId": .string(s.sessionId), "modeId": .string(target), "agent": .string(s.agent)])) != nil {
                s.currentMode = target
            }
        }
    }
}
