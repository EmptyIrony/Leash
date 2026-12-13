#if os(iOS)
import SwiftUI

// MARK: - New thread

enum IOSTeamNewThreadSource: Hashable { case new, existing }

/// Opens the new-thread sheet, for an agent if one is named.
struct IOSTeamNewThreadRequest: Identifiable, Hashable {
    var agent: String?
    var id: String { agent ?? "" }
}

/// A new thread: a new conversation of an agent's, started with a message, or a standalone conversation you already
/// have brought onto the board.
struct IOSTeamNewThreadSheet: View {
    let members: [TeamMember]
    var initialAgent: String? = nil
    var created: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    @State private var agent = ""
    @State private var source = IOSTeamNewThreadSource.new
    @State private var existing: String?
    @State private var folder = ""
    @State private var title = ""
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @State private var browsing = false
    @FocusState private var messageFocused: Bool

    private var agentName: String { members.first { $0.id == agent }?.name ?? agent }

    /// That agent's conversations not in a thread yet, newest first.
    private func conversations(of a: String) -> [SessionSummary] {
        model.sessions.filter { $0.agent == a && $0.thread == nil }.prefix(30).map { $0 }
    }

    private var picked: SessionSummary? {
        conversations(of: agent).first { $0.id == existing && $0.lockedBy == nil }
    }

    private var offline: Bool {
        guard !agent.isEmpty else { return false }
        let team = TeamModel.shared
        return team.isSample ? team.board.presence(of: agent) == .offline : !model.isReady(agent)
    }

    private var ready: Bool {
        guard !agent.isEmpty, !busy, !offline else { return false }
        switch source {
        case .new: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .existing: return picked != nil
        }
    }

    var body: some View {
        let board = TeamModel.shared.board
        NavigationStack {
            Form {
                Section {
                    Picker("Start From", selection: $source) {
                        Text("New").tag(IOSTeamNewThreadSource.new)
                        Text("Existing (\(conversations(of: agent).count))").tag(IOSTeamNewThreadSource.existing)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    IOSTeamAgentPods(members: members, board: board, selection: $agent)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        .listRowBackground(Color.clear)
                    if offline {
                        Label("\(agentName) is offline", systemImage: "bolt.horizontal.circle")
                            .font(.footnote)
                            .foregroundStyle(Theme.attention)
                            .transition(Motion.reveal)
                    }
                } header: { Text("Agent") }

                switch source {
                case .new:
                    Section {
                        TextField("Message", text: $text, prompt: Text("What should it work on?"), axis: .vertical)
                            .lineLimit(4...8)
                            .focused($messageFocused)
                    } header: { Text("Message") }
                    Section {
                        IOSTeamFolderField(agent: agent, folder: $folder) { browsing = true }
                    } header: { Text("Folder") }
                case .existing:
                    let list = conversations(of: agent)
                    Section {
                        if list.isEmpty {
                            ContentUnavailableView("No Standalone Conversations", systemImage: "bubble.left.and.bubble.right",
                                                   description: Text("\(agentName) has no conversation outside a thread."))
                                .listRowBackground(Color.clear)
                        } else {
                            ForEach(list) { s in conversationRow(s) }
                        }
                    } header: { Text("Conversation") }
                }

                Section {
                    TextField("Title", text: $title, prompt: titlePrompt)
                } header: { Text("Title") }

                if let error {
                    Section { IOSTeamFormError(message: error) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("New Thread")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ActivitySpinner()
                    } else {
                        Button(source == .new ? LocalizedStringKey("Start") : LocalizedStringKey("Add"), action: start)
                            .disabled(!ready)
                    }
                }
            }
            .navigationDestination(isPresented: $browsing) {
                iosTeamFolderPicker(agent: agent) { folder = $0; browsing = false }
            }
            .animation(Motion.layout, value: source)
            .animation(Motion.layout, value: offline)
            .animation(Motion.layout, value: error)
            .onChange(of: agent) { _, a in pick(a) }
            .onChange(of: source) { _, s in
                error = nil
                if s == .existing, picked == nil { existing = conversations(of: agent).first { $0.lockedBy == nil }?.id }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            if agent.isEmpty {
                let first = initialAgent ?? members.first?.id ?? ""
                agent = first
                pick(first)
                messageFocused = true
            }
        }
    }

    private var titlePrompt: Text {
        let fallback: String?
        switch source {
        case .new:
            fallback = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) }
        case .existing:
            fallback = picked?.displayTitle
        }
        if let fallback, !fallback.isEmpty { return Text(verbatim: fallback) }
        return Text("Optional")
    }

