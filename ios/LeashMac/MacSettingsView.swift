import AppKit
import SwiftUI
import UserNotifications

/// Apple HIG tabbed macOS Settings window (⌘,): General, Agents, Connection, and Shortcuts.
struct MacSettingsView: View {
    @Environment(AppModel.self) private var model

    private enum Tab: Hashable {
        case general, agents, connection, shortcuts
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

// MARK: - General Tab

private struct MacGeneralSettingsTab: View {
    @AppStorage("showThreadSessionsInSidebar") private var showThreadSessions = false
    @State private var notifications: UNNotificationSettings?
    @State private var geminiKeyDraft = ""
    @State private var geminiVocabDraft = ""
    @State private var newVocabTerm = ""
    @State private var isTestingGemini = false
    @State private var geminiTestResult: (ok: Bool, message: String)?
    private var textScale: MacTextScale { .shared }

    var body: some View {
        Form {
            Section("Reading Typography") {
                HStack(spacing: 12) {
                    Text("Text Size")
                    Spacer()
                    Button { textScale.zoomOut() } label: { Image(systemName: "minus") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(textScale.step <= MacTextScale.range.lowerBound)
                    Text("\(Int(Theme.readingSize)) pt")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .frame(width: 44, alignment: .center)
                    Button { textScale.zoomIn() } label: { Image(systemName: "plus") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(textScale.step >= MacTextScale.range.upperBound)
                    Button("Reset") { textScale.reset() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .disabled(textScale.step == 0)
                }

                Text("The quick brown fox jumps over the lazy dog. ⌘+ / ⌘− adjusts reading size anytime.")
                    .font(.system(size: Theme.readingSize))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .padding(.vertical, 4)
            }

            Section {
                let voice = MacVoiceInput.shared
                Picker("识别引擎", selection: Binding(
                    get: { voice.engineChoice },
                    set: {
                        voice.engineChoice = $0
                        geminiTestResult = nil
                    }
                )) {
                    ForEach(MacVoiceInput.EngineChoice.allCases) { engine in
                        Text(verbatim: engine.displayName).tag(engine)
                    }
                }

                if voice.engineChoice == .local {
                    LabeledContent("本地模型") {
                        if voice.usingSenseVoice {
                            HStack(spacing: 6) {
                                Circle().fill(Theme.success).frame(width: 7, height: 7)
                                Text(verbatim: voice.senseVoiceModelSizeMB.map { "SenseVoice-Small 本地离线 (\($0) MB)" } ?? "SenseVoice-Small 本地离线")
                                    .foregroundStyle(Theme.textPrimary)
                            }
                        } else {
                            Text("系统自带语音识别")
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                } else {
                    LabeledContent("实时模型") {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(voice.hasGeminiApiKey ? Theme.success : Theme.attention)
                                .frame(width: 7, height: 7)
                            Text(verbatim: GeminiLiveTranscribeClient.modelID)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.textPrimary)
                        }
                    }

                    SecureField("AI Studio API Key", text: $geminiKeyDraft, prompt: Text(verbatim: "AIza..."))
                        .onChange(of: geminiKeyDraft) { _, newValue in
                            let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            if voice.geminiApiKey != cleaned {
                                voice.geminiApiKey = cleaned
                            }
                            geminiTestResult = nil
                        }

                    HStack(spacing: 8) {
                        Button {
                            testGeminiConnection()
                        } label: {
                            HStack(spacing: 6) {
                                if isTestingGemini {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(isTestingGemini ? "测试中…" : "测试连接")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isTestingGemini || !voice.hasGeminiApiKey)

                        Button("获取 API Key") {
                            if let url = URL(string: "https://aistudio.google.com/apikey") {
                                Platform.open(url)
                            }
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)

                        Spacer()
                    }

                    if let res = geminiTestResult {
                        HStack(spacing: 6) {
                            Image(systemName: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(res.ok ? Theme.success : Theme.danger)
                            Text(verbatim: res.message)
                                .font(.caption)
                                .foregroundStyle(res.ok ? Theme.success : Theme.danger)
                                .textSelection(.enabled)
                        }
                    }

                    Picker("转写模式", selection: Binding(
                        get: { voice.geminiMode },
                        set: { voice.geminiMode = $0 }
                    )) {
                        ForEach(GeminiTranscriptionMode.allCases) { mode in
                            Text(verbatim: mode.displayName).tag(mode)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("自定义词表")
                            Text(verbatim: "\(voice.geminiCustomVocabulary.count) / 1000")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                            Spacer()
                            Button("恢复默认") {
                                voice.resetDefaultVocabulary()
                                geminiVocabDraft = voice.geminiCustomVocabularyRaw
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            Button("清空") {
                                voice.geminiCustomVocabularyRaw = ""
                                geminiVocabDraft = ""
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .disabled(voice.geminiCustomVocabulary.isEmpty)
                        }

                        HStack(spacing: 6) {
                            TextField("输入新词回车添加（支持逗号批量）", text: $newVocabTerm)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { addNewVocabTerms() }
                            Button("添加") { addNewVocabTerms() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(newVocabTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        TextEditor(text: $geminiVocabDraft)
                            .font(.system(size: 11.5, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(height: 88)
                            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Theme.macHairline)
                            }
                            .onChange(of: geminiVocabDraft) { _, newValue in
                                if voice.geminiCustomVocabularyRaw != newValue {
                                    voice.geminiCustomVocabularyRaw = newValue
                                }
                            }

                        Text("用逗号、顿号或换行分隔，可随时直接编辑删除。每次启动 AI Studio 转写时自动带上以提升专有名词准确率。")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.vertical, 2)
                }

                Picker("默认语言", selection: Binding(
                    get: { voice.localeChoice },
                    set: { voice.localeChoice = $0 }
                )) {
                    ForEach(MacVoiceInput.LocaleChoice.allCases) { choice in
                        Text(verbatim: choice.displayName).tag(choice)
                    }
                }
            } header: {
                Text("语音输入")
            } footer: {
                let voice = MacVoiceInput.shared
                if voice.engineChoice == .aiStudio {
                    Text(verbatim: "通过 Gemini Live API WebSocket 实时流式推送 16 kHz PCM 音频并即时出字。\(voice.geminiMode.description)。API Key 仅保存在本机钥匙串中。")
                } else {
                    Text("本地模型完全离线运行；如需更高准确率与实时流式出字，可切换为 AI Studio 实时转写。")
                }
            }

            GeminiTranslationSettingsSection()

            Section("Sidebar") {
                Toggle("Show Active Team Thread Sessions in Project Folders", isOn: $showThreadSessions)
            }

            Section {
                LabeledContent("Status") {
                    Text(notificationState)
                        .foregroundStyle(notificationsOn ? Theme.success : Theme.textSecondary)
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
                    Button("Open System Settings…") { openNotificationSettings() }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("While Leash isn’t in front, it alerts you when an agent needs approval, asks a question, finishes a long turn, or hands over a Team thread.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            geminiKeyDraft = MacVoiceInput.shared.geminiApiKey
            geminiVocabDraft = MacVoiceInput.shared.geminiCustomVocabularyRaw
        }
        .task { await loadNotifications() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await loadNotifications() }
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

    private func addNewVocabTerms() {
        let trimmed = newVocabTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let voice = MacVoiceInput.shared
        voice.appendVocabularyTerms(trimmed)
        geminiVocabDraft = voice.geminiCustomVocabularyRaw
        newVocabTerm = ""
    }

    private func testGeminiConnection() {
        let voice = MacVoiceInput.shared
        let key = geminiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        voice.geminiApiKey = key
        isTestingGemini = true
        geminiTestResult = nil
        let cfg = GeminiLiveTranscribeClient.Config(
            apiKey: key,
            languageCodes: voice.localeChoice.geminiLanguageCodes,
            mode: voice.geminiMode,
            customVocabulary: voice.geminiCustomVocabulary
        )
        Task {
            let result = await GeminiLiveTranscribeClient.testConnection(config: cfg)
            isTestingGemini = false
            switch result {
            case .success:
                geminiTestResult = (true, "连接成功 · \(GeminiLiveTranscribeClient.modelID) 已就绪")
            case .failure(let error):
                geminiTestResult = (false, error.localizedDescription)
            }
        }
    }

    private func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + id) {
            Platform.open(url)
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
                        Text(verbatim: e).font(.caption).foregroundStyle(Theme.danger)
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
                                Button("Restart") { model.restartAgent(a.id) }
                                    .controlSize(.small)
                                    .disabled(!model.isConnected)
                            }
                            if let e = a.error {
                                Text(verbatim: e)
                                    .font(.caption)
                                    .foregroundStyle(Theme.danger)
                                    .lineLimit(3)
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
