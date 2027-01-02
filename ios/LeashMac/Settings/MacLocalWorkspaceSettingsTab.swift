import AppKit
import SwiftUI

/// Settings › Local (本机): configures this Mac as a local workspace peer, manages local MCP servers
/// (stdio / HTTP, with Claude config import), and manages local SKILL.md discovery and toggles.
struct MacLocalWorkspaceSettingsTab: View {
    @Environment(AppModel.self) private var model
    private let workspace: MacLocalWorkspaceController
    @State private var computerName = ""
    @State private var importBanner: String?
    @State private var editingServer: MacLocalMcpServerConfig?
    @State private var showingNewServer = false

    init(workspace: MacLocalWorkspaceController? = nil) { self.workspace = workspace ?? .shared }

    private var isOnlineOnBridge: Bool {
        workspace.config.enabled && model.isConnected &&
            model.workspacePeers.contains { $0.peerId == workspace.config.peerId }
    }

    var body: some View {
        Form {
            workspaceSection
            mcpSection
            skillsSection
        }
        .formStyle(.grouped)
        .onAppear {
            computerName = workspace.config.name
            workspace.rescanSkills()
        }
        .sheet(isPresented: $showingNewServer) {
            MacMcpServerEditorSheet(server: nil) { workspace.addServer($0) }
        }
        .sheet(item: $editingServer) { srv in
            MacMcpServerEditorSheet(server: srv) { saved in
                workspace.update({ cfg in
                    if let idx = cfg.mcpServers.firstIndex(where: { $0.id == srv.id }) {
                        cfg.mcpServers[idx] = saved
                    }
                }, reloadRuntime: true)
            }
        }
    }

    // MARK: - Local Workspace

    private var workspaceSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { workspace.config.enabled },
                set: { workspace.setEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Enable Local Workspace")
                    Text("Agents on your bridge can then run shell commands on this Mac with your user's rights, work in the folders you allow, and use the MCP servers and Skills below. The folder list does not confine Bash: a command can reach everything you can.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            if workspace.damagedConfig.found { damagedNote }

            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if workspace.reloading {
                    ProgressView().controlSize(.small)
                } else if workspace.config.enabled {
                    Button("Reload") { Task { await workspace.refreshAll(fromUser: true) } }
                        .controlSize(.small)
                }
            }

            LabeledContent("Computer Name") {
                TextField("Computer Name", text: $computerName)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 220)
                    .onSubmit(commitName)
                    .onChange(of: computerName) { _, newValue in
                        if newValue != workspace.config.name {
                            workspace.update { $0.name = newValue }
                        }
                    }
            }

