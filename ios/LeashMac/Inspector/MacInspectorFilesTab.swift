import SwiftUI

// MARK: - Files Tab

struct MacInspectorFilesTab: View {
    @Environment(AppModel.self) private var model
    let rootPath: String?
    let agent: String
    let sessionId: String
    let onSelectFile: (String) -> Void

    @State private var currentPath: String = ""
    @State private var result: BrowseResult?
    @State private var loading = false
    @State private var error: String?
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        if let parent = result?.parent, !parent.isEmpty { navigate(to: parent) }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .macHover(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .disabled(result?.parent == nil || currentPath == rootPath)
                    .opacity((result?.parent == nil || currentPath == rootPath) ? 0.35 : 1)

                    Text(verbatim: (currentPath as NSString).lastPathComponent.isEmpty ? currentPath : (currentPath as NSString).lastPathComponent)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    if let local = MacFinder.localPath(currentPath, agent: agent, sessionId: sessionId) {
                        Button { MacFinder.reveal(local) } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 24, height: 24)
                                .macHover(cornerRadius: 6)
                        }
                        .buttonStyle(.plain)
                        .help(Text("在 Finder 中显示"))
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                    TextField("过滤文件名…", text: $filter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !filter.isEmpty {
                        Button { filter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
            }
            .padding(10)

            Rectangle().fill(Theme.macHairline).frame(height: 1)

            if rootPath == nil || rootPath?.isEmpty == true {
                ContentUnavailableView("无关联项目目录", systemImage: "folder")
            } else if loading && result == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("无法读取目录", systemImage: "exclamationmark.triangle", description: Text(verbatim: error))
            } else if let r = result {
                let q = filter.trimmingCharacters(in: .whitespaces)
                let dirs = q.isEmpty ? r.dirs : r.dirs.filter { $0.localizedCaseInsensitiveContains(q) }
                let files = q.isEmpty ? r.files : r.files.filter { $0.localizedCaseInsensitiveContains(q) }

                if dirs.isEmpty && files.isEmpty {
                    ContentUnavailableView("空目录", systemImage: "folder")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(dirs, id: \.self) { d in
                                let full = (r.path as NSString).appendingPathComponent(d)
                                Button { navigate(to: full) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(Theme.accent)
                                        Text(verbatim: d)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .macHover(cornerRadius: 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(files, id: \.self) { f in
                                let full = (r.path as NSString).appendingPathComponent(f)
                                Button { onSelectFile(full) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: Self.icon(for: f))
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.textSecondary)
                                        Text(verbatim: f)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .macHover(cornerRadius: 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    ShowInFinderButton(path: full, agent: agent, sessionId: sessionId)
                                    Button("复制路径", systemImage: "doc.on.doc") {
                                        Platform.copy(full)
                                        MacToastCenter.shared.show(String(localized: "已复制路径"), systemImage: "doc.on.doc")
                                    }
                                }
                            }
                        }
                        .padding(8)
                    }
                }
            }
        }
        .onAppear {
            if let rootPath, !rootPath.isEmpty, currentPath != rootPath { navigate(to: rootPath) }
        }
        .onChange(of: rootPath) { _, next in
            if let next, !next.isEmpty { navigate(to: next) }
        }
    }

    private func navigate(to path: String) {
        currentPath = path
        filter = ""
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do { result = try await model.browse(path, agent: agent, sessionId: sessionId) }
            catch { self.error = error.localizedDescription }
        }
    }

    private static func icon(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "rs", "ts", "tsx", "js", "mjs", "py", "kt", "go", "c", "h", "cpp", "cs": return "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "rtf": return "doc.richtext"
        case "json", "yaml", "yml", "toml", "plist", "xml": return "curlybraces"
        case "png", "jpg", "jpeg", "svg", "gif", "webp", "heic": return "photo"
        case "sh", "zsh", "command": return "terminal"
        default: return "doc"
        }
    }
}

// MARK: - Inline Preview View (File or Diff with 1-click Back)

struct MacInspectorPreviewTab: View {
    @Environment(AppModel.self) private var model
    let store: ChatStore
    let target: MacInspectorTarget
    let onBack: () -> Void
    let onInspectFile: (String) -> Void
    var onCommitChanges: ((TurnChanges) -> Void)?

    @State private var expandedFiles: Set<String> = []

    var body: some View {
        content
            .environment(\.embedAgent, store.agent)
            .environment(\.transcriptSession, store.sessionId)
            .onAppear { model.watch(store) }
            .onDisappear { model.unwatch(store) }
            .task(id: store.sessionId) {
                if !store.attached && model.isReady(store.agent) {
                    await model.attach(store)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch target {
        case .file(let path, _):
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 24, height: 24)
                            .macHover(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .help(Text("返回列表"))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: (path as NSString).lastPathComponent)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Text(verbatim: path)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if let local = MacFinder.localPath(path, agent: store.agent, sessionId: store.sessionId) {
                        Button { MacFinder.reveal(local) } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 24, height: 24)
                                .macHover(cornerRadius: 6)
                        }
                        .buttonStyle(.plain)
                        .help(Text("在 Finder 中显示"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.macSunkenBg.opacity(0.6))

                Rectangle().fill(Theme.macHairline).frame(height: 1)

                FileViewer(path: path, agent: store.agent, sessionId: store.sessionId, embedded: true)
                    .id(target.id)
            }

        case .changes(let changes, _):
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 24, height: 24)
                            .macHover(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .help(Text("返回改动列表"))

                    HStack(spacing: 8) {
                        Text("\(changes.files.count) 个文件已修改")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        ChangeCounts(adds: changes.adds, dels: changes.dels)
                    }
                    Spacer()
                    if changes.canCommit, let onCommitChanges {
                        Button("Commit") { onCommitChanges(changes) }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.macSunkenBg.opacity(0.6))

                Rectangle().fill(Theme.macHairline).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(changes.files) { f in
                            let open = expandedFiles.contains(f.path) || changes.files.count <= 3
                            let rel = f.relative(to: store.cwd)
                            VStack(alignment: .leading, spacing: 6) {
                                Button {
                                    withAnimation(Motion.disclose) {
                                        if expandedFiles.contains(f.path) { expandedFiles.remove(f.path) } else { expandedFiles.insert(f.path) }
                                    }
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(Theme.textTertiary)
                                            .rotationEffect(.degrees(open ? 90 : 0))
                                        Text(verbatim: (rel as NSString).lastPathComponent)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if f.adds + f.dels > 0 { ChangeCounts(adds: f.adds, dels: f.dels) }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if open {
                                    let blocks = f.tools.flatMap(\.diffs)
                                    if blocks.isEmpty {
                                        Text(f.deleted ? "文件已删除" : "无内联 Diff")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(Theme.textTertiary)
                                    } else {
                                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, d in
                                            DiffView(path: d.path, old: d.old, new: d.new, openFile: onInspectFile)
                                        }
                                    }
                                }
                            }
                            .padding(10)
                            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
                        }
                    }
                    .padding(10)
                }
            }
        }
    }
}