    private func conversationRow(_ s: SessionSummary) -> some View {
        let locked = s.lockedBy != nil
        let selected = s.id == existing && !locked
        return Button { existing = s.id; Haptics.selection() } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: s.displayTitle).font(.body).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    HStack(spacing: 4) {
                        if s.running { Circle().fill(Theme.running).frame(width: 6, height: 6) }
                        Text(verbatim: model.shortPath(s.cwd, agent: s.agent)).lineLimit(1).truncationMode(.head)
                        if let d = s.updatedAt { Text(verbatim: "·"); Text(d, style: .relative) }
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 4)
                if locked {
                    Image(systemName: "lock.fill").foregroundStyle(Theme.textTertiary).accessibilityLabel(Text("Open elsewhere"))
                } else if selected {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 0.98))
        .disabled(locked)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Another agent: its most recent folder (or its home), and its own conversations.
    private func pick(_ a: String) {
        folder = model.sessions.first { $0.agent == a && !$0.cwd.isEmpty }?.cwd ?? members.first { $0.id == a }?.home ?? ""
        existing = source == .existing ? conversations(of: a).first { $0.lockedBy == nil }?.id : nil
        error = nil
    }

    private func start() {
        guard ready else { return }
        let isNew = source == .new
        let sessionId = isNew ? nil : picked?.id
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let tid = try await TeamModel.shared.start(agent: agent, folder: isNew ? folder.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                                                           title: title, text: isNew ? text : "", sessionId: sessionId)
                Haptics.impact(.medium)
                if let tid { created(tid) } else { dismiss() }
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }
}

// MARK: - Remote folder

/// An agent on another computer whose project folder the bridge does not know yet: name it once (typed, a recent
/// one, or browsed there), then the action goes ahead with it.
struct IOSTeamRemoteFolderSheet: View {
    let member: TeamMember
    var confirmTitle: LocalizedStringKey = "Approve"
    var confirm: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folder = ""
    @State private var busy = false
    @State private var error: String?
    @State private var browsing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    IOSTeamFolderField(agent: member.id, folder: $folder, prompt: Text("Folder on \(member.name)’s computer")) { browsing = true }
                } header: {
                    Text("Folder on \(member.name)’s computer")
                } footer: {
                    Text("\(member.name) works on another computer. Name the folder there that has this project; Leash remembers it.")
                }
                if let error {
                    Section { IOSTeamFormError(message: error) }
                }
            }
            .navigationTitle(Text(verbatim: member.name))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ActivitySpinner()
                    } else {
                        Button(confirmTitle, action: go)
                            .disabled(folder.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationDestination(isPresented: $browsing) {
                iosTeamFolderPicker(agent: member.id) { folder = $0; browsing = false }
            }
            .animation(Motion.layout, value: error)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { if folder.isEmpty { folder = member.home ?? "" } }
    }

    private func go() {
        guard !busy else { return }
        busy = true
        error = nil
        let f = folder.trimmingCharacters(in: .whitespaces)
        Task {
            defer { busy = false }
            do {
                try await confirm(f)
                Haptics.success()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }
}

// MARK: - Standing instructions

/// Your standing instructions per agent: sent as your words when a thread starts with an agent and with every
/// hand-over to it (TeamStandingSheet on the Mac).
struct IOSTeamStandingSheet: View {
    let members: [TeamMember]
    let standing: [String: String]
    @Environment(\.dismiss) private var dismiss

    @State private var drafts: [String: String] = [:]
    @State private var busy = false
    @State private var error: String?

    private static let limit = 4000

    private func trimmed(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var changes: [String: String] {
        var c: [String: String] = [:]
        for m in members where trimmed(drafts[m.id]) != trimmed(standing[m.id]) { c[m.id] = trimmed(drafts[m.id]) }
        return c
    }
    private var tooLong: Bool { members.contains { trimmed(drafts[$0.id]).count > Self.limit } }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(members) { m in
                    Section {
                        TextField(String(localized: "Standing instructions for \(m.name)"), text: binding(m.id), prompt: Text("None"), axis: .vertical)
                            .lineLimit(3...10)
                        if trimmed(drafts[m.id]).count > Self.limit {
                            Label("Keep it under \(Self.limit) characters.", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.danger)
                        }
                    } header: {
                        Label { Text(verbatim: m.name) } icon: { AgentIcon(agent: m.id, size: 14) }
                    }
                }
                Section {
                } footer: {
                    Text("Sent as your words when a thread starts with an agent and with every hand-over to it. Use it for what you allow once and for all, such as “You may merge pull requests you approved.” Some agents only act on permissions that come from you, not from their system prompt.")
                }
                if let error {
                    Section { IOSTeamFormError(message: error) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Standing Instructions")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ActivitySpinner()
                    } else {
                        Button("Save", action: save).disabled(changes.isEmpty || tooLong)
                    }
                }
            }
            .animation(Motion.layout, value: error)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear { if drafts.isEmpty { drafts = standing } }
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 })
    }

    private func save() {
        let c = changes
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await TeamModel.shared.setStanding(c)
                Haptics.success()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }
}

// MARK: - Role

/// Your note on what an agent usually does (shown under its name on the board; kept on this device).
struct IOSTeamRoleSheet: View {
    let member: TeamMember
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Role", text: $text, prompt: Text("e.g. Backend, Review, UI & SFX"))
                        .submitLabel(.done)
                        .onSubmit(save)
                    if !text.isEmpty {
                        Button("Clear", role: .destructive) { text = "" }
                    }
                } header: {
                    Label { Text(verbatim: member.name) } icon: { AgentIcon(agent: member.id, size: 14) }
                } footer: {
                    Text("A suggestion shown under its name, never a rule.")
                }
            }
            .navigationTitle("Edit Role")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
        }
        .presentationDetents([.height(280), .medium])
        .presentationDragIndicator(.visible)
        .onAppear { text = TeamModel.shared.customRoles[member.id] ?? "" }
    }

    private func save() {
        TeamModel.shared.setRole(text, for: member.id)
        Haptics.selection()
        dismiss()
    }
}
#endif
