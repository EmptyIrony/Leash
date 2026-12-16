import AppKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Instant-Start AI Home Canvas for Leash Mac:
/// - Unpaired: clean 2-step guided setup with automatic `leash://pair` clipboard detection.
/// - Connected: 1-line witty context-aware slogan (time/battery/calendar/location) +
///   aggregated 3-agent Instant Composer (Antigravity / Claude Code / Codex, defaults to last-used model) +
///   unified Workspace picker with automatic Claude Code container path mapping + Voice Input (`⌘⇧M`).
/// Designed from the ground up to shine on both tall portrait monitors and widescreen displays.
struct MacWelcomeView: View {
    @Environment(AppModel.self) var model
    @Environment(MacNavigation.self) var navigation

    var onOpenSwitcher: () -> Void
    var onOpenQuota: () -> Void

    var slogans: MacSloganEngine { .shared }
    var catalog: MacModelCatalog { .shared }

    // Onboarding state
    @State var clipboardPairURL: URL?
    @State var showManual = false
    @State var host = ""
    @State var port = "8787"
    @State var token = ""
    @State var pairError: String?
    @State var copiedCommand = false

    // Instant Home Composer state
    @State var draft = ""
    @State var images: [Data] = []
    @State var files: [PendingFile] = []
    @State var pickerItems: [PhotosPickerItem] = []
    @State var showPhotoPicker = false
    @State var showFileImporter = false
    @State var isDropTargeted = false

    @State var selectedAgent: String = "agy"
    @State var selectedModelValue: String = ""
    @State var selectedModelName: String = ""
    @State var selectedEffort: String?
    @State var selectedMode: String?
    @State var selectedCanonicalWorkspace: String = "~"
    @State var selectionInitialized = false

    @State var showModelPopover = false
    @State var showWorkspacePopover = false
    @State var showRemoteBrowser = false
    @State var launching = false
    @State var launchError: String?
    @State var sloganHovered = false
    @State var containerWidth: CGFloat = 760
    @FocusState var composerFocused: Bool

    static let pairCommand = "leash pair"
    static let voiceOwnerID = "mac.home.composer"

    var aura: Color { AgentAura.color(for: selectedAgent) }
    var compact: Bool { containerWidth < 600 }
    var imageInput: Bool { model.agent(selectedAgent)?.imageInput ?? model.imageInput }

    var workspaceResolution: MacWorkspaceMapper.Resolution {
        MacWorkspaceMapper.resolve(selectedCanonicalWorkspace, for: selectedAgent, in: model)
    }

    var workspaceCanonical: MacWorkspaceMapper.CanonicalWorkspace {
        MacWorkspaceMapper.canonicalize(selectedCanonicalWorkspace, agent: nil, model: model)
    }

