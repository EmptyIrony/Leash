#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

extension ChatView {
    /// Handles Finder drag-and-drop onto the macOS chat area.
    func handleMacDrop(_ providers: [NSItemProvider]) -> Bool {
        let s = macComposer.summary
        let isBtw = model.asksSideQuestions(store.agent) && s.isBtwPrefix
        guard canWrite, !s.isShell, !isBtw else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else { url = nil }
                guard let url else { return }
                Task { @MainActor in
                    let ext = url.pathExtension.lowercased()
                    let isImg = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "gif"].contains(ext)
                    if isImg, imageInput, let data = try? Data(contentsOf: url), let jpeg = ImageTools.jpeg(data) {
                        withAnimation(Motion.quick) { store.unsent.images.append(jpeg) }
                    } else {
                        let loaded = PendingFile.load(.success([url]), agent: store.agent, model: model)
                        withAnimation(Motion.quick) { store.unsent.files += loaded.files }
                        if let msg = loaded.errorMessage { store.composerError = msg; Haptics.error() }
                    }
                }
            }
        }
        return true
    }

    /// Vibrant interactive starter shown inside an empty macOS conversation so anyone can start with 1 click.
    var macEmptyStarter: some View {
        let starters: [(icon: String, title: LocalizedStringKey, prompt: String)] = [
            ("map.fill", "Explain this project", String(localized: "Give me a concise overview of this project's structure, key files, and how everything fits together.")),
            ("clock.arrow.circlepath", "Review recent changes", String(localized: "Summarize recent git changes and uncommitted work in this folder, highlighting anything risky.")),
            ("ant.fill", "Find bugs & edge cases", String(localized: "Inspect the codebase for subtle bugs, race conditions, or error-handling gaps.")),
            ("sparkles", "Suggest improvements", String(localized: "Identify the highest-impact performance or UX improvements we can make next."))
        ]

        return VStack(spacing: 24) {
            VStack(spacing: 12) {
                MacAgentOrb(agent: store.agent, size: 54, pulsing: false)
                Group {
                    switch store.agent {
                    case "claude": Text("What shall we build with Claude?")
                    case "codex": Text("What shall we build with Codex?")
                    default: Text("What shall we build with Antigravity?")
                    }
                }
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.textPrimary)

                if let folder = model.folderShown(store), !folder.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.accent)
                        Text(verbatim: folder)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Theme.macSunkenBg, in: Capsule())
                    .overlay { Capsule().strokeBorder(Theme.macSunkenBorder) }
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(Array(starters.enumerated()), id: \.offset) { _, s in
                    Button {
                        clearComposerError()
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            model.send(store, text: s.prompt, images: store.unsent.images, files: store.unsent.files, steer: false)
                            macComposer.reset()
                            store.unsent.clear()
                            pinned = true
                        }
                        scrollToBottom(animated: true)
                        sendTick += 1
                        macComposer.requestFocus()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: s.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(AgentAura.color(for: store.agent))
                                .frame(width: 28, height: 28)
                                .background(AgentAura.color(for: store.agent).opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(s.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
                        .macHover(cornerRadius: 12)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.pressable(scale: 0.985))
                    .disabled(!composerEnabled)
                }
            }
            .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }
}
#endif
