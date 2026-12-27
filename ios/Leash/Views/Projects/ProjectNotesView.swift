import SwiftUI

/// A project's notes: read as Markdown, edited as plain text. An edit is kept on the device as it is typed and reaches the
/// bridge only with Save, because the notes go into every new task and coordinator session.
struct ProjectNotesView: View {
    let projectId: String

    var body: some View {
        if let project = ProjectsModel.shared.project(projectId) {
            ProjectNotesPane(project: project).id(projectId)
        } else {
            ProjectsEmptyState(kind: .noNotes)
        }
    }
}

private struct ProjectNotesPane: View {
    let project: Project

    @State private var editing = false
    @State private var text = ""
    /// The revision the edit started from.
    @State private var base = 0
    @State private var restored = false
    @State private var reviewing = false
    @State private var discarding = false
    @State private var loadError: String?
    @State private var attempt = 0
    @FocusState private var focused: Bool

    private var projects: ProjectsModel { .shared }
    private var card: String { project.id + ".notes" }
    private var loaded: ProjectContextResult? { projects.contexts[project.id] }
    /// The board's word on them, or the answer to a save it has not caught up with.
    private var info: ProjectContextInfo {
        if let own = loaded?.info, own.revision > project.context.revision { return own }
        return project.context
    }
    private var saving: Bool { projects.busy.contains(card) }
    private var dirty: Bool { text != (loaded?.markdown ?? "") }
    /// Newer notes than the ones being edited are there.
    private var outdated: Bool { editing && info.revision > base }

    #if os(iOS)
    private static let margin: CGFloat = 16
    private static let editor = Font.body
    #else
    private static let margin: CGFloat = 20
    private static var editor: Font { Theme.MacFont.composer }
    #endif

    var body: some View {
        Group {
            if editing { editorPane } else { reader }
        }
        .animation(Motion.quick, value: editing)
        .task(id: "\(info.revision).\(attempt)") { await load() }
        .task(id: text) { await keep() }
        .onAppear(perform: resume)
        .onDisappear(perform: store)
        .sheet(isPresented: $reviewing) {
            ProjectNotesConflictSheet(current: loaded?.markdown ?? "", mine: $text, busy: saving, card: card, save: save, discard: stop, cancel: { reviewing = false })
        }
        .confirmationDialog("Discard Changes?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive, action: stop)
            Button("Keep Editing", role: .cancel) {}
        }
    }

    // MARK: reading

    private var reader: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if info.chars == 0 {
                    ProjectsEmptyState(kind: .noNotes, action: canEdit ? { edit() } : nil)
                } else {
                    metaRow
                    if let loaded {
                        MarkdownView(text: loaded.markdown)
                            .environment(\.embedAgent, project.agent)
                            .frame(maxWidth: Theme.readingWidth, alignment: .leading)
                    } else {
                        preview
                    }
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .padding(.horizontal, Self.margin)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
    }