    var canSend: Bool {
        guard !launching, model.isReady(selectedAgent) else { return false }
        if case .unmountedInCC = workspaceResolution { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty || !files.isEmpty
    }


    init(
        onOpenSwitcher: @escaping () -> Void,
        onOpenQuota: @escaping () -> Void
    ) {
        self.onOpenSwitcher = onOpenSwitcher
        self.onOpenQuota = onOpenQuota
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: compact ? 20 : 32)
                    Group {
                        if !model.isConfigured {
                            onboardingCanvas
                        } else {
                            instantHomeCanvas
                        }
                    }
                    .frame(maxWidth: 680)
                    Spacer(minLength: compact ? 28 : 56)
                }
                .padding(.horizontal, compact ? 16 : 32)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollIndicators(.hidden)
        }
        .background {
            ZStack {
                Theme.macCanvas
                // Subtle ambient radial luminance gradient centered behind the hero composer so Liquid Glass refracts evenly
                RadialGradient(
                    colors: [aura.opacity(0.085), AgentAura.secondary(for: selectedAgent).opacity(0.03), .clear],
                    center: UnitPoint(x: 0.5, y: 0.44),
                    startRadius: 24,
                    endRadius: 540
                )
            }
            .ignoresSafeArea()
            .animation(Motion.layout, value: selectedAgent)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .onAppear {
            checkClipboardForPairLink()
            initializeSelectionIfNeeded()
            slogans.refresh(model: model)
            if model.isConfigured { composerFocused = true }
        }
        .onChange(of: model.agents.map(\.id)) { _, _ in
            initializeSelectionIfNeeded()
        }
        .onChange(of: selectedAgent) { old, new in
            if selectionInitialized && old != new {
                LeashSoundEngine.shared.play(.swap)
            }
        }
        .onChange(of: navigation.voiceToggleTick) { _, _ in
            guard navigation.selection == nil, model.isConfigured else { return }
            composerFocused = true
            MacVoiceInput.shared.toggle(ownerID: Self.voiceOwnerID, currentDraft: draft) { updated in
                draft = updated
            }
        }
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
        .onDisappear {
            if MacVoiceInput.shared.isRecording(for: Self.voiceOwnerID) {
                MacVoiceInput.shared.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkClipboardForPairLink()
            slogans.syncPermissionStates()
        }
        .composerKeys(focused: composerFocused && !launching && model.isConfigured, pastes: true) { takePasted($0) }
        .sheet(isPresented: $showRemoteBrowser) {
            let startPath: String? = {
                if case .mapped(let p, _) = workspaceResolution { return p }
                return nil
            }()
            MacFolderBrowserSheet(initialPath: startPath, agent: selectedAgent) { picked in
                let c = MacWorkspaceMapper.canonicalize(picked, agent: selectedAgent, model: model)
                selectedCanonicalWorkspace = c.canonicalPath
                persistDraftPreferences()
            }
            .environment(model)
        }
    }

    // MARK: - Instant-Start Home Canvas

    var instantHomeCanvas: some View {
        let pendingList = model.pending.values.sorted { $0.key < $1.key }
        let recents = MacWorkspaceMapper.unifiedRecentWorkspaces(in: model)

        return VStack(spacing: compact ? 18 : 24) {
            // 1. Centered Context Pill + Mathematically Centered 1-Line Slogan
            VStack(spacing: 14) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        if let badge = slogans.contextBadge {
                            Text(verbatim: badge)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(aura)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .glassEffect(.regular.tint(aura.opacity(0.14)), in: .capsule)
                        }
                        if slogans.canRequestPrivacy {
                            Button {
                                slogans.requestPersonalizationAccess(model: model)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 10))
                                    Text("开启日程/位置感知")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .help(Text("授权日历与位置后，标语会结合你的日程与所在城市随机生成"))
                        }
                        Button {
                            LeashSoundEngine.shared.play(.swap)
                            withAnimation(Motion.quick) { slogans.roll(model: model, forceNew: true) }
                        } label: {
                            Image(systemName: "dice")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .opacity(sloganHovered ? 1 : 0.65)
                        .help(Text("换一句标语"))
                    }
                }

                Text(verbatim: slogans.currentSlogan.isEmpty ? "今天想让 AI 帮你搞定什么？" : slogans.currentSlogan)
                    .font(.system(size: compact ? 21 : 25, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .contentTransition(.opacity)
                    .id(slogans.currentSlogan)
            }
            .onHover { inside in withAnimation(Motion.quick) { sloganHovered = inside } }
            .animation(Motion.quick, value: slogans.currentSlogan)

            // 2. Hero Instant Liquid Glass Composer Card
            homeComposerCard

            // 3. Pending approvals alert (Liquid Glass amber card)
            if let first = pendingList.first, let sid = first.sessionId {
                Button { navigation.select(sid) } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.attention)
                            .frame(width: 30, height: 30)
                            .background(Theme.attention.opacity(0.16), in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pendingList.count == 1 ? "1 个请求正等待你的审批" : "\(pendingList.count) 个请求正等待你的审批")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text(verbatim: first.toolTitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Text("去处理")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.attention)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.attention)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(Theme.attention.opacity(0.14)).interactive(), in: .rect(cornerRadius: 14))
            }

            // 4. One-Click Quick Starter Chips
            quickStarterRow

            // 5. Recent Workspaces Quick-Switch Chips (1 click switches workspace for next send)
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("最近项目")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                        Spacer()
                        if model.isConnected {
                            Button(action: onOpenQuota) {
                                HStack(spacing: 4) {
                                    let tight = model.tightestPool?.minFraction
                                    RingGauge(fraction: tight, size: 11, lineWidth: 1.8, tint: (tight ?? 1) < 0.4 ? quotaTint(tight) : Theme.accent)
                                    Text("配额详情")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .macHover(cornerRadius: 6)
                        }
                    }

                    GlassEffectContainer(spacing: 10) {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: compact ? 145 : 175), spacing: 9)],
                            spacing: 9
                        ) {
                            ForEach(recents.prefix(6)) { ws in
                                let isPicked = ws.canonicalPath == workspaceCanonical.canonicalPath
                                Button {
                                    withAnimation(Motion.quick) {
                                        selectedCanonicalWorkspace = ws.canonicalPath
                                        persistDraftPreferences()
                                        composerFocused = true
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: ws.isGeneral ? "tray.fill" : "folder.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(isPicked ? aura : Theme.textSecondary)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(verbatim: ws.title)
                                                .font(.system(size: 12.5, weight: isPicked ? .semibold : .medium))
                                                .foregroundStyle(Theme.textPrimary)
                                                .lineLimit(1)
                                            Text(verbatim: ws.canonicalPath)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(Theme.textTertiary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer(minLength: 2)
                                        if isPicked {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 12))
                                                .foregroundStyle(aura)
                                        }
                                    }
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 9)
                                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular.tint(isPicked ? aura.opacity(0.16) : .clear).interactive(), in: .rect(cornerRadius: 12))
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }
}
