import SwiftUI
import UserNotifications

// MARK: - General Tab

struct MacGeneralSettingsTab: View {
    @AppStorage("showThreadSessionsInSidebar") private var showThreadSessions = false
    @AppStorage(LeashSoundEngine.enabledDefaultsKey) private var soundEffectsEnabled = true
    @AppStorage(MacIgnitionOverlay.enabledDefaultsKey) private var ignitionEnabled = true
    @AppStorage(MacAmbientPillController.enabledDefaultsKey) private var ambientPillEnabled = true
    @AppStorage(MacAmbientPillController.alwaysShowDefaultsKey) private var ambientPillAlwaysShow = false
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

            Section {
                HStack {
                    Toggle("Sound Effects", isOn: $soundEffectsEnabled)
                    Spacer()
                    Button("Preview") {
                        LeashSoundEngine.shared.play(.complete, force: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Toggle("Launch Ignition Sequence", isOn: $ignitionEnabled)

                Toggle("Ambient Floating Pill", isOn: Binding(
                    get: { ambientPillEnabled },
                    set: {
                        ambientPillEnabled = $0
                        MacAmbientPillController.shared.isEnabled = $0
                    }
                ))

                if ambientPillEnabled {
                    Toggle("Always Keep Pill Visible (⌘⇧P)", isOn: Binding(
                        get: { ambientPillAlwaysShow },
                        set: {
                            ambientPillAlwaysShow = $0
                            MacAmbientPillController.shared.alwaysShow = $0
                        }
                    ))
                }
            } header: {
                Text("Feel & Ritual")
            } footer: {
                Text("Unified frosted-glass chimes, a brief Orbit launch sequence, and a non-activating floating pill with 1-click approvals while working in other apps.")
            }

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
