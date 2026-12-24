#if os(iOS)
import SwiftUI
import VisionKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var onReplayIgnition: (() -> Void)? = nil
    @State private var host = ""
    @State private var port = ""
    @State private var token = ""
    @State private var scanning = false
    @State private var pasteError: String?
    @AppStorage("haptics") private var haptics = true
    @AppStorage(IOSIgnitionOverlay.enabledDefaultsKey) private var ignitionAnimation = true
    @AppStorage("showThreadSessionsInChats") private var showThreadSessions = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if DataScannerViewController.isSupported {
                        Button { scanning = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "qrcode.viewfinder")
                                Text("Scan pairing QR code")
                            }
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    }
                    Button { pasteLink() } label: { Label("Paste pairing link", systemImage: "doc.on.clipboard") }
                    if let pasteError { Text(pasteError).font(.caption).foregroundStyle(.red) }
                } header: { Text("Pair") } footer: {
                    Text("On the computer running the bridge, run  leash-bridge pair")
                }

                Section("Bridge") {
                    LabeledContent("Address") {
                        TextField("Host name or IP", text: $host)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Port") {
                        TextField("8787", text: $port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Token") {
                        SecureField("Token", text: $token)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    Button("Save & connect") {
                        model.host = host.trimmingCharacters(in: .whitespaces)
                        model.port = Int(port) ?? 8787
                        model.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
                        if model.macName.isEmpty { model.macName = model.host }
                        model.reconfigure()
                    }
                    .disabled(host.isEmpty || token.isEmpty)
                }

                TailnetSettingsSection()

                IOSVoiceSettingsSection()

                GeminiTranslationSettingsSection()

                PhoneUseSettingsSection()

                BackgroundKeepAliveSection()

                Section {
                    Toggle("Haptics", isOn: $haptics)
                    Toggle("Launch Ignition Animation", isOn: $ignitionAnimation)
                    if let onReplayIgnition {
                        Button {
                            Haptics.selection()
                            onReplayIgnition()
                        } label: {
                            Label("Replay Boot Ignition", systemImage: "sparkles")
                        }
                    }
                } header: { Text("Feel & Ritual") } footer: {
                    Text("Tactile haptics and cold-boot avionics ignition. Respects Reduce Motion.")
                }

                Section {
                    Toggle("Show Active Thread Chats", isOn: $showThreadSessions)
                    Toggle("Sample Team Board", isOn: Binding(get: { TeamModel.shared.forcesSample }, set: { TeamModel.shared.forcesSample = $0 }))
                } header: { Text("Team") } footer: {
                    Text("Active Team thread conversations live in the Team tab. Turn this on to also list them in Chats. The sample board tries the Team tab with scripted agents, without running real tasks.")
                }

                Section {
                    Toggle("Sample Projects", isOn: Binding(get: { ProjectsModel.shared.forcesSample }, set: { ProjectsModel.shared.forcesSample = $0 }))
                } header: { Text("Projects") } footer: {
                    Text("The sample tries the Projects tab with made-up projects, without running real tasks.")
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
                            }
                            if let n = a.name { Text(verbatim: n).font(.caption).foregroundStyle(Theme.textTertiary) }
                            if let e = a.error { Text(verbatim: e.text).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(3) }
                            if let u = a.update {
                                agentUpdateStatusRow(u)
                            }
                        }
                        .swipeActions {
                            Button("Restart") { model.restartAgent(a.id) }
                                .tint(Theme.attention)
                                .disabled(a.isUpdating)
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
                    if model.agents.isEmpty {
                        LabeledContent("Agent", value: model.agentState)
                        if let e = model.agentError { Text(verbatim: e.text).font(.caption).foregroundStyle(.secondary) }
                    }
                    if case .waiting(let w) = model.connection { Text(w).font(.caption).foregroundStyle(.secondary) }
                    if case .failed(let f) = model.connection { Text(f).font(.caption).foregroundStyle(.red) }
                    Button("Reconnect") { model.reconfigure() }.disabled(!model.isConfigured)
                    ForEach(model.agents) { a in
                        if a.canUpdate {
                            Button {
                                Haptics.selection()
                                model.updateAgent(a.id)
                            } label: {
                                HStack {
                                    Text(updateButtonTitle(for: a))
                                    Spacer()
                                    if a.isUpdating {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                            }
                            .disabled(!model.isConnected || a.isUpdating)
                        }
                        Button("Restart \(a.label)") { model.restartAgent(a.id) }
                            .disabled(!model.isConnected || a.isUpdating)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { host = model.host; port = String(model.port); token = model.token }
            .sheet(isPresented: $scanning) {
                ZStack {
                    if DataScannerViewController.isAvailable {
                        QRScanner { code in
                            scanning = false
                            if let url = URL(string: code), model.pair(with: url) {
                                host = model.host; port = String(model.port); token = model.token
                                Haptics.success()
                            } else { pasteError = String(localized: "That QR code is not a Leash pairing code"); Haptics.error() }
                        }
                        .ignoresSafeArea()
                    } else {
                        ContentUnavailableView {
                            Label("Camera Access Needed", systemImage: "camera.fill")
                        } description: {
                            Text("Allow camera access in Settings to scan your bridge pairing QR code.")
                        } actions: {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                Button("Open Settings") { Platform.open(url) }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Button {
                        Haptics.selection()
                        scanning = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.glass)
                    .padding(16)
                    .accessibilityLabel("Close")
                }
                .overlay(alignment: .bottom) {
                    if DataScannerViewController.isAvailable {
                        Text("Point camera at the leash-bridge pair QR code")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 28)
                    }
                }
            }
        }
    }

    private func updateButtonTitle(for a: AgentInfo) -> String {
        switch a.update?.state {
        case .updating:
            return String(localized: "Updating \(a.label)…")
        case .restarting:
            return String(localized: "Restarting \(a.label)…")
        default:
            return String(localized: "Update \(a.label)")
        }
    }

    @ViewBuilder
    private func agentUpdateStatusRow(_ u: AgentUpdate) -> some View {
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

    private func pasteLink() {
        guard let s = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: s), model.pair(with: url) else {
            pasteError = String(localized: "Clipboard does not contain a leash:// link"); Haptics.error(); return
        }
        pasteError = nil
        host = model.host; port = String(model.port); token = model.token
        Haptics.success()
    }
}

struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        if !vc.isScanning && !context.coordinator.done { try? vc.startScanning() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let b) = item, let s = b.payloadStringValue {
                    done = true
                    dataScanner.stopScanning()
                    onCode(s)
                    return
                }
            }
        }
    }
}
#endif
