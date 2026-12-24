import SwiftUI

struct LeashCommands: Commands {
    let model: AppModel
    let navigation: MacNavigation
    @Environment(\.openWindow) private var openWindow
    /// The Projects pages of the window in front.
    @FocusedValue(\.macProjects) private var front: MacProjectsState?

    /// The window in front shows a project: the pane commands are its.
    private var frontProject: MacProjectsState? { front?.isOpen == true ? front : nil }
    /// The separate Projects window is in front.
    private var frontWindow: MacProjectsState? { front?.isMain == false ? front : nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Conversation") {
                openWindow(id: "main")   // it may have been closed; Leash keeps running without it
                navigation.showNew = true
            }
            .keyboardShortcut("n")
            Button("Parallel Multi-Agent Race…") {
                openWindow(id: "main")
                navigation.parallelRacePrompt = ""
                navigation.showParallelRace = true
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("New Thread…") { openTeam(.thread) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Schedule…") { openTeam(.schedule) }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("New Project…") { newProject() }
                .keyboardShortcut("n", modifiers: [.command, .control])
                .disabled(!ProjectsModel.shared.canCreate)
            Divider()
            Button("Quick Jump…") {
                openWindow(id: "main")
                withAnimation(Motion.quick) { navigation.showQuickSwitcher.toggle() }
            }
            .keyboardShortcut("k")
            Button("Voice Input") {
                openWindow(id: "main")
                navigation.voiceToggleTick += 1
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button(navigation.showInspector ? "Hide Split Panel" : "Show Split Panel") {
                withAnimation(Motion.layout) { navigation.showInspector.toggle() }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            Button(panelIsAtBottom ? "Dock Panel to Right" : "Dock Panel to Bottom") {
                if let frontProject { frontProject.flipPlacement() } else { navigation.toggleInspectorDockPosition() }
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Split View (Dual Workspace)") {
                navigation.openSplitView()
            }
            .keyboardShortcut("\\", modifiers: [.command, .shift])
            Button("Browse Project Files") {
                withAnimation(Motion.layout) {
                    navigation.inspectorTab = .files
                    navigation.showInspector = true
                }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            Button("Back") {
                if let frontWindow { frontWindow.goBack() } else { navigation.goBack() }
            }
            .keyboardShortcut("[")
            .disabled(!(frontWindow?.canGoBack ?? navigation.canGoBack))
            Button("Forward") { navigation.goForward() }
                .keyboardShortcut("]")
                .disabled(frontWindow != nil || !navigation.canGoForward)
            Divider()
            Button("Next Pending Approval") {
                if let frontWindow, frontWindow.openNextWaiting() { return }
                openWindow(id: "main")
                navigation.jumpToNextPending(in: model)
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Quota & Capacity") {
                openWindow(id: "main")
                navigation.showQuota = true
            }
            .keyboardShortcut("q", modifiers: [.command, .shift])
            Button("Token Usage & Cost") {
                openWindow(id: "main")
                navigation.openUsage()
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            Button("Daily Debrief Card") {
                openWindow(id: "main")
                navigation.showDailyReceipt = true
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Pin Ambient Floating Pill") {
                let pinned = MacAmbientPillController.shared.togglePinned()
                MacToastCenter.shared.show(
                    pinned ? String(localized: "Ambient pill pinned") : String(localized: "Ambient pill set to auto"),
                    systemImage: pinned ? "pin.fill" : "sparkles"
                )
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Refresh") {
                Task {
                    await model.refreshSessions()
                    await model.refreshQuota(force: true)
                    MacToastCenter.shared.show(String(localized: "Synced with bridge"), systemImage: "arrow.clockwise")
                }
            }
            .keyboardShortcut("r")
            Divider()
            Button("Projects") {
                openWindow(id: "main")
                navigation.openProjects()
            }
            .keyboardShortcut("1")
            Button("Projects Window") { openWindow(id: MacProjectsState.windowID) }
                .keyboardShortcut("p", modifiers: [.command, .option])
            // ⌘0 is the system's Actual Size (text zoom below), so Team and Schedules take Shift
            Button("Team") {
                openWindow(id: "main")
                navigation.openTeam(tab: .board)
            }
            .keyboardShortcut("0", modifiers: [.command, .shift])
            Button("Schedules") {
                openWindow(id: "main")
                navigation.openTeam(tab: .schedules)
            }
            .keyboardShortcut("9", modifiers: [.command, .shift])
            Button("Home Launchpad") {
                openWindow(id: "main")
                navigation.select(nil)
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            // temporary: try the board on its sample without agents (TeamModel.forcesSample)
            Toggle("Sample Team Board", isOn: Binding(get: { TeamModel.shared.forcesSample }, set: { on in
                withAnimation(Motion.layout) { TeamModel.shared.forcesSample = on }
                if on { openWindow(id: "main"); navigation.selection = MacNavigation.teamTag }
            }))
            Toggle("Sample Projects", isOn: Binding(get: { ProjectsModel.shared.forcesSample }, set: { on in
                withAnimation(Motion.layout) { ProjectsModel.shared.forcesSample = on }
                if on, frontWindow == nil { openWindow(id: "main"); navigation.openProjects() }
            }))
        }
        // View menu: the transcript's and the composer's text size, as in Safari, Mail and Notes
        CommandGroup(after: .toolbar) {
            Button("Bigger Text") { MacTextScale.shared.zoomIn() }
                .keyboardShortcut("=")
            Button("Smaller Text") { MacTextScale.shared.zoomOut() }
                .keyboardShortcut("-")
            Button("Actual Size") { MacTextScale.shared.reset() }
                .keyboardShortcut("0")
            Divider()
        }
    }
}

extension LeashCommands {
    fileprivate var panelIsAtBottom: Bool {
        if let frontProject { return frontProject.layoutKind == .stacked }
        return navigation.effectiveInspectorPlacement == .bottom
    }

    /// The new project's sheet, in the Projects window when that is in front.
    fileprivate func newProject() {
        if let frontWindow {
            frontWindow.sheet = .newProject
        } else {
            openWindow(id: "main")
            navigation.projects.sheet = .newProject
        }
    }

    /// Team, with a new thread's or schedule's sheet open.
    fileprivate func openTeam(_ what: TeamNewRequest) {
        openWindow(id: "main")
        navigation.openTeam(tab: what == .schedule ? .schedules : .board)
        navigation.teamNew = what
    }
}
