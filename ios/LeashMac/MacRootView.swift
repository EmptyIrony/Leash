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
                // narrow enough for a tall half-screen window (~860 pt): the chat keeps ~620 pt
                .navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 320)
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
        // leaving conversations clears subagent stack (staying inside Team area keeps board + inspector mounted)
        .onChange(of: navigation.selection) { old, new in
            ScrollDebug.log("select \(new.map { String($0.prefix(8)) } ?? "nil")")   // TEMP: click-to-shown timing
            if !(MacNavigation.isTeamArea(old) && MacNavigation.isTeamArea(new)) {
                path = NavigationPath()
            }
        }
        .onChange(of: model.openRequest, initial: true) { _, request in consume(request) }
        .onAppear { if !model.isConfigured { openSettings() } }
    }

    @ViewBuilder private var detail: some View {
        if MacNavigation.isTeamArea(navigation.selection) {
            TeamView()
        } else if let id = navigation.selection {
            // one chat view across the selection: a switch hands it the next conversation (ChatView.switchConversation)
            // rather than rebuilding the toolbar, the composer and the window's layout around it
            MacChatHostView(sessionId: id, openSession: { navigation.selection = $0 })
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
            .background { Theme.macCanvas.ignoresSafeArea() }
        }
    }

    /// A notification click or a leash://session (leash://thread) link: show that conversation (Team thread).
    private func consume(_ request: OpenRequest?) {
        guard let request else { return }
        model.openRequest = nil
        navigation.showNew = false
        if let thread = request.threadId {
            navigation.openThread(thread)
        } else {
            navigation.selection = request.sessionId
        }
    }
}
