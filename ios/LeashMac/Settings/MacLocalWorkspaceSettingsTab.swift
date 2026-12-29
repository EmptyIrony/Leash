import AppKit
import SwiftUI

/// Settings › Local (本机): configures this Mac as a local workspace peer, manages local MCP servers
/// (stdio / HTTP, with Claude config import), and manages local SKILL.md discovery and toggles.
struct MacLocalWorkspaceSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var workspace = MacLocalWorkspaceController.shared
    @State private var computerName = ""
    @State private var importBanner: String?
    @State private var editingServer: MacLocalMcpServerConfig?
    @State private var showingNewServer = false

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
            MacMcpServerEditorSheet(server: nil) { saved in
                workspace.update({ $0.mcpServers.append(saved) }, reloadRuntime: true)
            }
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
                    Text("Expose local project folders, MCP servers, and Skills to agents running on your bridge over the existing connection.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }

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
                    Button("Reload") { Task { await workspace.refreshAll() } }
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
                             ? "Any folder you pick when starting a conversation is allowed."
                             : "Restricts local workspace sessions to folders inside this list.")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Add Folder…") { addAllowedRoot() }
                        .controlSize(.small)
                }
                if !workspace.config.allowedRoots.isEmpty {
                    ForEach(workspace.config.allowedRoots, id: \.self) { root in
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
                                workspace.update { $0.allowedRoots.removeAll { $0 == root } }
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
            Text("Cloud projects on your bridge stay completely untouched. Choose between this computer and the bridge when starting a new conversation.")
        }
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
                    Text("Skill Directories")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button("Add Folder…") { addSkillPath() }
                        .controlSize(.small)
                    Button("Rescan") {
                        workspace.rescanSkills()
                        workspace.announceCurrentState()
                    }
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
                    TextField("Arguments (space-separated)", text: $argsText, prompt: Text(verbatim: "-y @modelcontextprotocol/server-postgres"))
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
            argsText = s.args.joined(separator: " ")
            url = s.url
            if s.transport == "http" {
                envText = s.headers.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
            } else {
                envText = s.env.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n")
            }
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = server?.id ?? MacLocalWorkspaceConfig.sanitizeServerId(trimmedName)
        let args = argsText.split(whereSeparator: \.isWhitespace).map(String.init)
        var env: [String: String] = [:]
        var headers: [String: String] = [:]
        for line in envText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if transport == "http", let idx = trimmed.firstIndex(of: ":") {
                headers[String(trimmed[..<idx]).trimmingCharacters(in: .whitespaces)] =
                    String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
            } else if transport == "stdio", let idx = trimmed.firstIndex(of: "=") {
                env[String(trimmed[..<idx]).trimmingCharacters(in: .whitespaces)] =
                    String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        onSave(MacLocalMcpServerConfig(
            id: id, name: trimmedName, transport: transport,
            command: command.trimmingCharacters(in: .whitespacesAndNewlines), args: args, env: env,
            url: url.trimmingCharacters(in: .whitespacesAndNewlines), headers: headers,
            enabled: server?.enabled ?? true
        ))
        dismiss()
    }
}
