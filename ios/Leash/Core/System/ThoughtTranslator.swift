import Foundation
import Observation
import SwiftUI
import Translation

/// Apple-platform on-device translator for Gemini process thoughts (English -> Simplified Chinese).
/// Uses Apple's built-in `Translation` framework strictly on-device; never calls external translation services.
@Observable
@MainActor
final class ThoughtTranslator {
    static let shared = ThoughtTranslator()

    static let enabledKey = "translateGeminiThoughts"
    static let sourceLanguage = Locale.Language(identifier: "en")
    static let targetLanguage = Locale.Language(identifier: "zh-Hans")

    /// User preference (Settings toggle). Defaults to on for Apple platforms.
    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled {
                Task { await refreshAvailability() }
            } else {
                // Cancel queued work cleanly when toggled off.
                for job in queue { job.item?.isTranslating = false }
                queue.removeAll()
                queuedIds.removeAll()
            }
        }
    }

    /// Current local language-pack status for en -> zh-Hans.
    private(set) var availability: LanguageAvailability.Status?
    /// Non-nil when a view's `.translationTask` should prompt Apple's native offline language pack download.
    var downloadConfiguration: TranslationSession.Configuration?
    /// True while an explicit download/preparation prompt is in flight.
    private(set) var isPreparingDownload = false
    /// Incremented whenever the language pack finishes installing so visible rows immediately retry.
    private(set) var readinessVersion = 0

    @ObservationIgnored private var installedSession: TranslationSession?
    @ObservationIgnored private var cache: [String: String] = [:]
    @ObservationIgnored private var cacheOrder: [String] = []
    @ObservationIgnored private var queue: [QueuedJob] = []
    @ObservationIgnored private var queuedIds: Set<UUID> = []
    @ObservationIgnored private var inFlightIds: Set<UUID> = []
    @ObservationIgnored private var activeWorkers = 0
    @ObservationIgnored private var autoPromptedDownload = false

    private struct QueuedJob {
        let id: UUID
        weak var item: MessageItem?
        let source: String
    }

    private static let cacheLimit = 256
    /// Bounded parallelism: translates up to 3 thoughts concurrently off the main thread via `translationd`
    /// without saturating Apple's on-device translation daemon when expanding a long history turn.
    private static let maxConcurrent = 3

    private init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.enabled = true
        } else {
            self.enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
    }

    func refreshAvailability() async {
        let status = await LanguageAvailability().status(from: Self.sourceLanguage, to: Self.targetLanguage)
        availability = status
        if status == .installed {
            if installedSession == nil {
                installedSession = TranslationSession(installedSource: Self.sourceLanguage, target: Self.targetLanguage)
            }
            readinessVersion += 1
        } else {
            installedSession = nil
        }
    }

    /// Triggers Apple's native on-device language pack download sheet via `.translationTask`.
    func requestDownload(userInitiated: Bool) {
        if !userInitiated && autoPromptedDownload { return }
        autoPromptedDownload = true
        isPreparingDownload = true
        if downloadConfiguration == nil {
            downloadConfiguration = TranslationSession.Configuration(source: Self.sourceLanguage, target: Self.targetLanguage)
        } else {
            downloadConfiguration?.invalidate()
        }
    }

    /// Called by `.translationTask(translator.downloadConfiguration)` to prepare the local en -> zh-Hans pack.
    func handleDownloadSession(_ session: TranslationSession) async {
        defer {
            isPreparingDownload = false
            downloadConfiguration = nil
        }
        do {
            try await session.prepareTranslation()
        } catch {
            // User cancelled or system unable to download right now; fall back silently to original English.
        }
        await refreshAvailability()
    }

    /// Translates a completed Gemini thought `MessageItem` (English -> Simplified Chinese) on-device.
    /// Intentionally waits until the thought finishes streaming (`live == false`) to avoid mid-stream flicker.
    func translateIfNeeded(_ item: MessageItem, live: Bool) {
        guard enabled, !live, item.role == .thought else { return }
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if item.translatedSource == trimmed, item.translatedText != nil { return }

        guard Self.needsEnglishToChinese(trimmed) else {
            // Already Chinese or trivial punctuation: clear stale translation if any and skip.
            if item.translatedSource != trimmed {
                item.translatedSource = trimmed
                item.translatedText = nil
            }
            return
        }

        if let hit = cache[trimmed] {
            item.translatedSource = trimmed
            item.translatedText = hit
            item.isTranslating = false
            return
        }

        let itemId = item.id
        if inFlightIds.contains(itemId) { return }
        if queuedIds.contains(itemId) {
            if let idx = queue.firstIndex(where: { $0.id == itemId }) {
                queue[idx] = QueuedJob(id: itemId, item: item, source: trimmed)
            }
            return
        }

        item.isTranslating = true
        queuedIds.insert(itemId)
        queue.append(QueuedJob(id: itemId, item: item, source: trimmed))
        drainQueue()
    }

    private func drainQueue() {
        while activeWorkers < Self.maxConcurrent, !queue.isEmpty {
            // LIFO: translate the newest/bottom-most visible thought first, then catch up older ones above.
            let job = queue.removeLast()
            queuedIds.remove(job.id)
            guard let item = job.item else { continue }
            inFlightIds.insert(job.id)
            activeWorkers += 1
            Task { [weak self] in
                guard let self else { return }
                await self.performTranslation(for: item, source: job.source)
                self.inFlightIds.remove(job.id)
                self.activeWorkers -= 1
                self.drainQueue()
            }
        }
    }

    private func performTranslation(for item: MessageItem, source: String) async {
        defer { item.isTranslating = false }
        guard enabled else { return }
        let latest = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let textToTranslate = latest.isEmpty ? source : latest
        if item.translatedSource == textToTranslate, item.translatedText != nil { return }
        if let hit = cache[textToTranslate] {
            item.translatedSource = textToTranslate
            item.translatedText = hit
            return
        }

        if availability == nil {
            await refreshAvailability()
        }
        guard !Task.isCancelled else { return }

        switch availability {
        case .installed:
            break
        case .supported:
            requestDownload(userInitiated: false)
            return
        case .unsupported, .none:
            return
        }

        let session = installedSession ?? TranslationSession(installedSource: Self.sourceLanguage, target: Self.targetLanguage)
        installedSession = session

        do {
            let translated = try await translatePreservingStructure(textToTranslate, using: session)
            guard !Task.isCancelled else { return }
            let cleaned = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            storeCache(source: textToTranslate, translated: cleaned)
            item.translatedSource = textToTranslate
            item.translatedText = cleaned
        } catch TranslationError.notInstalled {
            availability = .supported
            installedSession = nil
            requestDownload(userInitiated: false)
        } catch {
            // Keep original text on transient errors.
        }
    }

    /// Translates line-by-line to keep paragraph breaks, bullet prefixes, bold headers, and inline code intact.
    private func translatePreservingStructure(_ text: String, using session: TranslationSession) async throws -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for rawLine in lines {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || !Self.needsEnglishToChinese(trimmed) {
                out.append(line)
                continue
            }
            let leadingSpaces = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
            var body = String(line.dropFirst(leadingSpaces.count))
            var prefix = leadingSpaces

            // Preserve markdown list prefixes (- , * , + , 1. )
            if body.hasPrefix("- ") || body.hasPrefix("* ") || body.hasPrefix("+ ") {
                prefix += String(body.prefix(2))
                body = String(body.dropFirst(2))
            } else if let dot = body.firstIndex(where: { $0 == "." || $0 == ")" }),
                      dot > body.startIndex,
                      body[body.startIndex..<dot].allSatisfy(\.isNumber),
                      body[body.index(after: dot)...].hasPrefix(" ") {
                let end = body.index(dot, offsetBy: 2)
                prefix += String(body[..<end])
                body = String(body[end...])
            }

            // Preserve whole-line bold headers common in Gemini thoughts (e.g. **Inspecting tests**)
            let isBoldHeader = body.count > 4 && body.hasPrefix("**") && body.hasSuffix("**")
                && !body.dropFirst(2).dropLast(2).contains("**")
            let core = isBoldHeader ? String(body.dropFirst(2).dropLast(2)) : body

            let translatedCore = try await translateSegment(core, using: session)
            let formatted = isBoldHeader ? "**\(translatedCore)**" : translatedCore
            out.append(prefix + formatted)
        }
        return out.joined(separator: "\n")
    }

    private func translateSegment(_ text: String, using session: TranslationSession) async throws -> String {
        if #available(iOS 26.4, macOS 26.4, *), text.contains("`") {
            let attr = Self.attributedSkippingInlineCode(text)
            let response = try await session.translate(attr)
            if let attributed = response.attributedTargetText {
                return String(attributed.characters)
            }
            return response.targetText
        }
        let response = try await session.translate(text)
        return response.targetText
    }

    /// Marks `` `inline code` `` spans with Apple's native `skipsTranslation` attribute so identifiers stay intact.
    @available(iOS 26.4, macOS 26.4, *)
    private static func attributedSkippingInlineCode(_ text: String) -> AttributedString {
        var result = AttributedString()
        var idx = text.startIndex
        while idx < text.endIndex {
            if let open = text[idx...].firstIndex(of: "`"),
               let close = text[text.index(after: open)...].firstIndex(of: "`") {
                if open > idx {
                    result.append(AttributedString(text[idx..<open]))
                }
                let end = text.index(after: close)
                var codeAttr = AttributedString(text[open..<end])
                codeAttr.translation.skipsTranslation = true
                result.append(codeAttr)
                idx = end
            } else {
                result.append(AttributedString(text[idx...]))
                break
            }
        }
        return result
    }

    private func storeCache(source: String, translated: String) {
        if cache[source] == nil {
            cacheOrder.append(source)
            if cacheOrder.count > Self.cacheLimit {
                let oldest = cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        cache[source] = translated
    }

    /// True when the prose (excluding `` `inline code` `` and URLs) is predominantly English rather than Chinese.
    nonisolated static func needsEnglishToChinese(_ text: String) -> Bool {
        var stripped = ""
        stripped.reserveCapacity(text.count)
        var inCode = false
        for ch in text {
            if ch == "`" { inCode.toggle(); continue }
            if !inCode { stripped.append(ch) }
        }

        var latin = 0
        var cjk = 0
        for scalar in stripped.unicodeScalars {
            let v = scalar.value
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                latin += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
            }
        }
        guard latin >= 6 else { return false }
        if cjk == 0 { return true }
        return cjk * 3 < latin
    }
}

