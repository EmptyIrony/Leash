import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

extension TeamThreadView {
    // MARK: - Composer & Inline Hand-Over Bar

    /// The hand-over you are setting up, docked above the composer as a glass tray: who gets it, what happens, and
    /// the folder on the other computer when the bridge needs one.
    func inlineHandOverBanner(_ t: TeamThread, _ b: TeamBoard, target: TeamMember) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if let holder = t.holder {
                    AgentIcon(agent: holder, size: 15)
                    Text(verbatim: b.name(holder)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent)
                }
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button {
                            handOverTarget = m.id
                            handOverNeedsFolder = false
                            handOverFolder = m.home ?? ""
                            handOverError = nil
                        } label: {
                            Text(verbatim: m.name)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        AgentIcon(agent: target.id, size: 15)
                        Text(verbatim: target.name).font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Theme.accent.opacity(0.14), in: .capsule)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Spacer(minLength: 4)
                Button { cancelHandOverMode() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .macHover(cornerRadius: 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Cancel the hand-over"))
                .accessibilityLabel(Text("Cancel the hand-over"))
            }

            Group {
                if let holder = t.holder {
                    Text("\(b.name(holder)) writes a handoff note first, pauses its conversation, and passes the baton to \(target.name).")
                } else {
                    Text("Assigns this thread directly to \(target.name).")
                }
            }
            .font(Theme.MacFont.trayDetail)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if handOverNeedsFolder {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Folder on \(target.name)’s computer", text: $handOverFolder)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                    Text("\(target.name) works on another computer. Name the project folder there once; Leash remembers it.")
                        .font(Theme.MacFont.trayDetail)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let err = handOverError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.danger)
            }
        }
        .padding(12)
        .macDockedCard(tint: Theme.accent.opacity(0.08), border: Theme.accent.opacity(0.35))
    }

    // MARK: - Composer card (the same two-zone desktop card as a conversation's)

    var composerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
    }

    /// One Liquid Glass card: an error line and the attachments on top, the field, and a control bar (+, Hand Over,
    /// who gets it, send / hand over).
    func composerCard(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let isHandOver = handOverTarget != nil
        let target = targetID(t, b)
        return VStack(alignment: .leading, spacing: 0) {
            composerBanners
            composerField(t, b, target: target, isHandOver: isHandOver)
            composerBar(t, b, target: target, isHandOver: isHandOver)
        }
        .glassEffect(.regular.tint(isHandOver ? Theme.accent.opacity(0.10) : .clear), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("thread-slab", in: glassNS)
        .overlay {
            if composerFocused {
                composerShape.strokeBorder(Theme.accent.opacity(0.55), lineWidth: 1.5).allowsHitTesting(false)
            }
        }
        .animation(Motion.quick, value: composerFocused)
        .animation(Motion.quick, value: composerError)
        .animation(Motion.layout, value: images.count + files.count)
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    var hasAttachments: Bool { !images.isEmpty || !files.isEmpty }

    @ViewBuilder var composerBanners: some View {
        if composerError != nil || hasAttachments {
            VStack(alignment: .leading, spacing: 6) {
                if let e = composerError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                        Text(verbatim: e).foregroundStyle(Theme.textPrimary).lineLimit(3)
                        Spacer(minLength: 4)
                        Button { composerError = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                                .frame(width: 20, height: 20).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Dismiss"))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10).padding(.top, 6)
                    .transition(Motion.reveal)
                }
                if hasAttachments { attachmentStrip }
            }
            .padding(.horizontal, 6).padding(.top, 6)
        }
    }

    var attachmentStrip: some View {
        MacAttachmentFlow {
            ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                if let img = PlatformImage(data: d) {
                    Image(platformImage: img).resizable().scaledToFill().frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
                        .overlay(alignment: .topTrailing) {
                            Button { images.remove(at: i) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 4, y: -4)
                            .disabled(uploading)
                            .accessibilityLabel("Remove photo")
                        }
                }
            }
            ForEach(files) { f in
                ComposerFileChip(file: f, uploading: uploading) {
                    files.removeAll { $0.id == f.id }
                    composerError = nil
                }
            }
        }
    }

    func composerField(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        let name = b.name(target)
        return TextField(
            "Message",
            text: $draft,
            prompt: isHandOver ? Text("Instruction for \(name) (optional)") : Text("Message \(name)"),
            axis: .vertical
        )
        .lineLimit(1...10)
        .font(Theme.MacFont.composer)
        .lineSpacing(4)
        .textFieldStyle(.plain)
        .focused($composerFocused)
        .disabled(!composerEnabled)
        // Return sends, Shift- or Option-Return starts a new line (composerKeys on the body). onSubmit, not a key
        // press: an input method uses Return to confirm what is being composed, and that must not send
        .onSubmit { submit(t, target: target, isHandOver: isHandOver); composerFocused = true }
        .onKeyPress(.return, phases: .down) { press in
            if press.modifiers.contains(.command) { submit(t, target: target, isHandOver: isHandOver); return .handled }
            return .ignored
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
        // a click in the card's margin around the text also puts the cursor in the field
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { if composerEnabled { composerFocused = true } }
        }
        .opacity(composerEnabled ? 1 : 0.5)
    }

    func composerBar(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderMissing = isHandOver && handOverNeedsFolder && handOverFolder.trimmingCharacters(in: .whitespaces).isEmpty
        let busy = handOverBusy || uploading
        let canSubmit = !target.isEmpty && t.handoff == nil && !busy && !folderMissing
            && (isHandOver || !trimmed.isEmpty || hasAttachments)

        return HStack(spacing: 4) {
            Menu {
                if targetTakesImages {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
            } label: {
                barIcon("plus")
            }
            .menuOrder(.fixed)
            .customLabelMenu()
            .disabled(!composerEnabled)
            .accessibilityLabel("Add")

            if !isHandOver {
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button { beginHandOver(to: m.id, thread: t, board: b) } label: {
                            if t.usual == m.id { Text("Hand over to \(m.name) (usual)") } else { Text("Hand over to \(m.name)") }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.swap").font(.system(size: 12, weight: .semibold))
                        Text("Hand Over")
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.textTertiary)
                    }
                    .font(Theme.MacFont.composerControl)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .macHover(cornerRadius: 7)
                    .contentShape(Rectangle())
                }
                .customLabelMenu()
                .disabled(t.handoff != nil)
                .help(Text("Hand over this thread to another agent"))
            }

            Spacer(minLength: 6)

            if !target.isEmpty {
                HStack(spacing: 5) {
                    AgentIcon(agent: target, size: 13)
                    Text(verbatim: b.name(target))
                }
                .font(Theme.MacFont.meta)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .help(Text("Who gets it"))
            }

            Button { submit(t, target: target, isHandOver: isHandOver) } label: {
                if isHandOver {
                    HStack(spacing: 4) {
                        if busy { ProgressView().controlSize(.small).tint(.white) }
                        Text("Hand Over")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(canSubmit || busy ? Color.white : Theme.textTertiary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(canSubmit || busy ? Theme.accent : Theme.macHoverBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    ZStack {
                        if busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(canSubmit ? Color.white : Theme.textTertiary)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(canSubmit ? Theme.accent : Theme.macHoverBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .animation(Motion.quick, value: canSubmit)
            .accessibilityLabel(isHandOver ? Text("Hand Over") : Text("Send"))
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 36)
        .padding(.bottom, 7)
    }

    func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 28, height: 28)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
    }

    // MARK: - Attachments

    func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        files += r.files
        if !r.tooLarge.isEmpty { composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))") }
        else if !r.unreadable.isEmpty { composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))") }
    }

    /// ⌘V with files or a picture on the clipboard: a picture goes in as a photo when the agent receiving it takes
    /// images, otherwise as a PNG file.
    func takePasted(_ p: PastedAttachment) {
        switch p {
        case .files(let urls): addFiles(PendingFile.load(.success(urls)))
        case .image(let data):
            if targetTakesImages, let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            else if let png = ImageTools.png(data) { files.append(PendingFile(name: "pasted-image.png", data: png)) }
        }
    }

    func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            }
            pickerItems = []
        }
    }

    func beginHandOver(to agent: String, thread t: TeamThread, board b: TeamBoard) {
        withAnimation(Motion.layout) {
            mode = .timeline
            handOverTarget = agent
            handOverNeedsFolder = false
            handOverError = nil
            handOverFolder = b.member(agent)?.home ?? ""
            if draft.isEmpty, let ask = t.ask { draft = ask }
        }
    }

    func cancelHandOverMode() {
        withAnimation(Motion.layout) {
            handOverTarget = nil
            handOverNeedsFolder = false
            handOverError = nil
        }
    }

    /// Sends what is in the composer: to the holder, or (a hand-over, or someone else picked) with the hand-over.
    /// Picked files are stored on the receiving agent's computer first; the composer keeps everything, and says why,
    /// if that or the bridge fails.
    func submit(_ t: TeamThread, target: String, isHandOver: Bool) {
        guard !target.isEmpty, t.handoff == nil, !handOverBusy, !uploading else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = images
        let picked = files
        let handing = isHandOver || target != t.holder
        guard handing || !text.isEmpty || !imgs.isEmpty || !picked.isEmpty else { return }
        let takesImages = model.agent(target)?.imageInput ?? model.imageInput
        let sendImgs: [Data]
        var toUpload = picked
        if takesImages {
            sendImgs = imgs
        } else {
            sendImgs = []
            for (idx, d) in imgs.enumerated() {
                if let png = ImageTools.png(d) {
                    toUpload.append(PendingFile(name: imgs.count == 1 ? "image.png" : "image-\(idx + 1).png", data: png))
                }
            }
        }
        let folder = handing && handOverNeedsFolder ? handOverFolder.trimmingCharacters(in: .whitespaces) : nil
        if handing { handOverBusy = true; handOverError = nil }
        uploading = !toUpload.isEmpty
        composerError = nil
        Task {
            defer { handOverBusy = false; uploading = false }
            do {
                var links: [JSON] = []
                for f in toUpload { links.append(try await uploadLink(f, agent: target, thread: t)) }
                if handing {
                    try await team.handOver(t.id, to: target, question: text, folder: folder, images: sendImgs, attachments: links)
                    cancelHandOverMode()
                } else {
                    try await team.send(text, images: sendImgs, attachments: links, in: t.id)
                    timelinePinned = true
                }
                withAnimation(Motion.layout) {
                    if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                    if images == imgs { images = [] }
                    files.removeAll { f in picked.contains { $0.id == f.id } }
                }
                uploaded = [:]
            } catch let e as BridgeError where handing && e.code == BridgeError.needsFolder {
                withAnimation(Motion.layout) { handOverNeedsFolder = true }
            } catch {
                if handing { handOverError = error.localizedDescription } else { composerError = error.localizedDescription }
            }
        }
    }

    /// A picked file stored on agent's computer (in a folder named after its conversation in the thread), as the
    /// resource_link that goes with the message. The sample board has no bridge: a stand-in link.
    func uploadLink(_ f: PendingFile, agent: String, thread t: TeamThread) async throws -> JSON {
        guard !team.isSample else {
            return .object(["type": "resource_link", "uri": .string("file:///sample/" + f.name), "name": .string(f.name), "size": JSON(f.size)])
        }
        let key = agent + "|" + f.id.uuidString
        if let done = uploaded[key] { return done }
        let link = try await model.upload(f, agent: agent, sessionId: t.sessions[agent] ?? t.id)
        uploaded[key] = link
        return link
    }

    /// Runs an action on the bridge; a refusal is said in an alert.
    func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}
