import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct AnswerView: View {
    let item: MessageItem
    var live = false
    var onFork: (() -> Void)? = nil
    #if os(macOS)
    @State private var hovering = false
    @State private var copied = false
    #endif
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MarkdownView(text: item.text, live: live)
            if !item.images.isEmpty || !item.files.isEmpty { MessageAttachments(images: item.images, files: item.files) }
            #if os(macOS)
            if !live {
                HStack(spacing: 4) {
                    copyButton
                    if let onFork {
                        forkButton(onFork)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, -4)
                .transition(.opacity)
            }
            #endif
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(Motion.quick, value: live)
            .messageMenu(item.text, markdown: true, onFork: live ? nil : onFork)
            #if os(macOS)
            .onHover { hovering = $0 }
            #endif
    }

    #if os(macOS)
    private var copyButton: some View {
        Button {
            Platform.copy(item.text)
            MacToastCenter.shared.show(String(localized: "Copied response"), systemImage: "doc.on.doc")
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? "Copied" : "Copy response")
            }
            .font(Theme.MacFont.meta)
            .foregroundStyle(copied ? Theme.success : Theme.textTertiary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .macHover(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, -6)
        .opacity(hovering || copied ? 1 : 0)
        .allowsHitTesting(hovering || copied)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: copied)
        .help("Copy response")
        .accessibilityLabel("Copy response")
    }

    private func forkButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch")
                Text("Fork from here")
            }
            .font(Theme.MacFont.meta)
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .macHover(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(hovering || copied ? 1 : 0)
        .allowsHitTesting(hovering || copied)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: copied)
        .help("Fork from here")
        .accessibilityLabel("Fork from here")
    }
    #endif
}

/// Each CLI's own names for its permission modes, localized (the agents send English names).
enum ModeNames {
    static func name(_ id: String, agent: String, fallback: String) -> String {
        if agent == "codex" {
            // Codex (codex-acp): its approval presets
            switch id {
            case "read-only": return String(localized: "Read-only")
            case "workspace-write": return String(localized: "Workspace access")
            case "agent": return String(localized: "Auto review")
            case "agent-full-access": return String(localized: "Full access")
            default: return fallback
            }
        }
        if agent == "claude" {
            // Claude Code (claude-agent-acp): default = "Manual", the CLI's --permission-mode manual
            switch id {
            case "default": return String(localized: "Manual")
            case "acceptEdits": return String(localized: "Accept edits")
            case "plan": return String(localized: "Plan")
            case "auto": return String(localized: "Auto")
            case "dontAsk": return String(localized: "Don't ask")
            case "bypassPermissions": return String(localized: "Bypass permissions")
            default: return fallback
            }
        }
        // Antigravity (agy acp), plus Leash's bridge-side "turbo"
        switch id {
        case "default": return String(localized: "Default")
        case "accept-edits": return String(localized: "Accept edits")
        case "auto": return String(localized: "Auto")
        case "plan": return String(localized: "Plan")
        case "turbo": return String(localized: "Turbo")
        default: return fallback
        }
    }

    /// Modes that run everything without asking: agy's Turbo, Claude Code's Bypass permissions.
    static func approvesAll(_ id: String) -> Bool { id == "turbo" || id == "bypassPermissions" }

    /// Confirmation body before turning on an approve-all mode; a project's coordinator also notes that its tasks follow.
    @MainActor
    static func approveAllMessage(mode: String, sessionId: String, in model: AppModel) -> String {
        approveAllMessage(mode: mode, isProjectCoordinator: model.isProjectCoordinator(sessionId))
    }

    static func approveAllMessage(mode: String, isProjectCoordinator: Bool) -> String {
        let base = mode == "bypassPermissions"
            ? String(localized: "Claude Code will run every command and edit in this conversation without asking you first.")
            : String(localized: "Every command and edit the agent asks for in this conversation will be approved automatically on the computer running the bridge.")
        guard isProjectCoordinator else { return base }
        let note = String(localized: "The project’s tasks follow, including those already running, except where you set a task’s mode yourself.")
        return base + (base.hasSuffix("。") ? "" : " ") + note
    }
}

enum EffortNames {
    static func name(_ id: String, fallback: String) -> String {
        switch id {
        case "low": return String(localized: "Low")
        case "medium": return String(localized: "Medium")
        case "high": return String(localized: "High")
        case "xhigh": return String(localized: "Extra")
        case "max": return String(localized: "Max")
        case "default": return String(localized: "Default")
        default: return fallback
        }
    }

    static func blurb(_ id: String) -> String {
        switch id {
        case "default": return String(localized: "Use the model's own default.")
        case "low": return String(localized: "Fastest answers, light reasoning.")
        case "medium": return String(localized: "Balanced speed and depth.")
        case "high": return String(localized: "Thinks longer before acting. Good default for coding.")
        case "xhigh", "max": return String(localized: "Most thorough and slowest; uses more quota.")
        default: return ""
        }
    }
}

struct ChipLabel: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption.weight(.semibold))
            Text(text).font(.footnote.weight(.medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
        }
        .padding(.horizontal, 12).frame(height: 32)
        .contentShape(Capsule())
    }
}

/// A glass capsule that opens a picker for one server-driven config option.
struct OptionChip: View {
    let icon: String
    let label: String
    let option: ConfigOption
    var nameFor: (ConfigChoice) -> String = { $0.name }
    var onSelect: (String) -> Void
    @State private var tick = 0

