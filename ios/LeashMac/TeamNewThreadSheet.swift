import SwiftUI

// New Thread, as an Orbit launchpad: pick who takes it (one pod per agent, with its live state), then start a new
// conversation of theirs or bring one you already have onto the board. The sheet wears the picked agent's aura.

/// Where a new thread's conversation comes from.
enum TeamNewThreadSource: Hashable { case new, existing }

/// Starts a thread: a new conversation of one agent's, or one you already have.
struct TeamNewThreadSheet: View {
    let members: [TeamMember]
    var initialAgent: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation

    private enum Field: Hashable { case message, folder, title }

    @State private var agent = ""
    @State private var source = TeamNewThreadSource.new
    @State private var existing: String?
    @State private var folder = ""
    @State private var title = ""
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @State private var browsing = false
    @FocusState private var focus: Field?

    private var aura: Color { AgentAura.color(for: agent) }
    private var agentName: String { members.first { $0.id == agent }?.name ?? agent }

    /// That agent's conversations not in a thread yet, newest first.
    private func conversations(of a: String) -> [SessionSummary] {
        model.sessions.filter { $0.agent == a && $0.thread == nil }.prefix(30).map { $0 }
    }

    /// The conversation picked to bring over (not one another app has open).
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
        VStack(spacing: 0) {
            // in a stack of its own, so the old bar fading out never pushes the sheet down
            ZStack {
                AgentAura.gradient(for: agent)
                    .id(agent)
                    .transition(.opacity)
            }
            .frame(height: 2.5)
            header
            VStack(alignment: .leading, spacing: 14) {
                agentSection
                sourceSwitcher
                sourceSection
                if let error { errorRow(error) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            Divider().overlay(Theme.hairline)
            footer
        }
        .frame(width: 564)
        .fixedSize(horizontal: false, vertical: true)
        .background { backdrop }
        .animation(Motion.quick, value: agent)
        .animation(Motion.layout, value: source)
        .animation(Motion.layout, value: offline)
        .animation(Motion.layout, value: error)
        .sheet(isPresented: $browsing) { folderPicker }
        .onAppear { if agent.isEmpty { pick(initialAgent ?? members.first?.id ?? "") } }
        .task { focus = .message }
    }

    // MARK: Chrome

    private var backdrop: some View {
        ZStack(alignment: .top) {
            SpaceBackground(stars: false)
            if !reduceTransparency {
                LinearGradient(colors: [aura.opacity(0.14), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 120)
                    .id(agent)
                    .transition(.opacity)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("New Thread")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                subtitle
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(Theme.bgSunken.opacity(0.7), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .help(Text("Cancel"))
            .accessibilityLabel(Text("Cancel"))
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var subtitle: Text {
        switch source {
        case .new: Text("Launch a fresh agent session on the Team board")
        case .existing: Text("Bring a standalone conversation onto the Team board")
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if busy {
                ProgressView().controlSize(.small)
            } else if source == .new {
                Text("Return starts · Shift-Return adds a line")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 0)
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glass)
                .controlSize(.large)
            Button(source == .new ? LocalizedStringKey("Start Thread") : LocalizedStringKey("Add to Board"), action: start)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .tint(aura)
                .controlSize(.large)
                .disabled(!ready)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: Agent

    private var agentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Agent")
            agentPods
            if offline {
                let shape = RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                Label("\(agentName) is offline", systemImage: "bolt.horizontal.circle")
                    .font(.caption)
                    .foregroundStyle(Theme.attention)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.attention.opacity(0.09), in: shape)
                    .overlay { shape.strokeBorder(Theme.attention.opacity(0.35)) }
                    .transition(Motion.reveal)
            }
        }
    }

    /// Side by side up to three; a grid beyond that.
    @ViewBuilder private var agentPods: some View {
        let board = TeamModel.shared.board
        if members.count <= 3 {
            HStack(spacing: 10) {
                ForEach(members) { m in pod(m, on: board) }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                ForEach(members) { m in pod(m, on: board) }
            }
        }
    }

    private func pod(_ m: TeamMember, on board: TeamBoard) -> some View {
        TeamNewThreadAgentPod(member: m, presence: board.presence(of: m.id), role: TeamModel.shared.role(for: m), selected: m.id == agent) {
            if m.id != agent { pick(m.id) }
        }
    }

    // MARK: Source

    private var sourceSwitcher: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 3) {
            sourceTab(.new, title: "New Conversation", icon: "plus.bubble")
            sourceTab(.existing, title: "Existing Conversation", icon: "bubble.left.and.bubble.right", count: conversations(of: agent).count)
        }
        .padding(3)
        .background(Theme.bgSunken, in: shape)
        .overlay { shape.strokeBorder(Theme.hairline) }
    }

    private func sourceTab(_ value: TeamNewThreadSource, title: LocalizedStringKey, icon: String, count: Int = 0) -> some View {
        let active = source == value
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { show(value) } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).lineLimit(1)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.hairline, in: .capsule)
                }
            }
            .font(.callout.weight(active ? .semibold : .regular))
            .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background {
                if active {
                    shape.fill(Theme.bgRaised)
                        .overlay { shape.strokeBorder(Theme.hairline) }
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// The new conversation's fields stay laid out under the list of existing ones, so switching keeps the sheet's size.
    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                messageBox
                folderRow
            }
            .opacity(source == .new ? 1 : 0)
            .disabled(source != .new)
            .accessibilityHidden(source != .new)
            .overlay {
                if source == .existing {
                    conversationList.transition(.opacity)
                }
            }
            titleRow
        }
    }

    private var messageBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Message")
            TextField("Message", text: $text, prompt: Text("What should it work on?"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: Theme.readingSize))
                .lineLimit(5, reservesSpace: true)
                .focused($focus, equals: .message)
                // as in a thread's composer: Return sends, Shift- or Option-Return starts a new line
                .onSubmit(start)
                .composerKeys(focused: focus == .message, pastes: false) { _ in }
                .padding(10)
                .launchpadField(stroke: focus == .message ? aura.opacity(0.65) : Theme.hairline)
                .contentShape(Rectangle())
                .onTapGesture { focus = .message }
        }
    }

    private var folderRow: some View {
        let recent = model.recentFolders(agent: agent)
        let remote = members.first { $0.id == agent }?.isRemote == true
        return HStack(spacing: 8) {
            rowLabel("Folder", icon: "folder")
            TextField("Folder", text: $folder, prompt: remote ? Text("Folder on \(agentName)’s computer") : Text("Folder"))
                .labelsHidden()
                .textFieldStyle(.plain)
                .focused($focus, equals: .folder)
            if !recent.isEmpty {
                Menu {
                    ForEach(recent, id: \.self) { f in
                        Button { folder = f } label: { Text(verbatim: model.shortPath(f, agent: agent)) }
                    }
                } label: {
                    rowButtonIcon("clock.arrow.circlepath")
                }
                .customLabelMenu()
                .fixedSize()
                .help(Text("Recent folders"))
                .accessibilityLabel(Text("Recent folders"))
            }
            Button { browsing = true } label: { rowButtonIcon("folder.badge.plus") }
                .buttonStyle(.pressable)
                .disabled(TeamModel.shared.isSample || !model.isConnected || offline)
                .help(Text("Browse for a folder"))
                .accessibilityLabel(Text("Browse for a folder"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 34)
        .launchpadField(stroke: focus == .folder ? aura.opacity(0.65) : Theme.hairline)
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            rowLabel("Title", icon: "textformat")
            TextField("Title", text: $title, prompt: titlePrompt)
                .labelsHidden()
                .textFieldStyle(.plain)
                .focused($focus, equals: .title)
                .onSubmit(start)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .launchpadField(stroke: focus == .title ? aura.opacity(0.65) : Theme.hairline)
    }

    /// What the thread is called if you leave the title empty.
    private var titlePrompt: Text {
        let fallback: String?
        switch source {
        case .new:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            fallback = trimmed.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) }
        case .existing:
            fallback = picked?.displayTitle
        }
        if let fallback, !fallback.isEmpty { return Text(verbatim: fallback) }
        return Text("Optional")
    }

    @ViewBuilder private var conversationList: some View {
        let list = conversations(of: agent)
        Group {
            if list.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.title2)
                        .foregroundStyle(Theme.textTertiary)
                    Text("No standalone conversations")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    Text("\(agentName) has no conversation outside a thread.")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(list) { s in conversationRow(s) }
                    }
                    .padding(4)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .launchpadField()
    }

    private func conversationRow(_ s: SessionSummary) -> some View {
        let locked = s.lockedBy != nil
        let selected = s.id == existing && !locked
        return TeamNewThreadConversationRow(
            session: s,
            path: model.shortPath(s.cwd, agent: s.agent),
            aura: aura,
            locked: locked,
            selected: selected,
            onSelect: { existing = s.id },
            onConfirm: {
                existing = s.id
                start()
            }
        )
    }

    // MARK: Pieces

    private func sectionLabel(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.textSecondary)
    }

    private func rowLabel(_ key: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(aura)
                .frame(width: 16)
            Text(key)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .frame(width: 52, alignment: .leading)
        }
        .font(.callout)
        .accessibilityHidden(true)
    }

    private func rowButtonIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.callout)
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
    }

    private func errorRow(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Theme.danger.opacity(0.09), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .transition(Motion.reveal)
    }

    private var folderPicker: some View {
        VStack(spacing: 0) {
            NavigationStack {
                FolderBrowser(path: nil, agent: agent, pick: { path in
                    folder = path
                    browsing = false
                }, actionTitle: "Use This Folder", actionIcon: "checkmark.circle.fill")
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { browsing = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 480, height: 480)
        .environment(model)
    }

    // MARK: Actions

    /// Another agent: its most recent folder (or its home), and its own conversations.
    private func pick(_ a: String) {
        agent = a
        folder = model.sessions.first { $0.agent == a && !$0.cwd.isEmpty }?.cwd ?? members.first { $0.id == a }?.home ?? ""
        existing = source == .existing ? conversations(of: a).first { $0.lockedBy == nil }?.id : nil
        error = nil
    }

    private func show(_ value: TeamNewThreadSource) {
        source = value
        error = nil
        switch value {
        case .new:
            focus = .message
        case .existing:
            focus = nil
            if picked == nil { existing = conversations(of: agent).first { $0.lockedBy == nil }?.id }
        }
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
                dismiss()
                if let tid { navigation.openThread(tid) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// One standalone conversation row in Existing Conversation mode.
private struct TeamNewThreadConversationRow: View {
    let session: SessionSummary
    let path: String
    let aura: Color
    let locked: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onConfirm: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Image(systemName: locked ? "lock.fill" : selected ? "checkmark.circle.fill" : "circle")
                    .font(.callout)
                    .foregroundStyle(selected ? aura : Theme.textTertiary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: session.displayTitle)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: path)
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if session.running {
                    Circle()
                        .fill(Theme.running)
                        .frame(width: 5.5, height: 5.5)
                        .accessibilityLabel(Text("Working"))
                }
                if let updated = session.updatedAt {
                    Text(updated, format: .relative(presentation: .named))
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? aura.opacity(0.13) : (hovered && !locked ? Theme.bgRaised.opacity(0.65) : Color.clear), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .disabled(locked)
        .opacity(locked ? 0.55 : 1)
        .simultaneousGesture(TapGesture(count: 2).onEnded { if !locked { onConfirm() } })
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
        .animation(Motion.quick, value: selected)
        .help(locked ? Text("Open in another app right now") : Text(verbatim: session.displayTitle))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One agent to give the thread to: its orbital core, name, live state and role.
private struct TeamNewThreadAgentPod: View {
    let member: TeamMember
    let presence: TeamPresence
    let role: String
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    private var aura: Color { AgentAura.color(for: member.id) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                core
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(verbatim: member.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                        if member.isRemote {
                            Image(systemName: "server.rack")
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                                .help(Text("\(member.name) runs on another computer"))
                        }
                    }
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tint)
                            .frame(width: 5.5, height: 5.5)
                        status
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if !role.isEmpty {
                            Text(verbatim: "· " + role)
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    .font(.caption2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background {
                if selected {
                    shape.fill(Theme.bgRaised)
                        .overlay { shape.fill(aura.opacity(0.11)) }
                        .shadow(color: aura.opacity(0.14), radius: 8, y: 2)
                } else {
                    shape.fill(Theme.bgRaised.opacity(hovered ? 0.88 : 0.62))
                }
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(aura)
                        .padding(6)
                        .transition(.opacity)
                }
            }
            .overlay { shape.strokeBorder(selected ? aura.opacity(0.75) : Theme.hairline, lineWidth: selected ? 1.5 : 1) }
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: selected)
        .animation(Motion.quick, value: hovered)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
    }

    private var core: some View {
        ZStack {
            if selected {
                Circle()
                    .fill(aura.opacity(0.22))
                    .frame(width: 38, height: 38)
                    .blur(radius: 4)
            }
            Circle()
                .fill(Theme.bgSunken)
                .frame(width: 32, height: 32)
            Circle()
                .strokeBorder(selected ? aura : Theme.hairline, lineWidth: selected ? 1.6 : 1)
                .frame(width: 32, height: 32)
            AgentIcon(agent: member.id, size: 17)
        }
        .frame(width: 34, height: 34)
    }

    private var tint: Color {
        switch presence {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        case .offline: Theme.textTertiary
        case .idle, .nextRun: Theme.textSecondary
        }
    }

    private var status: Text {
        switch presence {
        case .working: Text("Working")
        case .idle: Text("Idle")
        case .waitingForYou: Text("Waiting")
        case .nextRun(let d): Text("Next \(d.formatted(date: .omitted, time: .shortened))")
        case .offline: Text("Offline")
        }
    }
}

private extension View {
    /// The launchpad's sunken input surface.
    func launchpadField(stroke: Color = Theme.hairline) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
        return background(Theme.bgSunken, in: shape)
            .overlay { shape.strokeBorder(stroke).allowsHitTesting(false) }
    }
}
