import AppKit
import SwiftUI
import UserNotifications

/// Apple HIG tabbed macOS Settings window (⌘,): General, Agents, Connection, Local (see `MacFeatures`), and Shortcuts.
struct MacSettingsView: View {
    @Environment(AppModel.self) private var model

    private enum Tab: Hashable {
        case general, agents, connection, local, shortcuts
    }

    @State private var selectedTab: Tab = .general

    var body: some View {
        TabView(selection: $selectedTab) {
            MacGeneralSettingsTab()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)

            MacAgentsSettingsTab()
                .tabItem { Label("Agents", systemImage: "cpu") }
                .tag(Tab.agents)

            MacConnectionSettingsTab()
                .tabItem { Label("Connection", systemImage: "network") }
                .tag(Tab.connection)

            if MacFeatures.hostsLocalWorkspace {
                MacLocalWorkspaceSettingsTab()
                    .tabItem { Label("Local", systemImage: "desktopcomputer") }
                    .tag(Tab.local)
            }

            MacShortcutsSettingsTab()
                .tabItem { Label("Shortcuts", systemImage: "command") }
                .tag(Tab.shortcuts)
        }
        .frame(width: 560, height: 600)
        .onAppear {
            if !model.isConfigured { selectedTab = .connection }
        }
    }
}


// MARK: - Agents Tab

private struct MacAgentsSettingsTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Connected Agents") {
                if model.agents.isEmpty {
                    LabeledContent("Agent", value: model.agentState)
                    if let e = model.agentError {
                        Text(verbatim: e.text).font(.caption).foregroundStyle(Theme.danger)
                    }
                } else {
                    ForEach(model.agents) { a in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                AgentIcon(agent: a.id, size: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: a.label).font(.body.weight(.semibold))
                                    if let n = a.name {
                                        Text(verbatim: n).font(.caption).foregroundStyle(Theme.textTertiary)
                                    }
                                }
                                Spacer()
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(a.isReady ? Theme.success : Theme.attention)
                                        .frame(width: 7, height: 7)
                                    Text(verbatim: a.state)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(a.isReady ? Theme.success : Theme.attention)
                                }
                                if a.canUpdate {
                                    Button {
                                        model.updateAgent(a.id)
                                    } label: {
                                        if a.isUpdating {
                                            HStack(spacing: 5) {
                                                ProgressView().controlSize(.mini)
                                                Text(a.update?.state == .restarting ? "Restarting…" : "Updating…")
                                            }
                                        } else {
                                            Text("Update")
                                        }
                                    }
                                    .controlSize(.small)
                                    .disabled(!model.isConnected || a.isUpdating)
                                }
                                Button("Restart") { model.restartAgent(a.id) }
                                    .controlSize(.small)
                                    .disabled(!model.isConnected || a.isUpdating)
                            }
                            if let e = a.error {
                                Text(verbatim: e.text)
                                    .font(.caption)
                                    .foregroundStyle(Theme.danger)
                                    .lineLimit(3)
                            }
                            if let u = a.update {
                                macAgentUpdateStatusRow(u)
                            }
                        }

                        if let orch = a.orchestrator {
                            Toggle(isOn: Binding(get: { orch }, set: { model.setOrchestrator($0, agent: a.id) })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Orchestrator")
                                    Text(orch ? "Plan & execute mode" : "Single model · adjustable effort")
                                        .font(.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .disabled(!model.isConnected)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func macAgentUpdateStatusRow(_ u: AgentUpdate) -> some View {
        switch u.state {
        case .updating:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Updating…")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        case .restarting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Restarting after update…")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        case .updated:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.success)
                if let v = u.version, !v.isEmpty {
                    Text("Updated to \(v)")
                        .font(.caption)
                        .foregroundStyle(Theme.success)
                } else {
                    Text("Updated")
                        .font(.caption)
                        .foregroundStyle(Theme.success)
                }
            }
        case .upToDate:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.success)
                if let v = u.version, !v.isEmpty {
                    Text("Already up to date (\(v))")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Text("Already up to date")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        case .failed:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                    Text(verbatim: u.failureText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.danger)
                }
                if let msg = u.detail, !msg.isEmpty {
                    Text(verbatim: msg)
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(3)
                }
            }
        }
    }
}

// MARK: - Connection Tab

