import SwiftUI

/// The window: conversations in the sidebar, the selected one beside it. A subagent's transcript pushes inside the
/// detail column, like on iPhone.
struct MacRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings
    @State private var path = NavigationPath()
    /// The sidebar's pairing and connection rows ask for Settings, which on the Mac is a window of its own.
    @State private var showSettings = false

    var body: some View {
        @Bindable var navigation = navigation
        NavigationSplitView {
            SessionListView(showSettings: $showSettings, showNew: $navigation.showNew, selection: $navigation.selection)
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 460)
        } detail: {
            NavigationStack(path: $path) { detail }
        }
        .sheet(isPresented: $navigation.showNew) {
            NewSessionView { id in
                navigation.showNew = false
                navigation.selection = id
            }
            .sheetDetents([.medium, .large])
        }
        .onChange(of: showSettings) { _, show in
            guard show else { return }
            showSettings = false
            openSettings()
        }
        // another conversation: whatever was pushed on the last one goes with it
        .onChange(of: navigation.selection) { _, _ in path = NavigationPath() }
        .onChange(of: model.openRequest, initial: true) { _, request in consume(request) }
        .onAppear { if !model.isConfigured { openSettings() } }
    }

    @ViewBuilder private var detail: some View {
        if MacNavigation.isTeam(navigation.selection) {
            // Team shares the sidebar's selection: one of its rows, not a conversation
            TeamView(focus: MacNavigation.teamFocus(navigation.selection)) { navigation.selection = MacNavigation.teamSelection($0) }
        } else if let id = navigation.selection {
            ChatView(store: model.store(for: id), openSession: { navigation.selection = $0 })
                // a new id leaves first (saving its draft under its own conversation) and opens the next one fresh
                .id(id)
        } else {
            ContentUnavailableView {
                Label("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text("Choose a conversation in the sidebar, or start a new one.")
            } actions: {
                Button("New Conversation") { navigation.showNew = true }
                    .disabled(!model.agentReady)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { SpaceBackground() }
        }
    }

    /// A notification click or a leash://session link: show that conversation.
    private func consume(_ request: OpenRequest?) {
        guard let request else { return }
        model.openRequest = nil
        navigation.showNew = false
        navigation.selection = request.sessionId
    }
}
