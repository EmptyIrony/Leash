import SwiftUI

/// Settings (⌘,): pairing, the bridge's address, and how the connection and the agents are doing. The iPhone's
/// Lock Screen, watch and haptics settings have nothing to set on a Mac.
struct MacSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var port = ""
    @State private var token = ""
    @State private var pasteError: String?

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
        // paired from a leash:// link while this window is open
        .onChange(of: model.token) { _, _ in load() }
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
