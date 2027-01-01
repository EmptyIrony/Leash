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
                retranslateAfterFlight.removeAll()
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
    @ObservationIgnored private var lineCache: [String: String] = [:]
    @ObservationIgnored private var lineCacheOrder: [String] = []
    @ObservationIgnored private var queue: [QueuedJob] = []
    @ObservationIgnored private var queuedIds: Set<UUID> = []
    @ObservationIgnored private var inFlightIds: Set<UUID> = []
    @ObservationIgnored private var retranslateAfterFlight: [UUID: PendingRetranslate] = [:]
    @ObservationIgnored private var activeWorkers = 0
    @ObservationIgnored private var autoPromptedDownload = false
    /// Test-only hook to override on-device `TranslationSession` execution in unit tests.
    @ObservationIgnored var testTranslateSegment: ((String) async throws -> String)?

    private struct QueuedJob {
        let id: UUID
        weak var item: MessageItem?
        /// Specific completed-paragraph prefix to translate during live streaming, or `nil` for full latest text.
        let targetSource: String?
    }

    private enum PendingRetranslate {
        case prefix(String)
        case full
    }

    private static let cacheLimit = 256
    private static let lineCacheLimit = 512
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

    /// Translates completed paragraphs (`\n\n`-delimited prefix) of a still-streaming Gemini thought on-device.
    /// Earlier paragraphs hit `lineCache` so each paragraph is translated once as soon as it closes.
    func translateCompletedParagraphsIfNeeded(_ item: MessageItem) {
        guard enabled, item.role == .thought else { return }
        guard let prefix = Self.completedParagraphPrefix(of: item.text) else { return }
        enqueue(item, targetSource: prefix)
    }

    /// Translates a completed or settled Gemini thought `MessageItem` (English -> Simplified Chinese) on-device.
    func translateIfNeeded(_ item: MessageItem, live: Bool) {
        guard enabled, !live, item.role == .thought else { return }
        enqueue(item, targetSource: nil)
    }

    private func enqueue(_ item: MessageItem, targetSource: String?) {
        let fullTrimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullTrimmed.isEmpty else { return }
        let textToTranslate = targetSource ?? fullTrimmed
        guard !textToTranslate.isEmpty else { return }

        // Already translated this exact text (or a longer prefix that already covers `targetSource`).
        if let existing = item.translatedSource, item.translatedText != nil {
            if existing == textToTranslate { return }
            if targetSource != nil, existing.count >= textToTranslate.count, existing.hasPrefix(textToTranslate) {
                return
            }
        }

        guard Self.needsEnglishToChinese(textToTranslate) else {
            // Already Chinese or trivial punctuation: only record stale-clear on full completion.
            if targetSource == nil, item.translatedSource != textToTranslate {
                item.translatedSource = textToTranslate
                item.translatedText = nil
            }
            return
        }

        if let hit = cache[textToTranslate] {
            item.translatedSource = textToTranslate
            item.translatedText = hit
            item.isTranslating = false
            return
        }

        let itemId = item.id
        if inFlightIds.contains(itemId) {
            if let prefix = targetSource {
                switch retranslateAfterFlight[itemId] {
                case .full:
                    break
                case .prefix(let existing) where existing.count >= prefix.count:
                    break
                default:
                    retranslateAfterFlight[itemId] = .prefix(prefix)
                }
            } else {
                retranslateAfterFlight[itemId] = .full
            }
            return
        }
        if queuedIds.contains(itemId) {
            if let idx = queue.firstIndex(where: { $0.id == itemId }) {
                let mergedTarget: String?
                switch (queue[idx].targetSource, targetSource) {
                case (nil, _), (_, nil):
                    mergedTarget = nil
                case (let old?, let next?):
                    mergedTarget = next.count > old.count ? next : old
                }
                queue[idx] = QueuedJob(id: itemId, item: item, targetSource: mergedTarget)
            }
            return
        }

        item.isTranslating = true
        queuedIds.insert(itemId)
        queue.append(QueuedJob(id: itemId, item: item, targetSource: targetSource))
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
                await self.performTranslation(for: item, targetSource: job.targetSource)
                self.inFlightIds.remove(job.id)
                let retry = self.retranslateAfterFlight.removeValue(forKey: job.id)
                self.activeWorkers -= 1
                if let retry, self.enabled {
                    switch retry {
                    case .full:
                        self.translateIfNeeded(item, live: false)
                    case .prefix:
                        self.translateCompletedParagraphsIfNeeded(item)
                    }
                }
                self.drainQueue()
            }
        }
    }

    private func performTranslation(for item: MessageItem, targetSource: String?) async {
        defer { item.isTranslating = false }
        guard enabled else { return }
        let fullTrimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let textToTranslate = targetSource ?? fullTrimmed
        guard !textToTranslate.isEmpty else { return }

        if let existing = item.translatedSource, item.translatedText != nil {
            if existing == textToTranslate { return }
            if targetSource != nil, existing.count >= textToTranslate.count, existing.hasPrefix(textToTranslate) {
                return
            }
        }
        if let hit = cache[textToTranslate] {
            item.translatedSource = textToTranslate
            item.translatedText = hit
            return
        }

        let session: TranslationSession?
        if testTranslateSegment != nil {
            session = nil
        } else {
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

            let s = installedSession ?? TranslationSession(installedSource: Self.sourceLanguage, target: Self.targetLanguage)
            installedSession = s
            session = s
        }

        do {
            let translated = try await translatePreservingStructure(textToTranslate, using: session)
            guard !Task.isCancelled, enabled else { return }
            let cleaned = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            storeCache(source: textToTranslate, translated: cleaned)

            // Guard against a stale shorter prefix overwriting a newer longer translation.
            let currentTrimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing = item.translatedSource, item.translatedText != nil,
               existing.count > textToTranslate.count, currentTrimmed.hasPrefix(existing) {
                return
            }
            guard currentTrimmed == textToTranslate || currentTrimmed.hasPrefix(textToTranslate) else { return }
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

    /// Translates line-by-line to keep paragraph breaks, bullet prefixes, bold headers, code fences, and inline code intact.
    private func translatePreservingStructure(_ text: String, using session: TranslationSession?) async throws -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var out: [String] = []
        out.reserveCapacity(lines.count)
        var fence: CodeFence?
        for rawLine in lines {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let nextFence = CodeFence.after(line, open: fence)
            if nextFence != fence {
                fence = nextFence
                out.append(line)
                continue
            }
            if fence != nil || trimmed.isEmpty || !Self.needsEnglishToChinese(trimmed) {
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

            let translatedCore: String
            if let hit = lineCache[core] {
                translatedCore = hit
            } else {
                let fresh = try await translateSegment(core, using: session)
                storeLineCache(source: core, translated: fresh)
                translatedCore = fresh
            }
            let formatted = isBoldHeader ? "**\(translatedCore)**" : translatedCore
            out.append(prefix + formatted)
        }
        return out.joined(separator: "\n")
    }

    private func translateSegment(_ text: String, using session: TranslationSession?) async throws -> String {
        if let hook = testTranslateSegment {
            return try await hook(text)
        }
        guard let session else { return text }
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

    private func storeLineCache(source: String, translated: String) {
        if lineCache[source] == nil {
            lineCacheOrder.append(source)
            if lineCacheOrder.count > Self.lineCacheLimit {
                let oldest = lineCacheOrder.removeFirst()
                lineCache.removeValue(forKey: oldest)
            }
        }
        lineCache[source] = translated
    }

    func resetForTesting() {
        for job in queue { job.item?.isTranslating = false }
        queue.removeAll()
        queuedIds.removeAll()
        retranslateAfterFlight.removeAll()
        cache.removeAll()
        cacheOrder.removeAll()
        lineCache.removeAll()
        lineCacheOrder.removeAll()
        testTranslateSegment = nil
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
            Text("Apple 平台专属：仅对 Gemini 模型的英文思考过程，按段落完成或思考结束后使用系统内置离线翻译译为中文，不调用任何外部翻译服务。")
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
