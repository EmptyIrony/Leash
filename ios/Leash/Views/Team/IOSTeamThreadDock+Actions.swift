#if os(iOS)
import SwiftUI
import PhotosUI

extension IOSTeamThreadDock {
    @ViewBuilder func leadingButton(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        if isHandOver {
            Button { cancelHandOverMode(); Haptics.selection() } label: {
                Image(systemName: "arrow.triangle.swap").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
                    .padding(5).contentShape(Rectangle()).padding(-5)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(Text("Cancel the hand-over"))
        } else {
            Menu {
                if takesImages(target) {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                let others = b.members.filter { $0.id != t.holder }
                if !others.isEmpty && t.handoff == nil {
                    Divider()
                    Menu {
                        ForEach(others) { m in
                            Button { beginHandOver(to: m.id, t, b) } label: { Text(verbatim: handOverOption(m, t, b)) }
                        }
                    } label: {
                        Label("Hand Over To", systemImage: "arrow.triangle.swap")
                    }
                }
            } label: {
                Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.textSecondary).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
                    .padding(5).contentShape(Rectangle()).padding(-5)
            }
            .menuOrder(.fixed)
            .disabled(!composerEnabled(t))
            .accessibilityLabel("Add")
        }
    }

    func submitButton(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        let trimmed = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderMissing = isHandOver && composer.handOverNeedsFolder && composer.handOverFolder.trimmingCharacters(in: .whitespaces).isEmpty
        let busy = composer.handOverBusy || composer.uploading
        let canSubmit = !target.isEmpty && composerEnabled(t) && !busy && !folderMissing && (isHandOver || !trimmed.isEmpty || hasAttachments)
        return Button { submit(t, target: target, isHandOver: isHandOver) } label: {
            if isHandOver {
                HStack(spacing: 4) {
                    if busy { ProgressView().controlSize(.small).tint(.white) }
                    Text("Hand Over")
                    Image(systemName: "arrow.right")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(canSubmit || busy ? Color.white : Theme.textTertiary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(canSubmit || busy ? Theme.accent : Theme.hairline, in: .capsule)
                .padding(5).contentShape(Rectangle()).padding(-5)
            } else {
                ZStack {
                    if busy {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "arrow.up").font(.body.weight(.bold))
                            .foregroundStyle(canSubmit ? Color.white : Theme.textTertiary)
                    }
                }
                .frame(width: 34, height: 34)
                .background(canSubmit || busy ? Theme.accent : Theme.hairline, in: .circle)
                .padding(5).contentShape(Rectangle()).padding(-5)
            }
        }
        .buttonStyle(.pressable)
        .disabled(!canSubmit)
        .animation(Motion.quick, value: canSubmit)
        .accessibilityLabel(isHandOver ? Text("Hand Over") : Text("Send"))
    }

    func beginHandOver(to agent: String, _ t: TeamThread, _ b: TeamBoard) {
        Haptics.selection()
        withAnimation(Motion.layout) {
            composer.handOverTarget = agent
            composer.handOverNeedsFolder = false
            composer.handOverError = nil
            composer.handOverFolder = b.member(agent)?.home ?? ""
            if composer.draft.isEmpty, let ask = t.ask { composer.draft = ask }
        }
        composerFocused = true
    }

    func switchTarget(_ m: TeamMember) {
        Haptics.selection()
        withAnimation(Motion.layout) {
            composer.handOverTarget = m.id
            composer.handOverNeedsFolder = false
            composer.handOverFolder = m.home ?? ""
            composer.handOverError = nil
        }
    }

    func cancelHandOverMode() {
        withAnimation(Motion.layout) {
            composer.handOverTarget = nil
            composer.handOverNeedsFolder = false
            composer.handOverError = nil
        }
    }

    func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        if !r.files.isEmpty {
            withAnimation(Motion.quick) { composer.files += r.files }
            Haptics.selection()
        }
        if !r.tooLarge.isEmpty { composer.composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))"); Haptics.error() }
        else if !r.unreadable.isEmpty { composer.composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))"); Haptics.error() }
    }

    func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var decoded: [IOSDraftImage] = []
            for item in items {
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    let built = await IOSEfficiencyExecutor.run { IOSDraftImage.make(from: raw) }
                    if let built { decoded.append(built) }
                }
            }
            if !decoded.isEmpty {
                withAnimation(Motion.quick) { composer.images.append(contentsOf: decoded) }
                Haptics.selection()
            }
            pickerItems = []
        }
    }

    func submit(_ t: TeamThread, target: String, isHandOver: Bool) {
        if IOSVoiceInput.shared.isRecording(for: voiceOwner) {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        guard !target.isEmpty, t.handoff == nil, !composer.handOverBusy, !composer.uploading else { return }
        let text = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = composer.images.map(\.data)
        let imgIDs = Set(composer.images.map(\.id))
        let picked = composer.files
        let handing = isHandOver || target != t.holder
        guard handing || !text.isEmpty || !imgs.isEmpty || !picked.isEmpty else { return }
        let sendImgs: [Data]
        var toUpload = picked
        if takesImages(target) {
            sendImgs = imgs
        } else {
            sendImgs = []
            for (idx, d) in imgs.enumerated() {
                if let png = ImageTools.png(d) {
                    toUpload.append(PendingFile(name: imgs.count == 1 ? "image.png" : "image-\(idx + 1).png", data: png))
                }
            }
        }
        let folder = handing && composer.handOverNeedsFolder ? composer.handOverFolder.trimmingCharacters(in: .whitespaces) : nil
        if handing { composer.handOverBusy = true; composer.handOverError = nil }
        composer.uploading = !toUpload.isEmpty
        composer.composerError = nil
        Task {
            defer { composer.handOverBusy = false; composer.uploading = false }
            do {
                var links: [JSON] = []
                for f in toUpload { links.append(try await uploadLink(f, agent: target, thread: t)) }
                if handing {
                    try await team.handOver(t.id, to: target, question: text, folder: folder, images: sendImgs, attachments: links)
                    cancelHandOverMode()
                    Haptics.success()
                } else {
                    try await team.send(text, images: sendImgs, attachments: links, in: t.id)
                    Haptics.impact(.light)
                    onSent()
                }
                withAnimation(Motion.layout) {
                    if composer.draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { composer.draft = "" }
                    composer.images.removeAll { imgIDs.contains($0.id) }
                    composer.files.removeAll { f in picked.contains { $0.id == f.id } }
                }
                composer.uploaded = [:]
            } catch let e as BridgeError where handing && e.code == BridgeError.needsFolder {
                withAnimation(Motion.layout) { composer.handOverNeedsFolder = true }
                Haptics.warning()
            } catch {
                if handing { composer.handOverError = error.localizedDescription } else { composer.composerError = error.localizedDescription }
                Haptics.error()
            }
        }
    }

    func uploadLink(_ f: PendingFile, agent: String, thread t: TeamThread) async throws -> JSON {
        guard !team.isSample else {
            return .object(["type": "resource_link", "uri": .string("file:///sample/" + f.name), "name": .string(f.name)])
        }
        let key = agent + "|" + f.id.uuidString
        if let done = composer.uploaded[key] { return done }
        let link = try await model.upload(f, agent: agent, sessionId: t.sessions[agent] ?? t.id)
        composer.uploaded[key] = link
        return link
    }
}

#endif
