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
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation

    var onOpenSwitcher: () -> Void
    var onOpenQuota: () -> Void

    private var slogans: MacSloganEngine { .shared }
    private var catalog: MacModelCatalog { .shared }

    // Onboarding state
    @State private var clipboardPairURL: URL?
    @State private var showManual = false
    @State private var host = ""
    @State private var port = "8787"
    @State private var token = ""
    @State private var pairError: String?
    @State private var copiedCommand = false

    // Instant Home Composer state
    @State private var draft = ""
    @State private var images: [Data] = []
    @State private var files: [PendingFile] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var isDropTargeted = false

    @State private var selectedAgent: String = "agy"
    @State private var selectedModelValue: String = ""
    @State private var selectedModelName: String = ""
    @State private var selectedEffort: String?
    @State private var selectedMode: String?
    @State private var selectedCanonicalWorkspace: String = "~"
    @State private var selectionInitialized = false

    @State private var showModelPopover = false
    @State private var showWorkspacePopover = false
    @State private var showRemoteBrowser = false
    @State private var launching = false
    @State private var launchError: String?
    @State private var sloganHovered = false
    @State private var containerWidth: CGFloat = 760
    @FocusState private var composerFocused: Bool

    private static let pairCommand = "leash pair"
    private static let voiceOwnerID = "mac.home.composer"

    private var aura: Color { AgentAura.color(for: selectedAgent) }
    private var compact: Bool { containerWidth < 600 }
    private var imageInput: Bool { model.agent(selectedAgent)?.imageInput ?? model.imageInput }

    private var workspaceResolution: MacWorkspaceMapper.Resolution {
        MacWorkspaceMapper.resolve(selectedCanonicalWorkspace, for: selectedAgent, in: model)
    }

    private var workspaceCanonical: MacWorkspaceMapper.CanonicalWorkspace {
        MacWorkspaceMapper.canonicalize(selectedCanonicalWorkspace, agent: nil, model: model)
    }

    private var canSend: Bool {
        guard !launching, model.isReady(selectedAgent) else { return false }
        if case .unmountedInCC = workspaceResolution { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty || !files.isEmpty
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

    private var instantHomeCanvas: some View {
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

    // MARK: - Instant 3-Agent Liquid Glass Composer Card

    private var homeComposerCard: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            // Optional inline banners (errors, CC unmounted warning, attachments)
            if launchError != nil || !model.isReady(selectedAgent) || isCCUnmounted || !images.isEmpty || !files.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let launchError {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                            Text(verbatim: launchError).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Button { self.launchError = nil } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8).padding(.top, 4)
                    }

                    if !model.isReady(selectedAgent) {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.horizontal.circle").foregroundStyle(Theme.attention)
                            Text("\(model.agentLabel(selectedAgent)) 当前未就绪")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.attention)
                            Spacer()
                            if model.isConnected {
                                Button("重启") { model.restartAgent(selectedAgent) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                            }
                        }
                        .padding(.horizontal, 8).padding(.top, 4)
                    }

                    if case .unmountedInCC(let macDisplay) = workspaceResolution {
                        HStack(spacing: 8) {
                            Image(systemName: "shippingbox.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.attention)
                            Text("Claude Code 容器未挂载 \(macDisplay)，仅支持 ~/workspace 与 ~/Downloads")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("切到 ~/workspace") {
                                withAnimation(Motion.quick) {
                                    selectedCanonicalWorkspace = "~/workspace"
                                    persistDraftPreferences()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Theme.attention.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    if !images.isEmpty || !files.isEmpty {
                        MacAttachmentFlow {
                            ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                                if let img = PlatformImage(data: d) {
                                    Image(platformImage: img).resizable().scaledToFill().frame(width: 48, height: 48)
                                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                                        .overlay(alignment: .topTrailing) {
                                            Button { images.remove(at: i) } label: {
                                                Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                                            }
                                            .buttonStyle(.plain)
                                            .offset(x: 4, y: -4)
                                        }
                                }
                            }
                            ForEach(files) { f in
                                ComposerFileChip(file: f, uploading: launching) {
                                    files.removeAll { $0.id == f.id }
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                }
                .padding(.horizontal, 6).padding(.top, 6)
            }

            // Multi-line prompt input (morphs seamlessly in-place into blur-reveal voice surface while recording)
            let voiceActive = MacVoiceInput.shared.isRecording(for: Self.voiceOwnerID)
            ZStack(alignment: .topLeading) {
                TextField(homePlaceholder, text: $draft, axis: .vertical)
                    .lineLimit(1...8)
                    .font(Theme.MacFont.composer)
                    .lineSpacing(4)
                    .textFieldStyle(.plain)
                    .focused($composerFocused)
                    .disabled(launching)
                    .onSubmit { launchAndSend() }
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.command) { launchAndSend(); return .handled }
                        return .ignored
                    }
                    .opacity(voiceActive ? 0 : 1)
                    .allowsHitTesting(!voiceActive)

                if voiceActive {
                    MacVoiceInPlaceField(
                        ownerID: Self.voiceOwnerID,
                        font: Theme.MacFont.composer,
                        tint: aura,
                        onTapToEdit: { composerFocused = true }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture { composerFocused = true }
            }

            // Bottom integrated control bar (responsive for portrait widths)
            HStack(spacing: 4) {
                // Attach (+)
                Menu {
                    if imageInput {
                        Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                    }
                    Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 28, height: 28)
                        .macHover(cornerRadius: 7)
                        .contentShape(Rectangle())
                }
                .customLabelMenu()
                .disabled(launching)

                // Aggregated 3-Agent Model & Effort Picker
                Button { showModelPopover = true } label: {
                    HStack(spacing: 5) {
                        ProviderIcon(provider: selectedProvider, size: 14)
                        Text(verbatim: conciseSelectedModel)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if !compact, let eff = selectedEffort, !eff.isEmpty {
                            Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                            Text(verbatim: EffortNames.name(eff, fallback: eff))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(aura.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .macHover(cornerRadius: 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showModelPopover, arrowEdge: .bottom) {
                    MacAggregatedModelPopover(
                        selectedAgent: $selectedAgent,
                        selectedModelValue: $selectedModelValue,
                        selectedModelName: $selectedModelName,
                        selectedEffort: $selectedEffort,
                        onPicked: {
                            persistDraftPreferences()
                            showModelPopover = false
                        }
                    )
                    .environment(model)
                }

                // Unified Workspace Picker (with CC container mapping badge!)
                Button { showWorkspacePopover = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: workspaceCanonical.isGeneral ? "tray" : "folder.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(isCCUnmounted ? Theme.attention : Theme.accent)
                        Text(verbatim: workspaceCanonical.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isCCUnmounted ? Theme.attention : Theme.textPrimary)
                            .lineLimit(1)
                        if case .mapped(_, let containerPath?) = workspaceResolution, !compact {
                            Text(verbatim: "CC")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(AgentAura.color(for: "claude"))
                                .padding(.horizontal, 4.5).padding(.vertical, 1)
                                .background(AgentAura.color(for: "claude").opacity(0.14), in: Capsule())
                                .help(Text("已自动映射至 Claude Code 容器路径: \(containerPath)"))
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .macHover(cornerRadius: 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showWorkspacePopover, arrowEdge: .bottom) {
                    MacWorkspacePopover(
                        selectedAgent: selectedAgent,
                        selectedCanonical: $selectedCanonicalWorkspace,
                        onChooseMacFolder: { pickMacFolderWithPanel() },
                        onBrowseRemote: {
                            showWorkspacePopover = false
                            showRemoteBrowser = true
                        },
                        onPicked: {
                            persistDraftPreferences()
                            showWorkspacePopover = false
                        }
                    )
                    .environment(model)
                }

                // Mode Picker (compact)
                homeModeMenu

                Spacer(minLength: 4)

                // Voice Input (⌘⇧M)
                MacVoiceButton(
                    ownerID: Self.voiceOwnerID,
                    draft: $draft,
                    enabled: !launching,
                    onFocus: { composerFocused = true }
                )

                // Send button
                Button(action: launchAndSend) {
                    ZStack {
                        if launching {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(canSend ? .white : Theme.textTertiary)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(canSend || launching ? aura : Theme.macHoverBg)
                    )
                }
                .buttonStyle(.pressable)
                .disabled(!canSend)
                .help(Text("发送并创建新对话 (↩)"))
            }
            .padding(.horizontal, 9)
            .padding(.bottom, 8)
        }
        .glassEffect(.regular.tint(isDropTargeted ? aura.opacity(0.14) : .clear), in: .rect(cornerRadius: Theme.Radius.composer))
        .overlay {
            if isDropTargeted {
                shape.strokeBorder(aura, style: StrokeStyle(lineWidth: 2, dash: [6, 4])).allowsHitTesting(false)
            } else if composerFocused {
                shape.strokeBorder(aura.opacity(0.55), lineWidth: 1.4).allowsHitTesting(false)
            }
        }
        .shadow(color: composerFocused ? aura.opacity(0.12) : .black.opacity(0.06), radius: composerFocused ? 18 : 12, y: 5)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { handleDrop($0) }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
        .animation(Motion.quick, value: selectedAgent)
        .animation(Motion.quick, value: composerFocused)
        .animation(Motion.quick, value: isDropTargeted)
    }

    private var isCCUnmounted: Bool {
        if case .unmountedInCC = workspaceResolution { return true }
        return false
    }

    private var selectedProvider: Provider {
        if selectedAgent == "claude" { return .anthropic }
        if selectedAgent == "codex" { return .openai }
        return Provider.of(selectedModelValue.isEmpty ? nil : selectedModelValue)
    }

    private var conciseSelectedModel: String {
        if !selectedModelName.isEmpty {
            return ModelEffortPopover.conciseModelName(selectedModelName)
        }
        return model.agentLabel(selectedAgent)
    }

    private var homePlaceholder: String {
        "直接问 \(conciseSelectedModel)…（↩ 发送，⇧↩ 换行，⌘⇧M 语音输入）"
    }

    @ViewBuilder private var homeModeMenu: some View {
        let modes = catalog.modes(for: selectedAgent, hasTurbo: model.hasTurbo(selectedAgent))
        if !modes.isEmpty {
            let current = selectedMode ?? modes.first?.value ?? "default"
            let approveAll = ModeNames.approvesAll(current)
            let labelText = ModeNames.name(current, agent: selectedAgent, fallback: modes.first { $0.value == current }?.name ?? "Mode")
            Menu {
                Picker("Mode", selection: Binding(
                    get: { current },
                    set: { v in selectedMode = v; persistDraftPreferences() }
                )) {
                    ForEach(modes) { m in
                        Text(ModeNames.name(m.value, agent: selectedAgent, fallback: m.name)).tag(m.value)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: approveAll ? "bolt.fill" : (current == "plan" ? "list.bullet.clipboard" : "shield"))
                        .font(.system(size: 11, weight: .semibold))
                    if !compact {
                        Text(labelText)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(approveAll ? Theme.turbo : (current == "plan" ? Theme.running : Theme.textSecondary))
                .padding(.horizontal, 7)
                .frame(height: 28)
                .background(approveAll ? Theme.turbo.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .customLabelMenu()
            .help(Text("权限模式: \(labelText)"))
        }
    }

    private var quickStarterRow: some View {
        let starters: [(icon: String, label: String, prompt: String)] = [
            ("map", "梳理项目结构", "帮我快速梳理当前项目的目录结构、核心模块和入口文件。"),
            ("clock.arrow.circlepath", "审查最近改动", "总结当前目录最近的 git 改动和未提交修改，指出潜在风险。"),
            ("ant", "排查隐患 Bug", "帮我检查当前代码库里容易忽略的边界情况、并发隐患或性能瓶颈。"),
            ("sparkles", "提出优化建议", "从架构、性能和交互体验出发，给出最值得做的 3 个改进点。")
        ]

        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(starters, id: \.label) { item in
                        Button {
                            draft = item.prompt
                            composerFocused = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(aura)
                                Text(verbatim: item.label)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.textPrimary)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 31)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .disabled(launching)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }
            .frame(minWidth: min(max(containerWidth - (compact ? 32 : 64), 320), 680), alignment: .center)
        }
    }

    // MARK: - Launch & Send Pipeline

    private func launchAndSend() {
        guard canSend else { return }
        if MacVoiceInput.shared.isRecording(for: Self.voiceOwnerID) {
            MacVoiceInput.shared.stop(skipFinalDecode: true)
        }
        guard case .mapped(let targetCwd, _) = workspaceResolution else { return }

        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = images
        let pickedFiles = files
        let agentId = selectedAgent
        let modelVal = selectedModelValue
        let modelTitle = selectedModelName
        let effortVal = selectedEffort
        let modeVal = selectedMode
        let canonical = selectedCanonicalWorkspace

        // Remember this exact model & workspace as the default for next time!
        catalog.recordLaunch(MacModelCatalog.LaunchSelection(
            agentId: agentId,
            modelValue: modelVal,
            modelName: modelTitle,
            effortValue: effortVal,
            modeValue: modeVal,
            canonicalWorkspace: canonical
        ))

        launching = true
        launchError = nil

        Task {
            defer { launching = false }
            do {
                let sessionId = try await model.newSession(cwd: targetCwd, agent: agentId)
                let store = model.store(for: sessionId)

                // Apply chosen model, effort, and mode BEFORE sending the first turn!
                if !modelVal.isEmpty, let opt = store.modelOption, opt.current.string != modelVal,
                   opt.choices.contains(where: { $0.value == modelVal }) {
                    await model.setConfigAsync(store, option: opt, value: .string(modelVal))
                }
                if let eff = effortVal, !eff.isEmpty, let opt = store.effortOption, opt.current.string != eff,
                   opt.choices.contains(where: { $0.value == eff }) {
                    await model.setConfigAsync(store, option: opt, value: .string(eff))
                }
                if let modeVal, !modeVal.isEmpty {
                    await model.chooseModeAsync(modeVal, for: store)
                }

                var links: [JSON] = []
                for f in pickedFiles {
                    links.append(try await model.upload(f, to: store))
                }

                model.send(store, text: text, images: imgs, attachments: links)
                draft = ""
                images = []
                files = []
                navigation.select(sessionId)
            } catch {
                launchError = error.localizedDescription
            }
        }
    }

    private func initializeSelectionIfNeeded() {
        guard !selectionInitialized else { return }
        let initial = catalog.initialSelection(in: model)
        selectedAgent = initial.agentId
        selectedModelValue = initial.modelValue
        selectedModelName = initial.modelName
        selectedEffort = initial.effortValue
        selectedMode = initial.modeValue
        selectedCanonicalWorkspace = initial.canonicalWorkspace ?? "~"
        selectionInitialized = true
    }

    private func persistDraftPreferences() {
        catalog.recordLaunch(MacModelCatalog.LaunchSelection(
            agentId: selectedAgent,
            modelValue: selectedModelValue,
            modelName: selectedModelName,
            effortValue: selectedEffort,
            modeValue: selectedMode,
            canonicalWorkspace: selectedCanonicalWorkspace
        ))
    }

    private func pickMacFolderWithPanel() {
        showWorkspacePopover = false
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "选择工作目录")
        panel.directoryURL = URL(fileURLWithPath: MacWorkspaceMapper.macHome + "/workspace")
        if panel.runModal() == .OK, let url = panel.url {
            let ws = MacWorkspaceMapper.canonicalize(url.path, agent: nil, model: model)
            selectedCanonicalWorkspace = ws.canonicalPath
            persistDraftPreferences()
        }
    }

    private func takePasted(_ p: PastedAttachment) {
        switch p {
        case .files(let urls): addFiles(PendingFile.load(.success(urls)))
        case .image(let data):
            if imageInput, let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            else if let png = ImageTools.png(data) { files.append(PendingFile(name: "pasted-image.png", data: png)) }
        }
    }

    private func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        files += r.files
        if !r.tooLarge.isEmpty { launchError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))") }
        else if !r.unreadable.isEmpty { launchError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))") }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            }
            pickerItems = []
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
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
                        withAnimation(Motion.quick) { images.append(jpeg) }
                    } else {
                        withAnimation(Motion.quick) { addFiles(PendingFile.load(.success([url]))) }
                    }
                }
            }
        }
        return true
    }

    // MARK: - Guided Setup (Not Configured Yet)

    private var onboardingCanvas: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                MacAgentOrb(agent: "agy", size: 58, pulsing: false)
                Text("Welcome to Leash")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text("连接你的电脑，在一个原生极速桌面端统一调度所有 AI 编程 Agent。")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }

            if let detected = clipboardPairURL {
                HStack(spacing: 12) {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Theme.success)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("检测到剪贴板中有配对链接")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(verbatim: detected.host ?? "立即可连接")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("一键连接") {
                        if model.pair(with: detected) {
                            clipboardPairURL = nil
                            MacToastCenter.shared.show(String(localized: "已连接到 Bridge"), systemImage: "checkmark.circle.fill", tint: Theme.success)
                        }
                    }
                    .buttonStyle(.glassProminent)
                }
                .padding(14)
                .background(Theme.success.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.success.opacity(0.32)) }
            }

            VStack(spacing: 12) {
                onboardingStep("1", "在终端生成配对链接", "在运行 Agent 的电脑终端里执行：") {
                    HStack {
                        Text(verbatim: Self.pairCommand)
                            .font(.system(size: 13, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            Platform.copy(Self.pairCommand)
                            copiedCommand = true
                            MacToastCenter.shared.show(String(localized: "已复制命令"), systemImage: "doc.on.doc")
                            Task { try? await Task.sleep(for: .seconds(1.5)); copiedCommand = false }
                        } label: {
                            Label(copiedCommand ? "已复制" : "复制", systemImage: copiedCommand ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                onboardingStep("2", "粘贴配对链接", "复制终端输出的 leash:// 链接并点击下方按钮：") {
                    HStack(spacing: 10) {
                        Button { pastePairingLink() } label: {
                            Label("粘贴配对链接", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.glassProminent)
                        Button(showManual ? "收起手动填写" : "手动填写地址…") {
                            withAnimation(Motion.disclose) { showManual.toggle() }
                        }
                        .buttonStyle(.glass)
                    }
                }
            }

            if let pairError { MacSheetBanner.error(pairError) }

            if showManual {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("Host / IP", text: $host).textFieldStyle(.roundedBorder)
                        TextField("Port", text: $port).textFieldStyle(.roundedBorder).frame(width: 84)
                    }
                    SecureField("Bridge Token", text: $token).textFieldStyle(.roundedBorder)
                    HStack {
                        Spacer()
                        Button("连接") {
                            model.host = host.trimmingCharacters(in: .whitespaces)
                            model.port = Int(port) ?? 8787
                            model.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
                            if model.macName.isEmpty { model.macName = model.host }
                            model.reconfigure()
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(14)
                .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.macHairline) }
            }
        }
    }

    private func onboardingStep<Content: View>(_ n: String, _ title: String, _ sub: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text(verbatim: n)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Theme.accent, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.system(size: 13.5, weight: .semibold))
                    Text(verbatim: sub).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
            }
            content().padding(.leading, 32)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Theme.macHairline) }
    }

    private func checkClipboardForPairLink() {
        guard !model.isConfigured else { clipboardPairURL = nil; return }
        if let raw = Platform.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: raw), url.scheme == "leash", url.host == "pair" {
            clipboardPairURL = url
        } else {
            clipboardPairURL = nil
        }
    }

    private func pastePairingLink() {
        guard let s = Platform.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: s), model.pair(with: url) else {
            pairError = String(localized: "剪贴板里还没有 leash:// 配对链接，请先在终端运行 leash pair。")
            return
        }
        pairError = nil
        MacToastCenter.shared.show(String(localized: "配对成功"), systemImage: "checkmark.circle.fill", tint: Theme.success)
    }
}

