import SwiftUI

// The Mac's New Conversation sheet, in New Thread's grammar: agent pods with live state, a folder field that takes a
// typed or pasted path (~ is the agent's home), and a well of that agent's recent folders. One click picks a folder,
// a double click (or Return) starts there; ↑ / ↓ walk the list and ⌘1…⌘9 pick an agent, so ⌘N then Return starts a
// conversation in the most recent folder.

struct MacNewSessionSheet: View {
    var onCreated: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lastNewAgent") private var agent = "agy"
    /// What the field shows and you edit: a short path (~/…) or a full one.
    @State private var folderPath = ""
    /// The full path of the folder last picked from the list or the browser.
    @State private var selectedFolder: String?
    /// The folder a conversation is being started in.
    @State private var creating: String?
    @State private var error: String?
    @State private var browsing = false
    @State private var fieldHovered = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case folder, list }

    private var agentIds: [String] { model.agents.isEmpty ? ["agy"] : model.agents.map(\.id) }
    private var recent: [String] { model.recentFolders(agent: agent) }
    private var ready: Bool { model.isReady(agent) }
    private var canBrowse: Bool { model.isConnected && ready && creating == nil }
    private var canStart: Bool { !resolvedPath.isEmpty && ready && creating == nil }

    /// The folder Start uses: the picked one while the field still shows it, else the field with ~ expanded.
    private var resolvedPath: String {
        if let s = selectedFolder, folderPath == model.shortPath(s, agent: agent) { return s }
        return expand(folderPath)
    }

    /// The well keeps one height across agents (switching never resizes the sheet); short only when no agent has any.
    private var wellHeight: CGFloat {
        agentIds.contains { !model.recentFolders(agent: $0).isEmpty } ? 236 : 150
    }

    var body: some View {
        VStack(spacing: 0) {
            MacSheetHeader("New Conversation", subtitle: "Pick an agent and a working folder to start a standalone session") { dismiss() }
            VStack(alignment: .leading, spacing: 14) {
                if agentIds.count > 1 || !ready { agentSection }
                folderSection
                recentSection
                if let error { MacSheetBanner.error(error) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .disabled(creating != nil)
            MacSheetFooter {
                if creating != nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Starting…").foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    Text("Double-click a folder or press Return")
                }
            } actions: {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                Button("Start Conversation") { start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!canStart)
            }
        }
        .frame(width: 564)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.bgBase)
        .background { agentShortcuts }
        .animation(Motion.quick, value: agent)
        .animation(Motion.layout, value: ready)
        .animation(Motion.layout, value: error)
        .animation(Motion.quick, value: creating)
        .sheet(isPresented: $browsing) {
            MacFolderBrowserSheet(initialPath: resolvedPath.isEmpty ? nil : resolvedPath, agent: agent) { path in
                choose(path)
            }
            .environment(model)
        }
        .onAppear(perform: prepare)
        // a sheet takes focus once it is on screen
        .task { focus = recent.isEmpty ? .folder : .list }
        .onChange(of: agent) { _, _ in
            resetFolder()
            error = nil
            focus = recent.isEmpty ? .folder : .list
        }
    }

    // MARK: Agent

    private var agentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacSheetSectionLabel("Agent")
            agentPods
            if !ready {
                MacSheetBanner(text: Text("\(model.agentLabel(agent)) is not running"), systemImage: "bolt.horizontal.circle", tint: Theme.attention)
            }
        }
    }

    /// Side by side up to three; a grid beyond that.
    @ViewBuilder private var agentPods: some View {
        if agentIds.count <= 3 {
            HStack(spacing: 10) {
                ForEach(agentIds, id: \.self) { id in pod(id) }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                ForEach(agentIds, id: \.self) { id in pod(id) }
            }
        }
    }

    private func pod(_ id: String) -> some View {
        let team = TeamModel.shared
        let remote = !team.isSample && team.board.members.first { $0.id == id }?.isRemote == true
        return MacNewSessionAgentPod(id: id, name: model.agentLabel(id), liveness: podState(id), remote: remote, selected: id == agent) {
            if id != agent { agent = id }
        }
    }

    private func podState(_ id: String) -> MacNewSessionAgentPod.Liveness {
        if model.isReady(id) { return .ready }
        if model.isConnected, let s = model.agent(id)?.state, s == "starting" || s == "connecting" { return .starting }
        return .offline
    }

    /// ⌘1…⌘9 pick the agent in that position.
    private var agentShortcuts: some View {
        ZStack {
            ForEach(Array(agentIds.prefix(9).enumerated()), id: \.element) { i, id in
                MacSheetShortcut(KeyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)) {
                    if id != agent { agent = id }
                }
            }
        }
        .disabled(creating != nil)
    }

    // MARK: Folder

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MacSheetSectionLabel("Folder")
                Spacer(minLength: 0)
                browseButton("Browse…")
            }
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16)
                TextField("Folder", text: $folderPath, prompt: Text(verbatim: "~/…"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focus, equals: .folder)
                    .onSubmit { start() }
                    .onKeyPress(.downArrow) { move(1) ? .handled : .ignored }
                    .onKeyPress(.upArrow) { move(-1) ? .handled : .ignored }
                if !folderPath.isEmpty && (focus == .folder || fieldHovered) {
                    Button {
                        folderPath = ""
                        selectedFolder = nil
                        focus = .folder
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textTertiary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .help(Text("Clear"))
                    .accessibilityLabel(Text("Clear"))
                    .transition(.opacity)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 34)
            .macSheetSunken(stroke: focus == .folder ? Theme.accent.opacity(0.65) : Theme.hairline)
            .onHover { fieldHovered = $0 }
            .animation(Motion.quick, value: focus)
        }
    }

    private func browseButton(_ title: LocalizedStringKey) -> some View {
        Button { browsing = true } label: {
            Label(title, systemImage: "folder.badge.plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .macHover(cornerRadius: 6)
        .disabled(!canBrowse)
        .opacity(canBrowse ? 1 : 0.45)
        .help(Text("Browse for a folder"))
    }

    // MARK: Recent folders

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacSheetSectionLabel("Recent folders")
            Group {
                if recent.isEmpty { emptyRecent } else { recentList }
            }
            .frame(maxWidth: .infinity)
            .frame(height: wellHeight)
            .macSheetSunken()
        }
    }

    private var recentList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(recent, id: \.self) { cwd in
                        MacRecentFolderRow(
                            name: Self.folderName(of: cwd),
                            path: model.shortPath(cwd, agent: agent),
                            selected: isSelected(cwd),
                            busy: creating == cwd,
                            onSelect: {
                                choose(cwd)
                                focus = .list
                            },
                            onConfirm: { start(cwd) }
                        )
                        .id(cwd)
                    }
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            // ↑ / ↓ once the list has focus (it takes focus when the sheet opens, and on a click)
            .focusable()
            .focused($focus, equals: .list)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { move(-1) ? .handled : .ignored }
            .onKeyPress(.downArrow) { move(1) ? .handled : .ignored }
            .onChange(of: selectedFolder) { _, f in
                guard let f, recent.contains(f) else { return }
                withAnimation(Motion.quick) { proxy.scrollTo(f) }
            }
        }
    }

    private var emptyRecent: some View {
        VStack(spacing: 6) {
            Image(systemName: "folder.badge.questionmark")
                .font(.title2)
                .foregroundStyle(Theme.textTertiary)
            Text("No recent folders")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text("Type a path above or browse folders on \(model.agentLabel(agent)).")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
            browseButton("Browse Folders…")
                .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func isSelected(_ cwd: String) -> Bool {
        selectedFolder == cwd && folderPath == model.shortPath(cwd, agent: agent)
    }

    // MARK: Actions

    private func prepare() {
        if !agentIds.contains(agent) { agent = agentIds.first ?? "agy" }
        resetFolder()
    }

    /// The agent's most recent folder, or its home when it has none.
    private func resetFolder() {
        if let first = recent.first {
            choose(first)
        } else {
            selectedFolder = nil
            folderPath = model.home(for: agent).map { model.shortPath($0, agent: agent) } ?? ""
        }
    }

    private func choose(_ cwd: String) {
        selectedFolder = cwd
        folderPath = model.shortPath(cwd, agent: agent)
        error = nil
    }

    /// Moves the pick through the recent folders; false when there is nothing to move through.
    private func move(_ delta: Int) -> Bool {
        let list = recent
        guard !list.isEmpty, creating == nil else { return false }
        let at = list.firstIndex { isSelected($0) }
        let next = at.map { min(max($0 + delta, 0), list.count - 1) } ?? (delta > 0 ? 0 : list.count - 1)
        choose(list[next])
        return true
    }

    /// "~", "~/…" and "~\\…" are the agent's home (on its own computer); anything else is taken as typed.
    private func expand(_ raw: String) -> String {
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p == "~" || p.hasPrefix("~/") || p.hasPrefix("~\\"), let home = model.home(for: agent), !home.isEmpty else { return p }
        if p == "~" { return home }
        let rest = String(p.dropFirst(2))
        if home.contains("\\") && !home.contains("/") {
            let tail = rest.replacingOccurrences(of: "/", with: "\\")
            return home.hasSuffix("\\") ? home + tail : home + "\\" + tail
        }
        return (home as NSString).appendingPathComponent(rest)
    }

    /// Last path component for both POSIX and Windows remote host paths.
    private static func folderName(of path: String) -> String {
        if path.contains("\\") && !path.contains("/") {
            let trimmed = path.hasSuffix("\\") && path.count > 3 ? String(path.dropLast()) : path
            return trimmed.split(separator: "\\").last.map(String.init) ?? path
        }
        return (path as NSString).lastPathComponent
    }

    /// Starts in the given folder (a double-clicked row) or the resolved one. Return can reach here twice (the field's
    /// submit and the default button), so it checks `creating` before anything else.
    private func start(_ folder: String? = nil) {
        guard creating == nil, ready else { return }
        if let folder { choose(folder) }
        let cwd = folder ?? resolvedPath
        guard !cwd.isEmpty else { return }
        let a = agent
        creating = cwd
        error = nil
        Task {
            do {
                let id = try await model.newSession(cwd: cwd, agent: a)
                creating = nil
                onCreated(id)
            } catch {
                self.error = error.localizedDescription
                creating = nil
            }
        }
    }
}

/// One agent to start the conversation with: icon, name and whether it is running (New Thread's pod).
struct MacNewSessionAgentPod: View {
    enum Liveness { case ready, starting, offline }

    let id: String
    let name: String
    let liveness: Liveness
    let remote: Bool
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            HStack(spacing: 9) {
                core
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(verbatim: name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                        if remote {
                            Image(systemName: "server.rack")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.textTertiary)
                                .help(Text("\(name) runs on another computer"))
                        }
                    }
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tint)
                            .frame(width: 5.5, height: 5.5)
                        status
                            .foregroundStyle(liveness == .offline ? Theme.textTertiary : Theme.textSecondary)
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background {
                if selected {
                    shape.fill(Theme.bgRaised)
                        .overlay { shape.fill(Theme.accent.opacity(0.08)) }
                } else {
                    shape.fill(Theme.bgRaised.opacity(hovered ? 0.9 : 0.6))
                }
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(6)
                        .transition(.opacity)
                }
            }
            .overlay { shape.strokeBorder(selected ? Theme.accent.opacity(0.75) : Theme.hairline, lineWidth: selected ? 1.5 : 1) }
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
            Circle()
                .fill(Theme.bgSunken)
            Circle()
                .strokeBorder(selected ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1)
            AgentIcon(agent: id, size: 17)
        }
        .frame(width: 32, height: 32)
    }

    private var tint: Color {
        switch liveness {
        case .ready: Theme.success
        case .starting: Theme.running
        case .offline: Theme.textTertiary
        }
    }

    private var status: Text {
        switch liveness {
        case .ready: Text("Ready")
        case .starting: Text("Starting")
        case .offline: Text("Offline")
        }
    }
}

/// A recent folder: its name over its short path. One click picks it, a double click starts there.
struct MacRecentFolderRow: View {
    let name: String
    let path: String
    let selected: Bool
    let busy: Bool
    let onSelect: () -> Void
    let onConfirm: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: onSelect) {
            HStack(spacing: 9) {
                Image(systemName: selected ? "checkmark.circle.fill" : "folder")
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(verbatim: name)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: path)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if busy {
                    ProgressView().controlSize(.small)
                } else if hovered || selected {
                    Image(systemName: "return")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(selected ? Theme.accent.opacity(0.12) : (hovered ? Theme.bgRaised.opacity(0.65) : Color.clear), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .simultaneousGesture(TapGesture(count: 2).onEnded { onConfirm() })
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
        .animation(Motion.quick, value: selected)
        .help(Text(verbatim: path))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