/// Shared Settings section for Apple platforms (iOS & macOS) to toggle and prepare local Gemini thought translation.
struct GeminiTranslationSettingsSection: View {
    private var translator: ThoughtTranslator { .shared }

    var body: some View {
        Section {
            Toggle(
                "翻译 Gemini 思考过程为中文",
                isOn: Binding(get: { translator.enabled }, set: { translator.enabled = $0 })
            )

            if translator.enabled {
                LabeledContent("本地翻译引擎") {
                    statusLabel
                }

                if translator.availability == .supported {
                    Button {
                        translator.requestDownload(userInitiated: true)
                    } label: {
                        HStack(spacing: 6) {
                            if translator.isPreparingDownload {
                                ProgressView().controlSize(.small)
                            }
                            Text(translator.isPreparingDownload ? "准备下载语言包…" : "下载英→中离线语言包")
                        }
                    }
                    .disabled(translator.isPreparingDownload)
                }
            }
        } header: {
            Text("思考过程本地翻译")
        } footer: {
            Text("Apple 平台专属：仅对 Gemini 模型的英文思考过程，在整段生成完成后使用系统内置离线翻译译为中文，不调用任何外部翻译服务。")
        }
        .task {
            await translator.refreshAvailability()
        }
        .translationTask(translator.downloadConfiguration) { session in
            await translator.handleDownloadSession(session)
        }
    }

    @ViewBuilder private var statusLabel: some View {
        switch translator.availability {
        case .installed:
            HStack(spacing: 6) {
                Circle().fill(Theme.success).frame(width: 7, height: 7)
                Text("Apple 本地离线已就绪")
                    .foregroundStyle(Theme.textPrimary)
            }
        case .supported:
            HStack(spacing: 6) {
                Circle().fill(Theme.attention).frame(width: 7, height: 7)
                Text("需下载离线语言包")
                    .foregroundStyle(Theme.textSecondary)
            }
        case .unsupported:
            Text("当前设备暂不支持")
                .foregroundStyle(Theme.textSecondary)
        case .none:
            Text("检测中…")
                .foregroundStyle(Theme.textTertiary)
        }
    }
}
