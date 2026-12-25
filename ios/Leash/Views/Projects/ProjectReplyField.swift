import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The user's line to a task, docked under its page: words, pictures, files, and (iPhone) Stop while its agent works.
struct ProjectReplyField: View {
    let project: Project
    let task: ProjectTask
    let reply: ProjectReplyState
    /// Lines it grows to before it scrolls.
    var maxLines = 5
    #if os(macOS)
    /// Nothing in it, and the cursor left it (true: by Esc).
    var onAbandon: (Bool) -> Void = { _ in }
    #endif

    @FocusState private var focused: Bool
    @State private var picksPhotos = false
    @State private var picksFiles = false
    @State private var picked: [PhotosPickerItem] = []
    private var projects: ProjectsModel { .shared }

    private var commands: ProjectTaskCommands { ProjectTaskCommands(project: project, task: task) }

    private var draft: Binding<String> {
        Binding(get: { projects.replyDrafts[task.id] ?? "" }, set: { projects.replyDrafts[task.id] = $0 })
    }

    private var canSend: Bool {
        commands.canReply && !reply.uploading && (!draft.wrappedValue.trimmed.isEmpty || reply.hasAttachments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message = reply.error { errorLine(message).transition(Motion.reveal) }
            if reply.hasAttachments { attachments.transition(Motion.reveal) }
            if task.running, focused || canSend {
                Text("Delivered when it finishes this step")
                    .font(ProjectTaskFont.meta)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .transition(Motion.reveal)
            }
            HStack(alignment: .bottom, spacing: 0) {
                add
                field
                #if os(iOS)
                if task.running { stop.transition(Motion.trailingPop) }
                #endif
                send
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 4)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
        .opacity(commands.canReply ? 1 : 0.5)
        .animation(Motion.layout, value: task.running)
        .animation(Motion.layout, value: reply.images.count + reply.files.count)
        .animation(Motion.quick, value: focused || canSend)
        .photosPicker(isPresented: $picksPhotos, selection: $picked, maxSelectionCount: 4, matching: .images)
        .attachmentFilePicker(isPresented: $picksFiles) { reply.add(load($0)) }
        .onChange(of: picked) { _, items in loadPictures(items) }
        .onChange(of: reply.focusTick) { _, _ in focused = true }
        #if os(macOS)
        .onAppear {
            guard reply.takesCursor else { return }
            reply.takesCursor = false
            focused = true
        }
        .onChange(of: focused) { _, now in
            // a picker takes the keyboard for a moment
            if !now, isEmpty, !picksPhotos, !picksFiles { onAbandon(false) }
        }
        .onKeyPress(.escape) {
            guard isEmpty else { return .ignored }
            onAbandon(true)
            return .handled
        }
        #endif
        .composerKeys(focused: focused && commands.canReply, pastes: true) { paste($0) }
    }

    #if os(macOS)
    private var isEmpty: Bool { draft.wrappedValue.trimmed.isEmpty && !reply.hasAttachments && !reply.uploading && reply.error == nil }
    #endif

    // MARK: parts

    private var field: some View {
        TextField("Reply", text: draft, prompt: Text(task.replyPrompt), axis: .vertical)
            .labelsHidden()
            .textFieldStyle(.plain)
            .lineLimit(1...maxLines)
            #if os(macOS)
            .font(Theme.MacFont.composer)
            .onSubmit { submit(); focused = true }
            #else
            .font(.body)
            #endif
            .focused($focused)
            .disabled(!commands.canReply)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: ProjectTaskMetrics.target, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
    }

    private var add: some View {
        Menu {
            if reply.takesImages(task.agent) {
                Button { picksPhotos = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
            }
            Button { picksFiles = true } label: { Label("Choose Files", systemImage: "folder") }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: ProjectTaskMetrics.target, height: ProjectTaskMetrics.target)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .customLabelMenu()
        .disabled(!commands.canReply || reply.uploading)
        .accessibilityLabel("Add")
    }

    #if os(iOS)
    // on the Mac it is in the row over the field
    private var stop: some View {
        Button { commands.stop() } label: {
            Image(systemName: "stop.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.danger)
                .frame(width: ProjectTaskMetrics.target, height: ProjectTaskMetrics.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!commands.canStop || commands.isBusy)
        .help(Text("Stop Task"))
        .accessibilityLabel("Stop Task")
    }
    #endif

    private var send: some View {
        ProjectSendButton(enabled: canSend, busy: reply.uploading, action: submit)
            #if os(macOS)
            // only while typing here: ⌘Return in the coordinator's composer beside it must not send this
            .keyboardShortcut(focused ? KeyboardShortcut(.return, modifiers: .command) : nil)
            #endif
    }

    private func errorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
            Text(verbatim: message)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { withAnimation(Motion.disclose) { reply.error = nil } } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .projectHitArea()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Dismiss")
        }
        .font(ProjectTaskFont.detail)
        .padding(.horizontal, 10).padding(.top, 6)
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(reply.images) { thumbnail($0) }
                ForEach(reply.files) { f in
                    ComposerFileChip(file: f, uploading: reply.uploading) {
                        withAnimation(Motion.layout) { reply.files.removeAll { $0.id == f.id } }
                    }
                }
            }
            .padding(.top, 6).padding(.horizontal, 8)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private func thumbnail(_ item: ProjectReplyImage) -> some View {
        if let image = item.thumbnail {
            Image(platformImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                .opacity(reply.uploading ? 0.5 : 1)
                .overlay(alignment: .topTrailing) {
                    Button { withAnimation(Motion.layout) { reply.images.removeAll { $0.id == item.id } } } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.white, Color.black.opacity(0.6))
                            .projectHitArea()
                    }
                    .buttonStyle(.pressable)
                    .offset(x: 4, y: -4)
                    .disabled(reply.uploading)
                    .accessibilityLabel("Remove photo")
                }
        }
    }

    // MARK: doing it

    private func submit() {
        guard canSend else { return }
        #if os(macOS)
        // it closes as the words leave
        reply.isOpen = false
        reply.closesBySending = !reply.hasAttachments
        #endif
        reply.send(to: task, in: project.id)
    }

    private func load(_ r: Result<[URL], Error>) -> PendingFile.LoadResult {
        #if os(macOS)
        return PendingFile.load(r, agent: task.agent, model: projects.app)
        #else
        return PendingFile.load(r)
        #endif
    }

    private func loadPictures(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var raw: [Data] = []
            for item in items {
                if let d = try? await item.loadTransferable(type: Data.self) { raw.append(d) }
            }
            picked = []
            await reply.add(pictures: raw)
        }
    }

    private func paste(_ p: PastedAttachment) {
        switch p {
        case .files(let urls):
            reply.add(load(.success(urls)))
        case .image(let data):
            Task { await reply.add(pictures: [data]) }
        }
    }
}
