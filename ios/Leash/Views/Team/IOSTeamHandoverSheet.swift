#if os(iOS)
import SwiftUI

// The iPhone's Team sheets, in place of the Mac's popovers: hand over (also assign, start over in a new conversation,
// and turn a standalone conversation into a thread), a new thread, the folder on another computer, standing
// instructions and an agent's role. Native Forms in a NavigationStack, errors inline next to what they are about.

// MARK: - Shared pieces

/// Agents to pick from, side by side (scrolls when there are many): mark, name, live state, usual, remote.
struct IOSTeamAgentPods: View {
    let members: [TeamMember]
    let board: TeamBoard
    @Binding var selection: String
    var usual: String? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(members) { m in pod(m) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .scrollClipDisabled()
    }

    private func pod(_ m: TeamMember) -> some View {
        let selected = selection == m.id
        let presence = board.presence(of: m.id)
        let role = TeamModel.shared.role(for: m)
        return Button {
            Haptics.selection()
            withAnimation(Motion.quick) { selection = m.id }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    AgentIcon(agent: m.id, size: 18)
                    Text(verbatim: m.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    if m.isRemote {
                        Image(systemName: "server.rack").font(.caption2).foregroundStyle(Theme.textTertiary)
                            .accessibilityLabel(Text("On another computer"))
                    }
                }
                HStack(spacing: 4) {
                    Circle().fill(IOSTeamPresence.tint(presence)).frame(width: 6, height: 6)
                    IOSTeamPresence.text(presence).foregroundStyle(Theme.textSecondary)
                    if usual == m.id { Text("· usual").foregroundStyle(Theme.accent) }
                }
                .font(.caption)
                .lineLimit(1)
                if !role.isEmpty {
                    Text(verbatim: role).font(.caption2).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minWidth: 128, minHeight: 56, alignment: .leading)
            .background(selected ? Theme.accent.opacity(0.10) : Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.75) : Theme.hairline, lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A folder on an agent's computer: the path (editable), its recent folders, and Browse… (pushes FolderBrowser in the
/// sheet's own stack: the caller owns the push).
struct IOSTeamFolderField: View {
    @Environment(AppModel.self) private var model
    let agent: String
    @Binding var folder: String
    var prompt: Text = Text("Folder")
    var browse: () -> Void

    var body: some View {
        let recents = model.recentFolders(agent: agent)
        TextField("Folder", text: $folder, prompt: prompt)
            .font(.body.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
        if !recents.isEmpty {
            Menu {
                ForEach(recents, id: \.self) { f in
                    Button { folder = f } label: { Text(verbatim: model.shortPath(f, agent: agent)) }
                }
            } label: {
                Label("Recent Folders", systemImage: "clock.arrow.circlepath")
            }
        }
        Button(action: browse) { Label("Browse…", systemImage: "folder") }
            .disabled(!model.isConnected || TeamModel.shared.isSample)
    }
}

/// FolderBrowser as a "pick this folder" step pushed inside a sheet.
func iosTeamFolderPicker(agent: String, pick: @escaping (String) -> Void) -> some View {
    FolderBrowser(path: nil, agent: agent, pick: pick, actionTitle: "Use This Folder", actionIcon: "checkmark.circle.fill")
}

/// An inline error row in a sheet's form.
struct IOSTeamFormError: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
            .transition(Motion.reveal)
    }
}

// MARK: - Hand over

/// What the hand-over sheet does.
enum IOSTeamHandoverMode: Identifiable, Hashable {
    /// Give a thread someone holds to another agent (its holder writes a handoff note first).
    case handOver(thread: String, to: String?)
    /// Give an unassigned thread to an agent.
    case assign(thread: String, to: String?)
    /// The holder carries on in a new conversation of its own (a clean context).
    case restart(thread: String, agent: String)
    /// Turn a standalone conversation into a thread and hand it to another agent.
    case escalate(sessionId: String, fromAgent: String, title: String, to: String?)

    var id: String {
        switch self {
        case .handOver(let t, _): "handover " + t
        case .assign(let t, _): "assign " + t
        case .restart(let t, let a): "restart " + t + " " + a
        case .escalate(let s, _, _, _): "escalate " + s
        }
    }

    var threadID: String? {
        switch self {
        case .handOver(let t, _), .assign(let t, _), .restart(let t, _): t
        case .escalate: nil
        }
    }
}

struct IOSTeamHandoverSheet: View {
    let mode: IOSTeamHandoverMode
    /// The thread it went to (a new one when a conversation was turned into a thread).
    var done: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var target = ""
    @State private var question = ""
    @State private var folder = ""
    @State private var needsFolder = false
    @State private var busy = false
    @State private var error: String?
    @State private var browsing = false
    @State private var loaded = false
    private var team: TeamModel { .shared }

    var body: some View {
        let b = team.board
        let thread = mode.threadID.flatMap { b.thread($0) }
        let from = source(thread)
        let candidates = b.members.filter { $0.id != from || isRestart }
        let targetName = b.name(target)
        NavigationStack {
            Form {
                if !isRestart {
                    Section {
                        IOSTeamAgentPods(members: candidates, board: b, selection: $target, usual: thread?.usual)
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                            .listRowBackground(Color.clear)
                    } header: {
                        if isAssign { Text("Give To") } else { Text("Hand To") }
                    }
                }
                Section {
                    TextField("Instruction", text: $question, prompt: Text("What should \(targetName) work on?"), axis: .vertical)
                        .lineLimit(3...6)
                } header: {
                    Text("Instruction")
                } footer: {
                    explanation(from: from.map { b.name($0) }, to: targetName)
                }
                if needsFolder {
                    Section {
                        IOSTeamFolderField(agent: target, folder: $folder, prompt: Text("Folder on \(targetName)’s computer")) { browsing = true }
                    } header: {
                        Text("Folder on \(targetName)’s computer")
                    } footer: {
                        Text("\(targetName) works on another computer. Name the folder there that has this project; Leash remembers it.")
                    }
                    .transition(Motion.reveal)
                }
                if let error {
                    Section { IOSTeamFormError(message: error) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title(thread))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ActivitySpinner()
                    } else {
                        Button(confirmTitle(from: from), action: go)
                            .disabled(target.isEmpty || (needsFolder && folder.trimmingCharacters(in: .whitespaces).isEmpty) || (thread == nil && mode.threadID != nil))
                    }
                }
            }
            .navigationDestination(isPresented: $browsing) {
                iosTeamFolderPicker(agent: target) { folder = $0; browsing = false }
            }
            .animation(Motion.layout, value: needsFolder)
            .animation(Motion.layout, value: error)
            .onChange(of: target) { _, t in
                needsFolder = false
                error = nil
                folder = b.member(t)?.home ?? ""
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            setUp(thread, b)
        }
    }

    private var isRestart: Bool { if case .restart = mode { return true }; return false }
    private var isAssign: Bool { if case .assign = mode { return true }; return false }

    /// Who has it now (nil: nobody).
    private func source(_ t: TeamThread?) -> String? {
        switch mode {
        case .escalate(_, let from, _, _): from
        default: t?.holder
        }
    }

    private func setUp(_ t: TeamThread?, _ b: TeamBoard) {
        let from = source(t)
        switch mode {
        case .handOver(_, let to), .assign(_, let to):
            target = to ?? t?.usual.flatMap { $0 == from ? nil : $0 } ?? b.members.first { $0.id != from }?.id ?? ""
            question = t?.ask ?? ""
        case .restart(_, let agent):
            target = agent
            question = t?.ask ?? ""
        case .escalate(_, _, _, let to):
            target = to ?? b.members.first { $0.id != from }?.id ?? ""
        }
        folder = b.member(target)?.home ?? ""
    }

    private func title(_ t: TeamThread?) -> Text {
        switch mode {
        case .handOver: Text("Hand Over")
        case .assign: Text("Assign Thread")
        case .restart: Text("New Conversation")
        case .escalate(_, _, let title, _): Text("Hand “\(title)” Over")
        }
    }

    private func confirmTitle(from: String?) -> LocalizedStringKey {
        switch mode {
        case .restart: "Continue"
        case .assign: "Start"
        case .handOver: from == nil ? "Start" : "Hand Over"
        case .escalate: "Hand Over"
        }
    }

    @ViewBuilder private func explanation(from: String?, to: String) -> some View {
        switch mode {
        case .restart:
            Text("\(to) writes a handoff note first, then a new conversation of it carries on from the note. The old conversation stays as it is.")
        case .escalate:
            Text("Creates a Team thread from this conversation. \(from ?? "") writes a handoff note first, then \(to) picks up from it.")
        default:
            if let from {
                Text("\(from) writes a handoff note first. Its conversation pauses; nothing is lost.")
            } else {
                Text("Assigns this thread directly to \(to).")
            }
        }
    }

    private func go() {
        guard !busy, !target.isEmpty else { return }
        busy = true
        error = nil
        let named = needsFolder ? folder.trimmingCharacters(in: .whitespaces) : nil
        let to = target, q = question
        Task {
            defer { busy = false }
            do {
                let tid: String
                switch mode {
                case .handOver(let t, _), .assign(let t, _):
                    try await team.handOver(t, to: to, question: q, folder: named)
                    tid = t
                case .restart(let t, let agent):
                    try await team.handOver(t, to: agent, question: q, fresh: true)
                    tid = t
                case .escalate(let sid, let from, _, _):
                    tid = try await team.promoteAndHandOver(sessionId: sid, fromAgent: from, to: to, question: q, folder: named)
                }
                Haptics.success()
                dismiss()
                done(tid)
            } catch let e as BridgeError where e.code == BridgeError.needsFolder {
                withAnimation(Motion.layout) { needsFolder = true }
                Haptics.warning()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }
}

#endif
