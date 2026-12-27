import AppKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension MacWelcomeView {
    // MARK: - Instant 3-Agent Liquid Glass Composer Card

    var homeComposerCard: some View {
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
                MacComposerTextView(
                    buffer: draftBuffer,
                    placeholder: homePlaceholder,
                    accessibilityLabel: homePlaceholder,
                    font: Theme.MacFont.composerNSFont,
                    lineSpacing: 4,
                    maxLines: 8,
                    isEnabled: !launching,
                    acceptsAttachmentPaste: true,
                    onSubmit: { launchAndSend() },
                    onPasteAttachment: { takePasted($0) }
                )
                .opacity(voiceActive ? 0 : 1)
                .allowsHitTesting(!voiceActive)

                if voiceActive {
                    MacVoiceInPlaceField(
                        ownerID: Self.voiceOwnerID,
                        font: Theme.MacFont.composer,
                        tint: aura,
                        initialHeight: 22,
                        onTapToEdit: { draftBuffer.requestFocus() }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture { draftBuffer.requestFocus() }
            }

            // Bottom integrated control bar (responsive for portrait widths)
            HStack(spacing: 4) {
                // Attach (+)
                Menu {
                    if imageInput {
                        Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                    }
                    Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                    if model.agents.filter(\.isReady).count >= 2 {
                        Divider()
                        Button {
                            navigation.parallelRacePrompt = draftBuffer.text
                            navigation.parallelRaceWorkspace = selectedCanonicalWorkspace
                            navigation.showParallelRace = true
                        } label: {
                            Label("Parallel Multi-Agent Race…", systemImage: "flag.2.crossed")
                        }
                    }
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
                    draft: draftBuffer.binding,
                    enabled: !launching,
                    onFocus: { draftBuffer.requestFocus() }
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
            } else if draftBuffer.isFocused {
                shape.strokeBorder(aura.opacity(0.55), lineWidth: 1.4).allowsHitTesting(false)
            }
        }
        .macGlassShadow(
            cornerRadius: Theme.Radius.composer,
            color: draftBuffer.isFocused ? aura.opacity(0.12) : .black.opacity(0.06),
            radius: draftBuffer.isFocused ? 18 : 12,
            y: 5
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { handleDrop($0) }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0, agent: selectedAgent, model: model)) }
        .animation(Motion.quick, value: selectedAgent)
        .animation(Motion.quick, value: draftBuffer.isFocused)
        .animation(Motion.quick, value: isDropTargeted)
    }

    var isCCUnmounted: Bool {
        if case .unmountedInCC = workspaceResolution { return true }
        return false
    }

    var selectedProvider: Provider {
        if selectedAgent == "claude" { return .anthropic }
        if selectedAgent == "codex" { return .openai }
        return Provider.of(selectedModelValue.isEmpty ? nil : selectedModelValue)
    }

    var conciseSelectedModel: String {
        if !selectedModelName.isEmpty {
            return ModelEffortPopover.conciseModelName(selectedModelName)
        }
        return model.agentLabel(selectedAgent)
    }

    var homePlaceholder: String {
        String(localized: "Ask \(conciseSelectedModel)… (↩ send, ⇧↩ newline, ⌘⇧M voice)")
    }

    @ViewBuilder var homeModeMenu: some View {
        let modes = catalog.modes(for: selectedAgent, hasTurbo: model.hasTurbo(selectedAgent))
        if !modes.isEmpty {
            let current = selectedMode ?? modes.first?.value ?? "default"
            let approveAll = ModeNames.approvesAll(current)
            let labelText = ModeNames.name(current, agent: selectedAgent, fallback: modes.first { $0.value == current }?.name ?? String(localized: "Mode"))
            Menu {
                Picker("Mode", selection: Binding(
                    get: { current },
                    set: { v in selectedMode = v; persistDraftPreferences() }
                )) {
                    ForEach(modes) { m in
                        Text(ModeNames.name(m.value, agent: selectedAgent, fallback: m.name)).tag(m.value)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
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

    var quickStarterRow: some View {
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
                            draftBuffer.text = item.prompt
                            draftBuffer.requestFocus()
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
}
