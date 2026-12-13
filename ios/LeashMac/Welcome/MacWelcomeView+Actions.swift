import AppKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension MacWelcomeView {
    // MARK: - Launch & Send Pipeline

    func launchAndSend() {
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

    func initializeSelectionIfNeeded() {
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

    func persistDraftPreferences() {
        catalog.recordLaunch(MacModelCatalog.LaunchSelection(
            agentId: selectedAgent,
            modelValue: selectedModelValue,
            modelName: selectedModelName,
            effortValue: selectedEffort,
            modeValue: selectedMode,
            canonicalWorkspace: selectedCanonicalWorkspace
        ))
    }

    func pickMacFolderWithPanel() {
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

    func takePasted(_ p: PastedAttachment) {
        switch p {
        case .files(let urls): addFiles(PendingFile.load(.success(urls)))
        case .image(let data):
            if imageInput, let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            else if let png = ImageTools.png(data) { files.append(PendingFile(name: "pasted-image.png", data: png)) }
        }
    }

    func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        files += r.files
        if !r.tooLarge.isEmpty { launchError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))") }
        else if !r.unreadable.isEmpty { launchError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))") }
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

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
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

    var onboardingCanvas: some View {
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

    func onboardingStep<Content: View>(_ n: String, _ title: String, _ sub: String, @ViewBuilder content: () -> Content) -> some View {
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

    func checkClipboardForPairLink() {
        guard !model.isConfigured else { clipboardPairURL = nil; return }
        if let raw = Platform.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: raw), url.scheme == "leash", url.host == "pair" {
            clipboardPairURL = url
        } else {
            clipboardPairURL = nil
        }
    }

    func pastePairingLink() {
        guard let s = Platform.clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: s), model.pair(with: url) else {
            pairError = String(localized: "剪贴板里还没有 leash:// 配对链接，请先在终端运行 leash pair。")
            return
        }
        pairError = nil
        MacToastCenter.shared.show(String(localized: "配对成功"), systemImage: "checkmark.circle.fill", tint: Theme.success)
    }
}
