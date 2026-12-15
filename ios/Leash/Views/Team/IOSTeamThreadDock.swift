#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Isolated composer & handover state for `IOSTeamThreadView` so typing and 60Hz voice meters never re-render the timeline.
@Observable
@MainActor
final class IOSTeamComposerState {
    var draft = ""
    var handOverTarget: String?
    var handOverFolder = ""
    var handOverNeedsFolder = false
    var handOverBusy = false
    var handOverError: String?
    var images: [IOSDraftImage] = []
    var files: [PendingFile] = []
    var uploading = false
    var uploaded: [String: JSON] = [:]
    var composerError: String?
    var focusTick = 0
}

struct IOSTeamThreadDock: View {
    @Environment(AppModel.self) var model
    let thread: TeamThread
    let board: TeamBoard
    let voiceOwner: String
    let composer: IOSTeamComposerState
    @Binding var actionError: String?
    let onOpenSessionMode: (String, String) -> Void
    let onReopen: () -> Void
    let onSent: () -> Void

    @FocusState var composerFocused: Bool
    @Namespace var glassNS
    @State var browsingFolder = false
    @State var pickerItems: [PhotosPickerItem] = []
    @State var showPhotoPicker = false
    @State var showFileImporter = false
    @State var showVoiceKeyAlert = false
    @State var showVoiceSettings = false
    var team: TeamModel { .shared }

    var draftBinding: Binding<String> {
        Binding(get: { composer.draft }, set: { composer.draft = $0 })
    }

    var folderBinding: Binding<String> {
        Binding(get: { composer.handOverFolder }, set: { composer.handOverFolder = $0 })
    }


    init(
        thread: TeamThread,
        board: TeamBoard,
        voiceOwner: String,
        composer: IOSTeamComposerState,
        actionError: Binding<String?>,
        onOpenSessionMode: @escaping (String, String) -> Void,
        onReopen: @escaping () -> Void,
        onSent: @escaping () -> Void
    ) {
        self.thread = thread
        self.board = board
        self.voiceOwner = voiceOwner
        self.composer = composer
        self._actionError = actionError
        self.onOpenSessionMode = onOpenSessionMode
        self.onReopen = onReopen
        self.onSent = onSent
    }