    var body: some View {
        Menu {
            Picker(option.name, selection: Binding(get: { option.current.string ?? "" }, set: { onSelect($0); tick += 1 })) {
                ForEach(option.choices) { c in Text(nameFor(c)).tag(c.value) }
            }
        } label: {
            ChipLabel(icon: icon, text: label)
        }
        .customLabelMenu()
        .tint(Theme.textPrimary)
        .glassEffect(.regular.interactive(), in: .capsule)
        .haptic(.selection, trigger: tick)
    }
}


struct IdentifiedPath: Identifiable { let path: String; var id: String { path } }

enum ImageTools {
    /// Downscale to max 1600px via streaming ImageIO and re-encode as JPEG so 48MP photos never expand full
    /// uncompressed bitmaps into RAM on iPhone or Mac.
    nonisolated static func jpeg(_ data: Data, maxSide: CGFloat = 1600) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    #if os(iOS)
    /// Decodes a compact pre-scaled UIImage thumbnail off the main thread for composer strips.
    nonisolated static func thumbnail(_ data: Data, maxSide: Int = 168) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
    #endif
}

/// TEMP scroll diagnostics; prints only in Debug builds.
enum ScrollDebug {
    static let start = Date()
    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        print(String(format: "[scrolldbg %.3f] ", Date().timeIntervalSince(start)) + message())
        #endif
    }
}

/// Coalesces programmatic scroll-to-bottom requests onto a post-layout main-actor tick so `onScrollGeometryChange`
/// and animated `LazyVStack` updates never re-enter each other.
@MainActor
final class ScrollHelper {
    var proxy: ScrollViewProxy?
    private var task: Task<Void, Never>?
    private var pendingAnimated = false
    private var pendingForce = false
    private var pendingSettle = false
    private var pendingOnFirstPass: (@MainActor () -> Void)?
    private var animatingUntil: Date = .distantPast
    private var lastAutoScrollAt: Date = .distantPast

    var isAnimating: Bool { Date() < animatingUntil }

    func schedule(
        animated: Bool,
        force: Bool = false,
        settle: Bool = false,
        bypassAnimating: Bool = false,
        target: @escaping @MainActor () -> ChatView.TranscriptRow.ID?,
        canScroll: @escaping @MainActor () -> Bool,
        onFirstPass: (@MainActor () -> Void)? = nil
    ) {
        if animated { pendingAnimated = true }
        if force { pendingForce = true }
        if settle { pendingSettle = true }
        if let onFirstPass {
            let previous = pendingOnFirstPass
            pendingOnFirstPass = { previous?(); onFirstPass() }
        }
        if force, task != nil {
            // Upgrade an existing non-forced task so initial/load jumps are never dropped.
            task?.cancel()
            task = nil
        }
        guard task == nil else { return }
        let sinceLast = Date().timeIntervalSince(lastAutoScrollAt)
        let baseDelayMs = (force || pendingForce) ? 16 : max(16, Int((0.05 - min(0.05, sinceLast)) * 1000))
        // Never drop growth that arrives mid-animation (e.g. "Thinking…" appearing right after send): defer until the animation finishes.
        let animWaitMs = (!bypassAnimating && !force) ? max(0, Int((animatingUntil.timeIntervalSinceNow * 1000).rounded(.up))) : 0
        let delayMs = max(baseDelayMs, animWaitMs)
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            let useAnimation = self.pendingAnimated
            let doSettle = self.pendingSettle
            let onFirst = self.pendingOnFirstPass
            self.pendingAnimated = false
            self.pendingForce = false
            self.pendingSettle = false
            self.pendingOnFirstPass = nil
            self.task = nil
            guard let proxy = self.proxy, canScroll(), let id = target() else {
                ScrollDebug.log("helper skipped (canScroll or no target)")
                onFirst?()
                return
            }
            ScrollDebug.log("helper scrollTo \(id) animated=\(useAnimation) settle=\(doSettle)")
            self.lastAutoScrollAt = Date()
            if useAnimation {
                self.animatingUntil = Date().addingTimeInterval(0.38)
                withAnimation(Motion.layout) {
                    proxy.scrollTo(id, anchor: .bottom)
                }
                onFirst?()
            } else {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    proxy.scrollTo(id, anchor: .bottom)
                    onFirst?()
                }
            }
            if doSettle {
                // Follow-up passes settle height estimates after LazyVStack realizes the jumped-to target and neighbors.
                let delays = useAnimation ? [400] : [40, 80]
                self.task = Task { @MainActor [weak self] in
                    for delay in delays {
                        try? await Task.sleep(for: .milliseconds(delay))
                        guard let self, !Task.isCancelled else { return }
                        guard let proxy = self.proxy, canScroll(), let id = target() else {
                            self.task = nil
                            return
                        }
                        self.lastAutoScrollAt = Date()
                        ScrollDebug.log("helper settle scrollTo \(id) after \(delay)ms")
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            proxy.scrollTo(id, anchor: .bottom)
                        }
                    }
                    self?.task = nil
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        pendingAnimated = false
        pendingForce = false
        pendingSettle = false
        animatingUntil = .distantPast
        let onFirst = pendingOnFirstPass
        pendingOnFirstPass = nil
        onFirst?()
    }
}
