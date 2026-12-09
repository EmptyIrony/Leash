import AppKit
import SwiftUI
import UserNotifications

/// Settings (⌘,): pairing, the bridge's address, and how the connection and the agents are doing. The iPhone's
/// Lock Screen, watch and haptics settings have nothing to set on a Mac.
struct MacSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var port = ""
    @State private var token = ""
    @State private var pasteError: String?
    /// What the system allows Leash to show (System Settings > Notifications can change it at any time).
    @State private var notifications: UNNotificationSettings?

    var body: some View {
        Form {
            Section {
                Button { pasteLink() } label: { Label("Paste pairing link", systemImage: "doc.on.clipboard") }
                if let pasteError { Text(pasteError).font(.caption).foregroundStyle(Theme.danger) }
            } header: { Text("Pair") } footer: {
                Text("On the computer running the bridge, run  node ~/workspace/Leash/bridge/src/index.mjs pair")
                    .textSelection(.enabled)
            }

            Section("Bridge") {
                TextField("Address", text: $host, prompt: Text("Host name or IP"))
                    .autocorrectionDisabled()
                TextField("Port", text: $port, prompt: Text(verbatim: "8787"))
                SecureField("Token", text: $token)
                Button("Save & connect") {
                    model.host = host.trimmingCharacters(in: .whitespaces)
                    model.port = Int(port) ?? 8787
                    model.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
                    if model.macName.isEmpty { model.macName = model.host }
                    model.reconfigure()
                }
                .disabled(host.isEmpty || token.isEmpty)
            }

            notificationSection

            Section("Status") {
                LabeledContent("Connection") { ConnectionPill() }
                ForEach(model.agents) { a in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            AgentIcon(agent: a.id, size: 16)
                            Text(verbatim: a.label)
                            Spacer()
                            Text(verbatim: a.state).foregroundStyle(a.isReady ? Theme.success : Theme.attention)
                            Button("Restart") { model.restartAgent(a.id) }
                                .controlSize(.small)
                                .disabled(!model.isConnected)
                        }
                        if let n = a.name { Text(verbatim: n).font(.caption).foregroundStyle(Theme.textTertiary) }
                        if let e = a.error { Text(verbatim: e).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(3) }
                    }
                }
                if model.agents.isEmpty {
                    LabeledContent("Agent", value: model.agentState)
                    if let e = model.agentError { Text(e).font(.caption).foregroundStyle(.secondary) }
                }
                if case .waiting(let w) = model.connection { Text(w).font(.caption).foregroundStyle(.secondary) }
                if case .failed(let f) = model.connection { Text(f).font(.caption).foregroundStyle(Theme.danger) }
                Button("Reconnect") { model.reconfigure() }.disabled(!model.isConfigured)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 560)
        .onAppear(perform: load)
        .task { await loadNotifications() }
        // back from System Settings
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await loadNotifications() }
        }
        // paired from a leash:// link while this window is open
        .onChange(of: model.token) { _, _ in load() }
    }

    // MARK: notifications

    private var notificationSection: some View {
        Section {
            LabeledContent("Notifications") {
                Text(notificationState).foregroundStyle(notificationsOn ? Theme.success : Theme.textSecondary)
            }
            if notifications?.authorizationStatus == .notDetermined {
                Button("Turn On Notifications") {
                    Task {
                        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                        LocalNotifier.shared.refresh()
                        await loadNotifications()
                    }
                }
            } else if notifications != nil, !notificationsOn {
                Button("Open System Settings") { openNotificationSettings() }
            }
        } header: { Text("Notifications") } footer: {
            Text("While Leash isn’t in front, it tells you when an agent needs approval, asks a question or finishes, and when a Team hand-over or thread waits for you.")
        }
    }

    private var notificationsOn: Bool {
        guard let s = notifications else { return false }
        return (s.authorizationStatus == .authorized || s.authorizationStatus == .provisional) && s.alertSetting == .enabled
    }

    private var notificationState: String {
        switch notifications?.authorizationStatus {
        case nil: return ""
        case .notDetermined: return String(localized: "Not Turned On")
        case .denied: return String(localized: "Off")
        default: return notificationsOn ? String(localized: "On") : String(localized: "Alerts Off")
        }
    }

    private func loadNotifications() async {
        notifications = await UNUserNotificationCenter.current().notificationSettings()
    }

    /// System Settings > Notifications, at Leash's own page.
    private func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + id) {
            Platform.open(url)
        }
    }

    private func load() {
        host = model.host
        port = String(model.port)
        token = model.token
    }

    private func pasteLink() {
        guard let s = Platform.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: s), model.pair(with: url) else {
            pasteError = String(localized: "Clipboard does not contain a leash:// link")
            return
        }
        pasteError = nil
        load()
    }
}