            Picker("Shell", selection: Binding(
                get: { workspace.config.shellPreference },
                set: { val in workspace.update { $0.shellPreference = val } }
            )) {
                Text("Automatic").tag("auto")
                Text("zsh").tag("zsh")
                Text("bash").tag("bash")
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Allowed Folders")
                        Text(workspace.config.allowedRoots.isEmpty
                             ? "The file tools work in the folders you started a conversation or project in on this Mac. Add folders to allow only those."
                             : "The file tools work only in these folders and what is inside them.")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Add Folder…") { addAllowedRoot() }
                        .controlSize(.small)
                }
                if !workspace.config.permittedRoots.isEmpty {
                    ForEach(workspace.config.permittedRoots, id: \.self) { root in
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.caption)
                                .foregroundStyle(Theme.accent)
                            Text(verbatim: root)
                                .font(.system(size: 12, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                workspace.update { config in
                                    if config.allowedRoots.isEmpty {
                                        config.pickedRoots.removeAll { $0 == root }
                                    } else {
                                        config.allowedRoots.removeAll { $0 == root }
                                    }
                                }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Remove"))
                        }
                    }
                }
            }
        } header: {
            Text("Local Workspace")
        } footer: {
            Text("Choose the computer when you start a conversation. A project on this Mac also uses it for tasks it gives to an agent that cannot open its folder itself, such as one in a container here.")
        }
    }

    private var damagedNote: some View {
        Group {
            if let aside = workspace.damagedConfig.aside {
                Text("These settings could not be read and start afresh. The old file is \(aside).")
            } else {
                Text("These settings could not be read. Changes are not saved until this file is repaired or removed: \(workspace.configPath)")
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.danger)
    }

    private var statusColor: Color {
        if !workspace.config.enabled { return Theme.textTertiary }
        if isOnlineOnBridge { return Theme.success }
        return Theme.attention
    }

    private var statusTitle: LocalizedStringKey {
        if !workspace.config.enabled { return "Off" }
        if isOnlineOnBridge {
            return "Online · Connected to bridge"
        }
        return model.isConnected ? "Announcing…" : "Waiting for bridge connection"
    }

    // MARK: - Local MCP Servers

    private var mcpSection: some View {
        Section {
            if workspace.config.mcpServers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No local MCP servers configured")
                        .foregroundStyle(Theme.textSecondary)
                    Text("Import servers from Claude Code or add stdio / HTTP MCP endpoints to expose them to bridge-hosted agents.")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(workspace.config.mcpServers) { srv in
                    mcpRow(srv)
                }
            }

            HStack(spacing: 8) {
                Button("Add Server…") { showingNewServer = true }
                    .controlSize(.small)
                Button("Import from Claude") {
                    let count = workspace.importFromClaude()
                    importBanner = count > 0
                        ? String(localized: "Imported \(count) MCP server(s)")
                        : String(localized: "No new MCP servers found in ~/.claude.json")
                }
                .controlSize(.small)
                Spacer()
                if let banner = importBanner {
                    Text(verbatim: banner)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        } header: {
            HStack {
                Text("Local MCP Servers")
                Spacer()
                if workspace.totalMcpToolCount > 0 {
                    Text("\(workspace.totalMcpToolCount) tools")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        } footer: {
            Text("Mutating local MCP tools ask for your approval through Leash's native permission cards.")
        }
    }

    private func mcpRow(_ srv: MacLocalMcpServerConfig) -> some View {
        let live = workspace.mcpSummaries.first { $0.id == srv.id }
        let dotColor: Color = {
            if !srv.enabled || !workspace.config.enabled { return Theme.textTertiary }
            if live?.error != nil { return Theme.danger }
            if live != nil { return Theme.success }
            return Theme.attention
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(verbatim: srv.name).font(.callout.weight(.medium))
                        Text(verbatim: srv.transport.uppercased())
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.hairline.opacity(0.6), in: Capsule())
                    }
                    Text(verbatim: srv.transport == "http" ? srv.url : ([srv.command] + srv.args).joined(separator: " "))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if let live, live.error == nil, srv.enabled {
                    Text("\(live.toolCount) tools")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Button("Edit") { editingServer = srv }
                    .controlSize(.mini)
                Button {
                    workspace.update({ $0.mcpServers.removeAll { $0.id == srv.id } }, reloadRuntime: true)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove"))
                Toggle("", isOn: Binding(
                    get: { srv.enabled },
                    set: { on in
                        workspace.update({ cfg in
                            if let idx = cfg.mcpServers.firstIndex(where: { $0.id == srv.id }) {
                                cfg.mcpServers[idx].enabled = on
                            }
                        }, reloadRuntime: true)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            if let err = live?.error, srv.enabled {
                Text(verbatim: err)
                    .font(.caption2)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Local Skills

    private var skillsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Skills Folders")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button("Add Folder…") { addSkillPath() }
                        .controlSize(.small)
                    Button("Rescan") { workspace.rescanSkills() }
                        .controlSize(.small)
                }
                ForEach(workspace.config.skillPaths, id: \.self) { path in
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption)
                            .foregroundStyle(Theme.accent)
                        Text(verbatim: path)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            workspace.update { $0.skillPaths.removeAll { $0 == path } }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Remove"))
                    }
                }
            }

            if workspace.discoveredSkills.isEmpty {
                Text("No SKILL.md files found in the configured folders.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            } else {
                ForEach(workspace.discoveredSkills) { skill in
                    let isEnabled = !workspace.config.disabledSkills.contains(skill.name)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: skill.name).font(.callout.weight(.medium))
                                Text(verbatim: skill.source)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Theme.textSecondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Theme.hairline.opacity(0.6), in: Capsule())
                            }
                            Text(verbatim: skill.description)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { isEnabled },
                            set: { on in
                                workspace.update { cfg in
                                    cfg.disabledSkills.removeAll { $0 == skill.name }
                                    if !on { cfg.disabledSkills.append(skill.name) }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    }
                }
            }
        } header: {
            HStack {
                Text("Local Skills")
                Spacer()
                if !workspace.discoveredSkills.isEmpty {
                    Text("\(workspace.enabledSkills.count) / \(workspace.discoveredSkills.count)")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        } footer: {
            Text("Enabled Skills are indexed for local workspace sessions and read on demand via ReadSkill.")
        }
    }

    private func commitName() {
        workspace.update { $0.name = computerName.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func addAllowedRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Allow Folder")
        if panel.runModal() == .OK, let path = panel.url?.path {
            workspace.update { cfg in
                if !cfg.allowedRoots.contains(path) { cfg.allowedRoots.append(path) }
            }
        }
    }

    private func addSkillPath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add Skills Folder")
        if panel.runModal() == .OK, let path = panel.url?.path {
            workspace.update { cfg in
                if !cfg.skillPaths.contains(path) { cfg.skillPaths.append(path) }
            }
        }
    }
}

/// Modal editor for adding or updating one local MCP server configuration.
private struct MacMcpServerEditorSheet: View {
    let server: MacLocalMcpServerConfig?
    let onSave: (MacLocalMcpServerConfig) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var transport = "stdio"
    @State private var command = ""
    @State private var argsText = ""
    @State private var url = ""
    @State private var envText = ""

    private var canSave: Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return false }
        return transport == "http"
            ? !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            : !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            MacSheetHeader(
                server == nil ? "Add MCP Server" : "Edit MCP Server",
                subtitle: "Expose a local stdio or Streamable HTTP MCP server to bridge-hosted agents"
            ) { dismiss() }
            Form {
                TextField("Name", text: $name, prompt: Text(verbatim: "postgres"))
                Picker("Transport", selection: $transport) {
                    Text("stdio").tag("stdio")
                    Text("Streamable HTTP").tag("http")
                }
                if transport == "stdio" {
                    TextField("Command", text: $command, prompt: Text(verbatim: "npx"))
                    TextField("Arguments (one per line)", text: $argsText, prompt: Text(verbatim: "-y\n@modelcontextprotocol/server-postgres"), axis: .vertical)
                        .lineLimit(2...8)
                    TextField("Environment (KEY=VALUE, one per line)", text: $envText, axis: .vertical)
                        .lineLimit(3...6)
                } else {
                    TextField("Endpoint URL", text: $url, prompt: Text(verbatim: "http://127.0.0.1:8080/mcp"))
                    TextField("Headers (Key: Value, one per line)", text: $envText, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .formStyle(.grouped)
            MacSheetFooter {
                EmptyView()
            } actions: {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!canSave)
            }
        }
        .frame(width: 460)
        .onAppear {
            guard let s = server else { return }
            name = s.name
            transport = s.transport
            command = s.command
            argsText = MacMcpServerForm.text(args: s.args)
            url = s.url
            envText = s.transport == "http" ? MacMcpServerForm.text(headers: s.headers) : MacMcpServerForm.text(env: s.env)
        }
    }

    private func save() {
        var saved = server ?? MacLocalMcpServerConfig(id: "", name: "")
        saved.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.transport = transport
        saved.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.args = MacMcpServerForm.args(argsText, was: server?.args ?? [])
        saved.env = transport == "http" ? [:] : MacMcpServerForm.env(envText, was: server?.env ?? [:])
        saved.headers = transport == "http" ? MacMcpServerForm.headers(envText, was: server?.headers ?? [:]) : [:]
        onSave(saved)
        dismiss()
    }
}