private struct MacConnectionSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var port = ""
    @State private var token = ""
    @State private var pasteError: String?

    var body: some View {
        Form {
            Section("Status") {
                LabeledContent("Bridge") { ConnectionPill() }
                if case .waiting(let w) = model.connection {
                    Text(verbatim: w).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                if case .failed(let f) = model.connection {
                    Text(verbatim: f).font(.caption).foregroundStyle(Theme.danger)
                }
                Button("Reconnect") { model.reconfigure() }
                    .disabled(!model.isConfigured)
            }

            Section {
                HStack {
                    Button { pasteLink() } label: {
                        Label("Paste Pairing Link", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    Button {
                        Platform.copy("leash pair")
                        MacToastCenter.shared.show(String(localized: "Copied `leash pair`"), systemImage: "doc.on.doc")
                    } label: {
                        Label("Copy `leash pair`", systemImage: "terminal")
                    }
                    .buttonStyle(.bordered)
                }
                if let pasteError {
                    Text(pasteError).font(.caption).foregroundStyle(Theme.danger)
                }
            } header: {
                Text("Quick Pair")
            } footer: {
                Text("Run `leash pair` on the computer running your bridge, copy the leash:// link, then click Paste Pairing Link.")
            }

            Section("Manual Bridge Address") {
                TextField("Address", text: $host, prompt: Text("Host name or IP"))
                    .autocorrectionDisabled()
                TextField("Port", text: $port, prompt: Text(verbatim: "8787"))
                SecureField("Token", text: $token)
                HStack {
                    Spacer()
                    Button("Save & Connect") {
                        model.host = host.trimmingCharacters(in: .whitespaces)
                        model.port = Int(port) ?? 8787
                        model.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
                        if model.macName.isEmpty { model.macName = model.host }
                        model.reconfigure()
                        MacToastCenter.shared.show(String(localized: "Saved connection settings"), systemImage: "checkmark.circle.fill", tint: Theme.success)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: model.token) { _, _ in load() }
    }

    private func load() {
        host = model.host
        port = String(model.port)
        token = model.token
    }

    private func pasteLink() {
        guard let s = Platform.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: s),
              model.pair(with: url) else {
            pasteError = String(localized: "Clipboard does not contain a leash:// link")
            return
        }
        pasteError = nil
        load()
        MacToastCenter.shared.show(String(localized: "Paired with bridge"), systemImage: "checkmark.circle.fill", tint: Theme.success)
    }
}

// MARK: - Shortcuts Tab

private struct MacShortcutsSettingsTab: View {
    private let navigationShortcuts: [(String, LocalizedStringKey)] = [
        ("⌘K", "Quick Jump & Command Bar"),
        ("⌘⌥I", "Toggle Split Panel (Auto Bottom / Right)"),
        ("⌘⌥L", "Switch Split Layout (Bottom ↔ Right)"),
        ("⌘⇧\\", "Open Dual-Chat Split View"),
        ("⌘⇧F", "Browse Project Files"),
        ("⌘N", "New Conversation"),
        ("⌘⇧N", "New Team Thread"),
        ("⌘⌥N", "New Schedule"),
        ("⌘[  /  ⌘]", "Navigate Back / Forward"),
        ("⌘⇧U", "Jump to Next Pending Approval"),
        ("⌘⇧0", "Team Board"),
        ("⌘⇧9", "Schedules"),
        ("⌘⇧Q", "Quota & Capacity"),
        ("⌘R", "Refresh Conversations")
    ]

    private let composerShortcuts: [(String, LocalizedStringKey)] = [
        ("↩  /  ⌘↩", "Send Message"),
        ("⇧↩  /  ⌥↩", "Insert New Line"),
        ("⌘⇧M", "Start / Stop Voice Input"),
        ("⌘.", "Stop Running Agent Turn"),
        ("⌘V", "Paste Files or Screenshots"),
        ("⌘+  /  ⌘−  /  ⌘0", "Adjust Reading Text Size")
    ]

    var body: some View {
        Form {
            Section("Navigation & Workspace") {
                ForEach(navigationShortcuts, id: \.0) { key, title in
                    shortcutRow(key, title)
                }
            }
            Section("Conversation & Composer") {
                ForEach(composerShortcuts, id: \.0) { key, title in
                    shortcutRow(key, title)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func shortcutRow(_ key: String, _ title: LocalizedStringKey) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(verbatim: key)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.macHairline) }
        }
    }
}
