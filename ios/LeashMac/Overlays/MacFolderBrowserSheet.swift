import SwiftUI

// The Mac's folder picker for New Conversation and New Thread: one sheet that walks the agent's computer in place
// (no navigation stack), with the path as clickable breadcrumbs, a parent button, a git badge and a live filter.

struct MacFolderBrowserSheet: View {
    let initialPath: String?
    let agent: String
    let actionTitle: LocalizedStringKey
    let onPick: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var result: BrowseResult?
    @State private var error: String?
    @State private var loading = false
    @State private var loadTask: Task<Void, Never>?
    @State private var filter = ""
    @State private var showFiles = false
    @FocusState private var filterFocused: Bool

    init(initialPath: String? = nil, agent: String, actionTitle: LocalizedStringKey = "Use This Folder", onPick: @escaping (String) -> Void) {
        self.initialPath = initialPath
        self.agent = agent
        self.actionTitle = actionTitle
        self.onPick = onPick
    }

    var body: some View {
        VStack(spacing: 0) {
            MacSheetHeader("Choose Folder", close: { dismiss() }) {
                HStack(spacing: 5) {
                    AgentIcon(agent: agent, size: 12)
                    Text(verbatim: model.agentLabel(agent))
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                crumbBar
                filterField
                if let error, result != nil { MacSheetBanner.error(error) }
                listWell
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            MacSheetFooter {
                Text(verbatim: result.map { model.shortPath($0.path, agent: agent) } ?? "")
                    .truncationMode(.head)
            } actions: {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                Button(actionTitle) {
                    guard let r = result else { return }
                    onPick(r.path)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(result == nil)
            }
        }
        .frame(width: 520, height: 500)
        .background(Theme.bgBase)
        .animation(Motion.layout, value: error)
        .onAppear { if result == nil && loadTask == nil { navigate(initialPath) } }
        .onDisappear { loadTask?.cancel() }
    }

    // MARK: Path

    private struct Crumb: Hashable {
        let title: String
        let path: String
    }

    /// The path as segments, each the full path up to it; the agent's home collapses to "~".
    private var crumbs: [Crumb] {
        guard let path = result?.path, !path.isEmpty else { return [] }
        // a Windows host answers with backslashes
        let sep: Character = path.contains("\\") && !path.contains("/") ? "\\" : "/"
        var out: [Crumb] = []
        var base = ""
        var rest = Substring(path)
        if let home = model.home(for: agent), !home.isEmpty,
           path == home || path.hasPrefix(home.hasSuffix(String(sep)) ? home : home + String(sep)) {
            out.append(Crumb(title: "~", path: home))
            base = home
            rest = path.dropFirst(home.count)
        } else if path.first == "/" {
            out.append(Crumb(title: "/", path: "/"))
            base = "/"
            rest = path.dropFirst()
        }
        for part in rest.split(separator: sep) where !part.isEmpty {
            if base.isEmpty {
                base = part.hasSuffix(":") ? String(part) + String(sep) : String(part)   // "C:" is the drive's root
            } else {
                base += (base.last == sep ? "" : String(sep)) + part
            }
            out.append(Crumb(title: String(part), path: base))
        }
        return out
    }

    private var crumbBar: some View {
        let list = crumbs
        return HStack(spacing: 8) {
            Button { if let p = result?.parent { navigate(p) } } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(result?.parent == nil ? Theme.textTertiary : Theme.textSecondary)
                    .frame(width: 26, height: 26)
                    .macSheetSunken(cornerRadius: 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(result?.parent == nil)
            .help(Text("Parent Folder"))
            .accessibilityLabel(Text("Parent Folder"))
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 1) {
                        ForEach(Array(list.enumerated()), id: \.offset) { i, c in
                            if i > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            crumb(c, last: i == list.count - 1).id(i)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: result?.path) { _, _ in
                    proxy.scrollTo(max(0, crumbs.count - 1), anchor: .trailing)
                }
            }
            if result?.isGit == true {
                Label("git", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.success)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.success.opacity(0.11), in: .capsule)
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        .frame(height: 28)
    }

    private func crumb(_ c: Crumb, last: Bool) -> some View {
        Button { navigate(c.path) } label: {
            Text(verbatim: c.title)
                .font(.system(size: 12.5, weight: last ? .semibold : .regular))
                .foregroundStyle(last ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .macHover(cornerRadius: 5)
        .disabled(last)
        .help(Text(verbatim: model.shortPath(c.path, agent: agent)))
    }

    // MARK: Filter

    private var filterField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
            TextField("Filter folders…", text: $filter)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($filterFocused)
            if !filter.isEmpty {
                Button { filter = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .help(Text("Clear"))
                .accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .macSheetSunken(stroke: filterFocused ? Theme.accent.opacity(0.65) : Theme.hairline)
        .animation(Motion.quick, value: filterFocused)
    }

    // MARK: List

    @ViewBuilder private var listWell: some View {
        Group {
            if let r = result {
                let dirs = filtered(r)
                if dirs.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: filter.isEmpty ? "folder" : "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(Theme.textTertiary)
                        Group { if filter.isEmpty { Text("No subfolders") } else { Text("No matching folders") } }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        if filter.isEmpty && !r.files.isEmpty {
                            Text("\(r.files.count) files")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(dirs, id: \.self) { d in
                                MacFolderBrowserRow(name: d) { navigate(join(r.path, d)) }
                            }
                            if filter.isEmpty && !r.files.isEmpty { filesSummary(r.files) }
                        }
                        .padding(4)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(r.path)   // a new folder starts at its top
                }
            } else if let error {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(Theme.attention)
                    Text(verbatim: error)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                    Button("Retry") { navigate(initialPath) }
                        .buttonStyle(.pressable)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .macSheetSunken()
        .overlay(alignment: .topTrailing) {
            // another folder is on its way: the current one stays until it lands
            if loading && result != nil {
                ProgressView().controlSize(.mini).padding(8).transition(.opacity)
            }
        }
        .animation(Motion.quick, value: loading)
    }

    /// The folder's files, folded under one quiet line.
    private func filesSummary(_ files: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().overlay(Theme.hairline).padding(.vertical, 4)
            Button { withAnimation(Motion.disclose) { showFiles.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showFiles ? 90 : 0))
                    Text("\(files.count) files")
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 1))
            if showFiles {
                ForEach(files.prefix(20), id: \.self) { f in
                    Label { Text(verbatim: f).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "doc") }
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                }
                .transition(Motion.reveal)
            }
        }
    }

    private func filtered(_ r: BrowseResult) -> [String] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return r.dirs }
        return r.dirs.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private func join(_ base: String, _ name: String) -> String {
        if base.contains("\\") && !base.contains("/") {
            return base.hasSuffix("\\") ? base + name : base + "\\" + name
        }
        return (base as NSString).appendingPathComponent(name)
    }

    // MARK: Loading

    /// Lists a folder (nil: the agent's default). A folder that can't be read keeps the last listing on screen, with
    /// the error over it; when the first one can't be read (a typed path that doesn't exist) it starts at home.
    private func navigate(_ path: String?) {
        loadTask?.cancel()
        filter = ""
        showFiles = false
        loading = true
        loadTask = Task {
            do {
                let r = try await model.browse(path, agent: agent)
                guard !Task.isCancelled else { return }
                result = r
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                if result == nil, path != nil {
                    navigate(nil)
                    return
                }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

/// A subfolder: click to go into it.
private struct MacFolderBrowserRow: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.accent.opacity(0.85))
                    .frame(width: 16)
                Text(verbatim: name)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 0.98))
        .macHover(cornerRadius: 7)
    }
}