    var body: some View {
        let t = thread
        let b = board
        let prompts = b.prompts.filter { $0.thread == t.id }
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                if t.approval != nil {
                    IOSTeamApprovalCard(thread: t, board: b, docked: true)
                        .glassEffectID("approval", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                ForEach(prompts) { p in
                    IOSTeamPromptCard(prompt: p, board: b, open: {
                        if let sid = p.sessionId { onOpenSessionMode(p.agent, sid) }
                    }, docked: true)
                    .glassEffectID("prompt." + p.id, in: glassNS)
                    .glassEffectTransition(.materialize)
                    .transition(Motion.tray)
                }
                if let actionError {
                    actionErrorTray(actionError)
                        .glassEffectID("action-error", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if t.merged {
                    mergedBar(t)
                        .glassEffectID("merged", in: glassNS)
                } else {
                    if let to = composer.handOverTarget, let target = b.member(to) {
                        handOverTray(t, b, target: target)
                            .glassEffectID("handover", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    slab(t, b)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .animation(Motion.layout, value: prompts.count)
        .animation(Motion.layout, value: t.approval)
        .animation(Motion.layout, value: composer.handOverTarget)
        .animation(Motion.layout, value: t.merged)
        .animation(Motion.layout, value: actionError)
        .onChange(of: composer.focusTick) { _, _ in composerFocused = true }
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
        .sheet(isPresented: $browsingFolder) {
            NavigationStack {
                FolderBrowser(path: nil, agent: composer.handOverTarget ?? "", pick: { composer.handOverFolder = $0; browsingFolder = false },
                              actionTitle: "Use This Folder", actionIcon: "checkmark.circle.fill")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { browsingFolder = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("需要 Google AI Studio API Key", isPresented: $showVoiceKeyAlert) {
            Button("前往设置") { showVoiceSettings = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("在设置中填写 Google AI Studio API Key 即可使用实时语音转写。")
        }
        .sheet(isPresented: $showVoiceSettings) {
            IOSVoiceSettingsSheet()
        }
    }

    func actionErrorTray(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).font(.footnote).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { actionError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .iosTeamHitArea()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .iosTeamDockedTray(border: Theme.danger.opacity(0.4))
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }

    func mergedBar(_ t: TeamThread) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Text("Marked as done").font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 4)
            Button("Reopen", action: onReopen)
                .buttonStyle(.glassProminent)
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .frame(minHeight: 56)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
    }

    func handOverTray(_ t: TeamThread, _ b: TeamBoard, target: TeamMember) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let holder = t.holder {
                    AgentIcon(agent: holder, size: 16)
                    Text(verbatim: b.name(holder)).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                }
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button { switchTarget(m) } label: { Text(verbatim: handOverOption(m, t, b)) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        AgentIcon(agent: target.id, size: 16)
                        Text(verbatim: target.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(Theme.accent.opacity(0.14), in: .capsule)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .padding(.vertical, -6)
                Spacer(minLength: 4)
                Button { cancelHandOverMode() } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .iosTeamHitArea()
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(Text("Cancel the hand-over"))
            }
            Group {
                if let holder = t.holder {
                    Text("\(b.name(holder)) writes a handoff note first, pauses its conversation, and passes the baton to \(target.name).")
                } else {
                    Text("Assigns this thread directly to \(target.name).")
                }
            }
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if composer.handOverNeedsFolder {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("Folder", text: folderBinding, prompt: Text("Folder on \(target.name)’s computer"))
                            .font(.footnote.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
                            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                        Button("Browse…") { browsingFolder = true }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.glass)
                            .disabled(!model.isConnected || team.isSample)
                    }
                    Text("\(target.name) works on another computer. Name the project folder there once; Leash remembers it.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(Motion.reveal)
            }
            if let err = composer.handOverError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.danger)
                    .transition(Motion.reveal)
            }
        }
        .padding(14)
        .iosTeamDockedTray(tint: Theme.accent.opacity(0.08), border: Theme.accent.opacity(0.35))
        .animation(Motion.layout, value: composer.handOverNeedsFolder)
        .animation(Motion.layout, value: composer.handOverError)
    }

    func handOverOption(_ m: TeamMember, _ t: TeamThread, _ b: TeamBoard) -> String {
        var tags: [String] = []
        if t.usual == m.id { tags.append(String(localized: "usual")) }
        tags.append(IOSTeamPresence.word(b.presence(of: m.id)))
        return "\(m.name) · " + tags.joined(separator: " · ")
    }

    func targetID(_ t: TeamThread, _ b: TeamBoard) -> String {
        composer.handOverTarget ?? t.holder ?? t.usual ?? b.members.first?.id ?? ""
    }

    func composerEnabled(_ t: TeamThread) -> Bool { !t.merged && t.handoff == nil }
    func takesImages(_ target: String) -> Bool { model.agent(target)?.imageInput ?? model.imageInput }
    var hasAttachments: Bool { !composer.images.isEmpty || !composer.files.isEmpty }

    func slab(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let isHandOver = composer.handOverTarget != nil
        let target = targetID(t, b)
        let name = b.name(target)
        let enabled = composerEnabled(t)
        let voiceActive = IOSVoiceInput.shared.isRecording(for: voiceOwner)
        let voiceCapturing = IOSVoiceInput.shared.isActivelyCapturing(for: voiceOwner)
        let slabTint: Color = isHandOver ? Theme.accent.opacity(0.12) : (voiceCapturing ? Theme.danger.opacity(0.08) : .clear)
        return VStack(alignment: .leading, spacing: 8) {
            if let e = composer.composerError { composerErrorLine(e).transition(Motion.reveal) }
            if voiceCapturing {
                IOSVoiceStatusBar(
                    ownerID: voiceOwner,
                    draft: draftBinding,
                    tint: Theme.agentTint(for: target),
                    onError: { composer.composerError = $0 }
                )
                .transition(Motion.reveal)
            }
            if hasAttachments { attachmentStrip.transition(Motion.reveal) }
            HStack(alignment: .bottom, spacing: 8) {
                leadingButton(t, b, target: target, isHandOver: isHandOver)
                ZStack(alignment: .topLeading) {
                    TextField("Message", text: draftBinding,
                              prompt: isHandOver ? Text("Instruction for \(name) (optional)") : Text("Message \(name)"),
                              axis: .vertical)
                        .lineLimit(1...8)
                        .font(.body)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(minHeight: 34)
                        .focused($composerFocused)
                        .disabled(!enabled)
                        .opacity(voiceActive ? 0 : 1)
                        .allowsHitTesting(!voiceActive)
                    if voiceActive {
                        IOSVoiceInPlaceField(
                            ownerID: voiceOwner,
                            font: .body,
                            tint: Theme.agentTint(for: target),
                            onTapToEdit: { composerFocused = true }
                        )
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                IOSVoiceButton(
                    ownerID: voiceOwner,
                    draft: draftBinding,
                    enabled: enabled,
                    onStartCapture: {
                        composerFocused = false
                        composer.composerError = nil
                    },
                    onError: { composer.composerError = $0 },
                    onMissingApiKey: { showVoiceKeyAlert = true }
                )
                submitButton(t, b, target: target, isHandOver: isHandOver)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(minHeight: 48)
        .glassEffect(.regular.tint(slabTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("thread-slab", in: glassNS)
        .opacity(enabled ? 1 : 0.5)
        .animation(Motion.quick, value: composer.composerError)
        .animation(Motion.quick, value: voiceCapturing)
        .animation(Motion.layout, value: composer.images.count + composer.files.count)
        .onChange(of: composer.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .onChange(of: composer.draft) { _, _ in if composer.composerError != nil && !composer.uploading { composer.composerError = nil } }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    func composerErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { composer.composerError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .padding(12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(-12)
            .accessibilityLabel("Dismiss")
        }
        .font(.caption.weight(.medium))
        .padding(.leading, 8).padding(.trailing, 4).padding(.top, 4)
    }

    var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(composer.images) { item in
                    if let ui = item.thumbnail {
                        Image(uiImage: ui).resizable().scaledToFill().frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    Haptics.impact(.light, intensity: 0.6)
                                    withAnimation(Motion.quick) { composer.images.removeAll { $0.id == item.id } }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                                        .iosTeamHitArea()
                                }
                                .offset(x: 4, y: -4)
                                .disabled(composer.uploading)
                                .accessibilityLabel("Remove photo")
                            }
                    }
                }
                ForEach(composer.files) { f in
                    ComposerFileChip(file: f, uploading: composer.uploading) {
                        Haptics.impact(.light, intensity: 0.6)
                        composer.files.removeAll { $0.id == f.id }
                        composer.composerError = nil
                    }
                }
            }
            .padding(.top, 4).padding(.horizontal, 2)
        }
    }
}

/// While the holder works, the timeline has no words from it yet: this card says for how long and what it is doing,
/// read from its conversation's live steps. Tapping it shows that conversation in place.
struct IOSTeamWorkingCard: View {
    let agent: String
    let name: String
    let sessionID: String?
    var openLive: () -> Void

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(IOSTeamLive.line)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt
        let tint = Theme.agentTint(for: agent)
        Button(action: openLive) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AgentIcon(agent: agent, size: 16)
                    Text("\(name) is working…").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).shimmer()
                    Spacer(minLength: 4)
                    if let started {
                        Text(started, style: .timer).font(Theme.monoSmall).monospacedDigit().foregroundStyle(Theme.textTertiary)
                    }
                }
                HStack(spacing: 6) {
                    if let live {
                        Text(verbatim: "❯").font(Theme.mono.weight(.bold)).foregroundStyle(tint)
                        Text(verbatim: live)
                            .font(Theme.mono)
                            .foregroundStyle(Theme.codeInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 4)
                    if sessionID != nil {
                        HStack(spacing: 2) {
                            Text("Live")
                            Image(systemName: "chevron.right")
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.codeBg, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                .animation(Motion.quick, value: live)
            }
            .padding(12)
            .iosTeamCard()
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(tint.opacity(0.3)).allowsHitTesting(false) }
        }
        .buttonStyle(.pressable(scale: 0.98))
        .disabled(sessionID == nil)
        .accessibilityHint(sessionID != nil ? Text("Watch \(name)’s live conversation here") : Text(verbatim: ""))
        .task(id: sessionID) { await IOSTeamLive.follow(sessionID, agent: agent, model: model, followed: $followed) }
        .onDisappear { IOSTeamLive.stop(model: model, followed: $followed) }
    }
}

#endif
