#if os(iOS)
import SwiftUI

/// Settings › Voice Input section for configuring Google AI Studio real-time transcription on iPhone.
struct IOSVoiceSettingsSection: View {
    @State private var keyDraft = ""
    @State private var revealKey = false
    @State private var loaded = false
    @State private var isTesting = false
    @State private var testResult: (ok: Bool, message: String)?

    private var voice: IOSVoiceInput { .shared }

    var body: some View {
        Section {
            LabeledContent("实时模型") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(voice.hasGeminiApiKey ? Theme.success : Theme.attention)
                        .frame(width: 7, height: 7)
                    Text(verbatim: GeminiLiveTranscribeClient.modelID)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textPrimary)
                }
            }

            HStack(spacing: 8) {
                Group {
                    if revealKey {
                        TextField("AI Studio API Key (AIza…)", text: $keyDraft)
                    } else {
                        SecureField("AI Studio API Key (AIza…)", text: $keyDraft)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
                .onChange(of: keyDraft) { _, newValue in
                    let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if voice.geminiApiKey != cleaned {
                        voice.geminiApiKey = cleaned
                    }
                    testResult = nil
                }

                if keyDraft.isEmpty {
                    Button {
                        if let clip = Platform.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                            keyDraft = clip
                            voice.geminiApiKey = clip
                            Haptics.selection()
                        }
                    } label: {
                        Text("粘贴")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        revealKey.toggle()
                    } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealKey ? "隐藏 API Key" : "显示 API Key")

                    Button {
                        keyDraft = ""
                        voice.geminiApiKey = ""
                        testResult = nil
                        Haptics.selection()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除 API Key")
                }
            }

            HStack(spacing: 12) {
                Button {
                    testConnection()
                } label: {
                    HStack(spacing: 6) {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        }
                        Text(isTesting ? "测试中…" : "测试连接")
                    }
                }
                .disabled(isTesting || !voice.hasGeminiApiKey)

                Spacer()

                Button("获取 API Key") {
                    if let url = URL(string: "https://aistudio.google.com/apikey") {
                        Platform.open(url)
                    }
                }
            }

            if let res = testResult {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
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

            Picker("默认语言", selection: Binding(
                get: { voice.localeChoice },
                set: { voice.localeChoice = $0 }
            )) {
                ForEach(IOSVoiceInput.LocaleChoice.allCases) { choice in
                    Text(verbatim: choice.displayName).tag(choice)
                }
            }

            NavigationLink {
                IOSVoiceVocabularyView()
            } label: {
                LabeledContent("自定义词表") {
                    Text(verbatim: "\(voice.geminiCustomVocabulary.count) 词")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        } header: {
            Text("语音输入")
        } footer: {
            Text(verbatim: "通过 Gemini Live API WebSocket 实时流式推送 16 kHz PCM 音频并即时出字。\(voice.geminiMode.description)。API Key 仅保存在本机钥匙串中。")
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            keyDraft = voice.geminiApiKey
        }
    }

    private func testConnection() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        voice.geminiApiKey = key
        isTesting = true
        testResult = nil
        let cfg = GeminiLiveTranscribeClient.Config(
            apiKey: key,
            languageCodes: voice.localeChoice.geminiLanguageCodes,
            mode: voice.geminiMode,
            customVocabulary: voice.geminiCustomVocabulary
        )
        Task {
            let result = await GeminiLiveTranscribeClient.testConnection(config: cfg)
            isTesting = false
            switch result {
            case .success:
                testResult = (true, "连接成功 · \(GeminiLiveTranscribeClient.modelID) 已就绪")
                Haptics.success()
            case .failure(let error):
                testResult = (false, error.localizedDescription)
                Haptics.error()
            }
        }
    }
}

/// Focused sheet opened when tapping the composer's mic button before an AI Studio API Key is set.
struct IOSVoiceSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                IOSVoiceSettingsSection()
            }
            .navigationTitle("语音输入设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Sub-page for editing the AI Studio custom vocabulary list on iPhone.
private struct IOSVoiceVocabularyView: View {
    @State private var vocabDraft = ""
    @State private var newTerm = ""
    @State private var loaded = false

    private var voice: IOSVoiceInput { .shared }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    TextField("输入新词（支持逗号批量）", text: $newTerm)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { addNewTerms() }
                    Button("添加") { addNewTerms() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("快速添加")
            }

            Section {
                TextEditor(text: $vocabDraft)
                    .font(Theme.mono)
                    .frame(minHeight: 180)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: vocabDraft) { _, newValue in
                        if voice.geminiCustomVocabularyRaw != newValue {
                            voice.geminiCustomVocabularyRaw = newValue
                        }
                    }
            } header: {
                HStack {
                    Text("词表内容")
                    Spacer()
                    Text(verbatim: "\(voice.geminiCustomVocabulary.count) / 1000")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
            } footer: {
                Text("用逗号、顿号或换行分隔，可随时直接编辑删除。每次启动 AI Studio 转写时自动带上以提升专有名词准确率。")
            }

            Section {
                Button("恢复默认词表") {
                    voice.resetDefaultVocabulary()
                    vocabDraft = voice.geminiCustomVocabularyRaw
                    Haptics.selection()
                }
                Button("清空词表", role: .destructive) {
                    voice.geminiCustomVocabularyRaw = ""
                    vocabDraft = ""
                    Haptics.selection()
                }
                .disabled(voice.geminiCustomVocabulary.isEmpty)
            }
        }
        .navigationTitle("自定义词表")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            vocabDraft = voice.geminiCustomVocabularyRaw
        }
    }

    private func addNewTerms() {
        let trimmed = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        voice.appendVocabularyTerms(trimmed)
        vocabDraft = voice.geminiCustomVocabularyRaw
        newTerm = ""
        Haptics.selection()
    }
}
#endif