// MARK: - Aggregated 3-Agent Model & Effort Popover

private struct MacAggregatedModelPopover: View {
    @Environment(AppModel.self) private var model
    @Binding var selectedAgent: String
    @Binding var selectedModelValue: String
    @Binding var selectedModelName: String
    @Binding var selectedEffort: String?
    let onPicked: () -> Void

    private var catalog: MacModelCatalog { .shared }
    private var agentOrder: [String] {
        if model.agents.isEmpty { return ["agy", "claude", "codex"] }
        return model.agents.map(\.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top effort strip for currently selected agent (if supported)
            let efforts = catalog.efforts(for: selectedAgent)
            if !efforts.isEmpty {
                HStack(spacing: 8) {
                    Text("思考深度")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(efforts) { e in
                            let on = (selectedEffort ?? efforts.first?.value) == e.value
                            Button {
                                withAnimation(Motion.quick) { selectedEffort = e.value }
                            } label: {
                                Text(verbatim: EffortNames.name(e.value, fallback: e.name))
                                    .font(.system(size: 11, weight: on ? .semibold : .medium))
                                    .foregroundStyle(on ? .white : Theme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(on ? AgentAura.color(for: selectedAgent) : Theme.macSunkenBg, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider().overlay(Theme.hairline)
            }

            // Aggregated models grouped by Agent (Antigravity / Claude Code / Codex)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(agentOrder, id: \.self) { agentId in
                        let info = model.agent(agentId)
                        let ready = model.isReady(agentId)
                        let aura = AgentAura.color(for: agentId)
                        let models = catalog.models(for: agentId, orchestratorEnabled: info?.orchestrator)
                        let tightQuota = model.quotas[agentId]?.mostConstrained?.minFraction

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 7) {
                                AgentIcon(agent: agentId, size: 14)
                                Text(verbatim: model.agentLabel(agentId))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                Circle()
                                    .fill(ready ? Theme.success : Theme.textTertiary.opacity(0.45))
                                    .frame(width: 6, height: 6)
                                Spacer()
                                if let f = tightQuota {
                                    Text(verbatim: "\(Int((f * 100).rounded()))%")
                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(f < 0.4 ? quotaTint(f) : Theme.textTertiary)
                                }
                                if let orch = info?.orchestrator {
                                    Toggle("Orchestrator", isOn: Binding(
                                        get: { orch },
                                        set: { model.setOrchestrator($0, agent: agentId) }
                                    ))
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 4)

                            ForEach(models) { choice in
                                let picked = selectedAgent == agentId && selectedModelValue == choice.value
                                let prov: Provider = agentId == "claude" ? .anthropic : (agentId == "codex" ? .openai : Provider.of(choice.value))
                                Button {
                                    selectedAgent = agentId
                                    selectedModelValue = choice.value
                                    selectedModelName = choice.name
                                    let nextEfforts = catalog.efforts(for: agentId)
                                    if let cur = selectedEffort, !nextEfforts.contains(where: { $0.value == cur }) {
                                        selectedEffort = catalog.profiles[agentId]?.defaultEffort ?? nextEfforts.first?.value
                                    }
                                    onPicked()
                                } label: {
                                    HStack(spacing: 8) {
                                        ProviderIcon(provider: prov, size: 14)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(verbatim: ModelEffortPopover.conciseModelName(choice.name))
                                                .font(.system(size: 12.5, weight: picked ? .semibold : .medium))
                                                .foregroundStyle(ready ? Theme.textPrimary : Theme.textTertiary)
                                                .lineLimit(1)
                                            if let desc = choice.description, !desc.isEmpty {
                                                Text(verbatim: desc)
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(Theme.textTertiary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        if picked {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(aura)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(picked ? aura.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .macHover(cornerRadius: 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .opacity(ready ? 1 : 0.55)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(height: 370)
        }
        .frame(width: 340)
    }
}

// MARK: - Unified Workspace Picker Popover (with transparent Claude Code container mapping)

private struct MacWorkspacePopover: View {
    @Environment(AppModel.self) private var model
    let selectedAgent: String
    @Binding var selectedCanonical: String
    let onChooseMacFolder: () -> Void
    let onBrowseRemote: () -> Void
    let onPicked: () -> Void

    @State private var search = ""

    private var isCC: Bool { MacWorkspaceMapper.isContainerizedCC(selectedAgent, in: model) }

    private var workspaces: [MacWorkspaceMapper.CanonicalWorkspace] {
        var list = MacWorkspaceMapper.unifiedRecentWorkspaces(in: model)
        if !list.contains(where: \.isGeneral) {
            list.append(MacWorkspaceMapper.CanonicalWorkspace(canonicalPath: "~", title: String(localized: "General"), isGeneral: true))
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.canonicalPath.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                TextField("搜索项目目录…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().overlay(Theme.hairline)

            if isCC {
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AgentAura.color(for: "claude"))
                    Text("Claude Code 自动映射：~/workspace → /config/workspace")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AgentAura.color(for: "claude").opacity(0.08))
                Divider().overlay(Theme.hairline)
            }

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(workspaces) { ws in
                        let picked = ws.canonicalPath == selectedCanonical
                        let resolution = MacWorkspaceMapper.resolve(ws.canonicalPath, for: selectedAgent, in: model)
                        let unmounted: Bool = { if case .unmountedInCC = resolution { return true }; return false }()
                        let containerNote: String? = { if case .mapped(_, let c) = resolution { return c }; return nil }()

                        Button {
                            selectedCanonical = ws.canonicalPath
                            onPicked()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: ws.isGeneral ? "tray.fill" : "folder.fill")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(unmounted ? Theme.attention : (picked ? Theme.accent : Theme.textSecondary))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: ws.title)
                                        .font(.system(size: 12.5, weight: picked ? .semibold : .medium))
                                        .foregroundStyle(unmounted ? Theme.textSecondary : Theme.textPrimary)
                                        .lineLimit(1)
                                    if let containerNote {
                                        Text(verbatim: "\(ws.canonicalPath) → \(containerNote)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(Theme.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    } else if unmounted {
                                        Text("CC 容器未挂载此目录")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Theme.attention)
                                    } else {
                                        Text(verbatim: ws.canonicalPath)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Theme.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 4)
                                if picked {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(picked ? Theme.macSelectedBg : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .macHover(cornerRadius: 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            .frame(height: 250)

            Divider().overlay(Theme.hairline)

            HStack(spacing: 8) {
                Button(action: onChooseMacFolder) {
                    Label("本机选择…", systemImage: "folder.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(action: onBrowseRemote) {
                    Label("浏览主机…", systemImage: "server.rack")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.isReady(selectedAgent))
            }
            .padding(10)
        }
        .frame(width: 340)
    }
}
