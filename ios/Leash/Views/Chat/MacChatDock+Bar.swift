#if os(macOS)
import PhotosUI
import SwiftUI

extension MacChatDock {
    /// The bar beside a project's pane when it gets tight: the quota and the context are only their marks, with the
    /// numbers in their tooltips.
    var macBarIsCompact: Bool { detailWidth < 620 }
    /// Narrower still, the permission mode is its symbol too; the model's name takes what is left.
    var macBarIsTight: Bool { detailWidth < 500 }

    var macComposerBar: some View {
        MacComposerBarLayout {
            macLeadingButton
            macShellToggleButton
            if !store.commands.isEmpty && !isShell && !isBtw { macSlashButton }
        } model: {
            if store.modelOption != nil || store.effortOption != nil { macModelEffortButton }
        } mode: {
            macModeMenu
        } trailing: {
            macQuotaButton
            macContextIndicator
            ProjectComposerFreshButton(sessionId: store.sessionId)
            if !isShell && !isBtw {
                MacVoiceButton(
                    ownerID: "chat.\(store.sessionId)",
                    draft: composer.buffer.binding,
                    enabled: composerEnabled,
                    onFocus: { composer.requestFocus() }
                )
            }
            actionButton
        }
    }

    /// Explicit 1-click Shell mode toggle so users never have to guess `!` syntax.
    var macShellToggleButton: some View {
        Button {
            withAnimation(Motion.quick) {
                var text = composer.draft
                if isShell {
                    if !text.isEmpty { text.removeFirst() }
                } else {
                    text = "!" + text
                }
                composer.draft = text
                composer.requestFocus()
            }
        } label: {
            Image(systemName: "terminal")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isShell ? Theme.shell : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(isShell ? Theme.shell.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!composerEnabled)
        .help(Text(isShell ? "Exit shell mode" : "Run a shell command (!)"))
    }

    /// Explicit 1-click `/` command palette trigger.
    var macSlashButton: some View {
        Button {
            withAnimation(Motion.quick) {
                if !summary.startsWithSlash { composer.draft = "/" + composer.draft }
                composer.requestFocus()
            }
        } label: {
            Image(systemName: "command")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(summary.startsWithSlash ? Theme.accent : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(summary.startsWithSlash ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!composerEnabled)
        .help(Text("Slash commands (/)"))
    }

    func macBarIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 28, height: 28)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
    }

    /// "+" menu (photos, files, side question); in shell or side-question mode a button that leaves the mode.
    @ViewBuilder var macLeadingButton: some View {
        if isBtw {
            Button { composer.draft = String(composer.draft.dropFirst(4)).trimmingCharacters(in: .whitespaces) } label: {
                macBarIcon("bubble.left.and.bubble.right.fill", tint: Theme.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave side question")
        } else if isShell {
            Button {
                var text = composer.draft
                if !text.isEmpty { text.removeFirst() }
                composer.draft = text
            } label: {
                macBarIcon("terminal.fill", tint: Theme.shell)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave shell mode")
        } else {
            Menu {
                if imageInput {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                if model.asksSideQuestions(store.agent) {
                    Divider()
                    Button { composer.draft = "/btw " + composer.draft; composer.requestFocus() } label: { Label("Ask a side question", systemImage: "bubble.left.and.bubble.right") }
                }
                MacSecondOpinionMenu(store: store, embedded: embedded, onCustomize: { showSecondOpinion = true })
            } label: {
                macBarIcon("plus", tint: Theme.textSecondary)
            }
            .menuOrder(.fixed)
            .customLabelMenu()
            .disabled(!canWrite)
            .accessibilityLabel("Add")
            .popover(isPresented: $showSecondOpinion, arrowEdge: .top) {
                MacSecondOpinionPopover(store: store, onDismiss: { showSecondOpinion = false })
            }
        }
    }

    /// Model · effort as one flat control; "Default (recommended)" reads "Default".
    var macModelEffortButton: some View {
        let m = store.modelOption
        let e = store.effortOption
        return Button { showModelEffort = true } label: {
            HStack(spacing: 5) {
                if let m {
                    ProviderIcon(provider: store.agent == "claude" ? .anthropic : Provider.of(m.current.string), size: 14)
                    Text(verbatim: ModelEffortPopover.conciseModelName(m.currentName))
                        .foregroundStyle(Theme.textPrimary)
                } else if let e {
                    Image(systemName: effortIcon(e.current.string))
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.symbolEffect(.replace))
                }
                if let e {
                    if m != nil { Text(verbatim: "·").foregroundStyle(Theme.textTertiary).fixedSize() }
                    Text(verbatim: EffortNames.name(e.current.string ?? "", fallback: e.currentName))
                        .foregroundStyle(m == nil ? Theme.textPrimary : Theme.textSecondary)
                        .fixedSize()
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .font(Theme.MacFont.composerControl)
            .lineLimit(1)
            .padding(.horizontal, 8).frame(height: 28)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showModelEffort) {
            ModelEffortPopover(
                modelOption: store.modelOption,
                effortOption: store.effortOption,
                agent: store.agent,
                orchestratorEnabled: model.agent(store.agent)?.orchestrator,
                onToggleOrchestrator: { v in model.setOrchestrator(v, agent: store.agent) },
                onSelectModel: { v in
                    if let opt = store.modelOption { model.setConfig(store, option: opt, value: .string(v)) }
                },
                onSelectEffort: { v in
                    if let opt = store.effortOption { model.setConfig(store, option: opt, value: .string(v)) }
                }
            )
        }
    }

    /// The permission mode: neutral normally, tinted in Plan, in the Turbo colour with a hairline when it approves all.
    @ViewBuilder var macModeMenu: some View {
        let modeChoices: [ConfigChoice] = store.modeOption?.choices ?? store.modes.map { ConfigChoice(value: $0.id, name: $0.name, description: nil, group: nil) }
        let agent = store.agent
        let turbo = model.hasTurbo(agent)
        let current = store.autoApprove && turbo ? "turbo" : (store.modeOption?.current.string ?? store.currentMode ?? "default")
        let approveAll = ModeNames.approvesAll(current)
        let ink: Color = approveAll ? Theme.turbo : (current == "plan" ? Theme.running : Theme.textSecondary)
        let fill: Color = approveAll ? Theme.turbo.opacity(0.12) : (current == "plan" ? Theme.running.opacity(0.10) : Color.clear)
        let text: String = ModeNames.name(current, agent: agent, fallback: modeChoices.first { $0.value == current }?.name ?? String(localized: "Mode"))
        if !modeChoices.isEmpty {
            Menu {
                Picker("Mode", selection: Binding(get: { current }, set: { onPickMode($0) })) {
                    ForEach(modeChoices) { c in Label(ModeNames.name(c.value, agent: agent, fallback: c.name), systemImage: modeIcon(c.value)).tag(c.value) }
                    if turbo { Label("Turbo · approve all", systemImage: "bolt.fill").tag("turbo") }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: modeIcon(current)).font(.system(size: 12, weight: .semibold))
                    if !macBarIsTight { Text(verbatim: text).lineLimit(1) }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
                }
                .lineLimit(1)
                .font(Theme.MacFont.composerControl)
                .foregroundStyle(ink)
                .padding(.horizontal, 8).frame(height: 28)
                .background(fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    if approveAll {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.turbo.opacity(0.35), lineWidth: 0.75)
                    }
                }
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .customLabelMenu()
            .help(Text(verbatim: text))
            .accessibilityLabel(Text("Mode"))
            .accessibilityValue(Text(verbatim: text))
        }
    }

    @ViewBuilder var macQuotaButton: some View {
        let limit = model.quotas[store.agent]?.limiting(forModel: store.modelOption?.current.string, agent: store.agent)
        let pool = limit?.pool
        let words = (limit?.bucket).flatMap { b in b.fraction.map { "\(b.shortLabel) \(Int(($0 * 100).rounded()))%" } }
        if model.isConnected {
            Button { onShowQuota() } label: {
                HStack(spacing: 5) {
                    if let b = limit?.bucket, let f = b.fraction {
                        RingGauge(fraction: f, size: 12, lineWidth: 1.8, tint: f < 0.4 ? quotaTint(f) : Theme.accent)
                        if !macBarIsCompact, let words {
                            Text(verbatim: words).foregroundStyle(f < 0.4 ? quotaTint(f) : Theme.textSecondary)
                        }
                    } else {
                        RingGauge(fraction: nil, size: 12, lineWidth: 1.8)
                        if !macBarIsCompact { Text("Quota").foregroundStyle(Theme.textSecondary) }
                    }
                }
                .font(.system(size: 11.5).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7).frame(height: 28)
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(words.map { Text(verbatim: $0) } ?? Text("Quota"))
            .accessibilityValue(Text(verbatim: words ?? ""))
            .accessibilityLabel(pool.map { p in Text("\(p.label) quota") } ?? Text("Quota"))
        }
    }

    @ViewBuilder var macContextIndicator: some View {
        if let u = store.usage, u.size > 0 {
            MacContextIndicator(used: u.used, size: u.size, compact: macBarIsCompact)
        }
    }

    // MARK: Banners

    func composerErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { store.composerError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .padding(12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(-12)
            .accessibilityLabel("Dismiss")
        }
        .font(Theme.MacFont.composerStatus)
        .padding(.leading, 8).padding(.trailing, 4).padding(.top, 4)
    }

    var btwStatus: some View {
        HStack(spacing: 6) {
            Image(systemName: sideQuestionsFull ? "hourglass" : "bubble.left.and.bubble.right")
            if sideQuestionsFull { Text("Close a side question to ask another") } else { Text("Side question · not added to the conversation") }
        }
        .font(Theme.MacFont.composerStatus)
        .foregroundStyle(sideQuestionsFull ? Theme.textSecondary : Theme.accent)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    @ViewBuilder var shellStatus: some View {
        HStack(spacing: 6) {
            if store.shellRunning {
                ActivitySpinner(size: 12, color: Theme.shell)
                Text("Running…")
            } else if store.running {
                Image(systemName: "hourglass")
                Text("Shell commands run when the agent finishes")
            } else {
                Image(systemName: "terminal")
                Text("Shell · \(store.cwd.map { model.shortPath($0, agent: store.agent) } ?? "~")")
            }
        }
        .font(Theme.MacFont.composerStatus)
        .foregroundStyle(store.running ? Theme.textSecondary : Theme.shell)
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    func commandStatus(_ c: AgentCommand) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "slash.circle")
            Text(verbatim: "/" + c.name + " · " + (c.hint ?? ""))
        }
        .font(Theme.MacFont.composerStatus)
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }
}

/// The Mac composer's control row: leading icon buttons, model/effort, permission mode, flexible gap, and fixed-size
/// trailing status/action controls. `layoutPriority(1)` on model/mode and `.fixedSize()` on the trailing cluster
/// prevent the outer `HStack` from proposing `R / N` to the trailing cluster and squeezing the context share while
/// `Spacer` still has room to give.
struct MacComposerBarLayout<Leading: View, Model: View, Mode: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let model: Model
    @ViewBuilder let mode: Mode
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 4) {
            leading
            model.layoutPriority(2)
            mode.layoutPriority(1)
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                trailing
            }
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 36)
        .padding(.bottom, 7)
    }
}

/// Context-window usage badge in the Mac composer bar: glyph plus single-line percentage when not compact.
struct MacContextIndicator: View {
    let used: Int
    let size: Int
    let compact: Bool

    var body: some View {
        let f = Double(used) / Double(size)
        let pct = Int((f * 100).rounded())
        Menu {
            Text("Context: \(compactNumber(used)) of \(compactNumber(size)) tokens")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "text.alignleft").font(.system(size: 11))
                if !compact {
                    Text(verbatim: "\(pct)%")
                        .font(.system(size: 11.5).monospacedDigit())
                }
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(f > 0.8 ? Theme.attention : Theme.textSecondary)
            .padding(.horizontal, 6).frame(height: 28)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
        }
        .customLabelMenu()
        .fixedSize()
        .help(Text("Context: \(compactNumber(used)) of \(compactNumber(size)) tokens"))
        .accessibilityLabel("Context \(compactNumber(used)) of \(compactNumber(size)) tokens")
    }
}
#endif