    private var metaRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: edited)
                .id(info.revision)
                .transition(Motion.swap)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { edit() } label: { Label("Edit", systemImage: "pencil").lineLimit(1) }
                .buttonStyle(.glass)
                .fixedSize()
                #if os(macOS)
                .controlSize(.small)
                #endif
                .disabled(!canEdit)
        }
        .font(ProjectReportFont.caption)
        .monospacedDigit()
        .foregroundStyle(Theme.textSecondary)
        .animation(Motion.quick, value: info.revision)
    }

    private var edited: String {
        let size = String(localized: "\(info.chars) characters")
        guard let at = info.updatedAt, let by = info.by else { return size }
        let when = Date(ms: at).formatted(.relative(presentation: .named))
        let who = by == .you ? String(localized: "Edited by You · \(when)") : String(localized: "Edited by Coordinator · \(when)")
        return who + " · " + size
    }

    /// How the notes start, from the board, until the whole of them is here.
    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: info.preview).font(.system(size: Theme.readingSize)).foregroundStyle(Theme.textPrimary)
            if let loadError {
                HStack(spacing: 10) {
                    Label { Text(verbatim: loadError) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger) }
                    Button("Try Again") { attempt += 1 }.buttonStyle(.glass).disabled(projects.isStale)
                }
                .font(ProjectReportFont.detail)
            } else {
                Text(verbatim: String(repeating: "placeholder ", count: 14)).redacted(reason: .placeholder).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: editing

    private var editorPane: some View {
        VStack(spacing: 0) {
            editorBar
            if outdated { banner.transition(Motion.banner) }
            ProjectCallError(card: card).padding(.horizontal, Self.margin).padding(.vertical, 6)
            TextEditor(text: $text)
                .font(Self.editor)
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .disabled(saving)
                .frame(maxWidth: 700)
                .padding(.horizontal, Self.margin - 5)   // the text view's own inset
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(Text("Notes"))
        }
        .animation(Motion.layout, value: outdated)
    }

    private var editorBar: some View {
        HStack(spacing: 10) {
            Button("Cancel") { if dirty { discarding = true } else { stop() } }
                .buttonStyle(.glass)
                .disabled(saving)
            Spacer(minLength: 0)
            if restored {
                Label("Draft restored", systemImage: "clock.arrow.circlepath")
                    .font(ProjectReportFont.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            if saving {
                ActivitySpinner(size: 18)
            } else {
                Button("Save") { if outdated { reviewing = true } else { save() } }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!dirty || projects.isStale)
            }
        }
        #if os(macOS)
        .controlSize(.regular)
        #endif
        .padding(.horizontal, Self.margin)
        .padding(.vertical, 8)
    }

    private var banner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(Theme.attention)
            Text("The coordinator changed these notes while you were editing.")
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Compare") { reviewing = true }.buttonStyle(.glass)
        }
        .font(ProjectReportFont.detail)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.attention.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .padding(.horizontal, Self.margin)
        .padding(.bottom, 6)
    }

    // MARK: actions

    private var canEdit: Bool { loaded != nil && !projects.isStale }

    /// The notes as they are now; asked for again when the board says they changed.
    private func load() async {
        loadError = nil
        do { try await projects.loadContext(project.id) } catch is CancellationError {} catch {
            withAnimation(Motion.disclose) { loadError = error.localizedDescription }
        }
    }

    /// An edit that was left (another pane, a relaunch) goes on where it was.
    private func resume() {
        guard !editing, let draft = projects.notesDrafts[project.id] else { return }
        text = draft.text
        base = draft.revision
        restored = true
        editing = true
    }

    private func edit() {
        guard let loaded else { return }
        text = loaded.markdown
        base = loaded.info.revision
        restored = false
        editing = true
        focused = true
    }

    private func stop() {
        projects.notesDrafts[project.id] = nil
        projects.cardErrors[card] = nil
        reviewing = false
        editing = false
        focused = false
        text = ""
    }

    /// The draft follows the typing a moment behind.
    private func keep() async {
        guard editing else { return }
        try? await Task.sleep(for: .milliseconds(400))
        if !Task.isCancelled { store() }
    }

    private func store() {
        guard editing else { return }
        // before the notes are here nothing tells an edit from the original
        guard loaded == nil || dirty else { projects.notesDrafts[project.id] = nil; return }
        let draft = ProjectsModel.NotesDraft(text: text, revision: base)
        if projects.notesDrafts[project.id] != draft { projects.notesDrafts[project.id] = draft }
    }

    private func save() { Task { await send(from: base) } }

    /// Saves what was typed as an edit of `revision`; notes that changed meanwhile open the review instead.
    private func send(from revision: Int) async {
        // reviewed: Yours replaces the notes as they are now
        let revision = reviewing ? (loaded?.info.revision ?? revision) : revision
        await projects.perform(card) {
            do {
                try await projects.saveContext(project.id, markdown: text, revision: revision)
            } catch let e as BridgeError where e.isContextChanged {
                try await projects.loadContext(project.id)
                reviewing = true
                throw CancellationError()
            }
            stop()
        }
    }
}
