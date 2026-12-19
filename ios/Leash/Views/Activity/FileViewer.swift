import SwiftUI
import UniformTypeIdentifiers

/// A file on the agent's host: text with line numbers, anything else in QuickLook (images, PDF, Office, media…).
/// Streamed in chunks with a progress bar so files of any size can be previewed and shared.
struct FileViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let path: String
    var agent: String = "agy"
    /// relative paths are taken from this conversation's folder
    var sessionId: String? = nil
    /// pushed inside another navigation stack (the project browser): Back instead of its own stack and Done
    var embedded = false

    private enum Content { case text(String), preview(URL) }
    @State private var content: Content?
    @State private var fileURL: URL?
    @State private var note: String?
    @State private var error: String?
    @State private var tooLarge: String?
    @State private var isDirectory = false
    @State private var wrap = false
    @State private var downloadProgress: FileDownloadProgress?

    /// "path/to/file.swift:42" -> ("path/to/file.swift", 42)
    private var parsed: (path: String, line: Int?) {
        if let r = path.range(of: ":\\d+$", options: .regularExpression), let n = Int(path[r].dropFirst()) {
            return (String(path[..<r.lowerBound]), n)
        }
        return (path, nil)
    }
    private var name: String { (parsed.path as NSString).lastPathComponent }
    private var isText: Bool { if case .text = content { return true }; return false }

    @ViewBuilder var body: some View {
        if embedded {
            viewer
        } else {
            #if os(macOS)
            macSheet
            #else
            NavigationStack {
                viewer.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            }
            .sheetDetents([.large])
            #endif
        }
    }

    #if os(macOS)
    /// The Mac's sheets have their own header. A NavigationStack in one puts its title bar right above the content: in
    /// the middle of the sheet over the small spinner, moving when the file or an error replaces it.
    private var macSheet: some View {
        VStack(spacing: 0) {
            MacSheetHeader("\(name)", cancelShortcut: true, close: { dismiss() }) {
                HStack(spacing: 4) {
                    if isText { wrapButton.frame(width: 26, height: 26) }
                    if fileURL != nil { shareButton.frame(width: 26, height: 26) }
                }
                .buttonStyle(.borderless)
            } subtitle: {
                Text(verbatim: parsed.path)
            }
            .lineLimit(1).truncationMode(.middle)
            Divider().overlay(Theme.hairline)
            pane
        }
        .background(Theme.bgBase)
        .sheetDetents([.large])
        .task { await load() }
    }
    #endif

    private var wrapButton: some View {
        Button { wrap.toggle() } label: { Image(systemName: wrap ? "text.alignleft" : "arrow.left.and.right.text.vertical") }
            .accessibilityLabel(wrap ? Text("Don't wrap lines") : Text("Wrap lines"))
    }

    @ViewBuilder private var shareButton: some View {
        if let fileURL {
            ShareLink(item: fileURL) { Image(systemName: "square.and.arrow.up") }
                .accessibilityLabel(Text("Share"))
        } else {
            Image(systemName: "square.and.arrow.up").foregroundStyle(.tertiary).accessibilityHidden(true)
        }
    }

    /// The file, or why it can't be shown. Takes all the room there is in every state, so nothing around it moves.
    private var pane: some View {
        Group {
            switch content {
            case .text(let text): textView(text)
            case .preview(let url): QuickLookView(url: url).ignoresSafeArea(edges: .bottom)
            case nil:
                if isDirectory {
                    ContentUnavailableView {
                        Label(name, systemImage: "folder.fill")
                    } description: {
                        Text(verbatim: parsed.path)
                    } actions: {
                        #if os(macOS)
                        if let local = MacFinder.localPath(parsed.path, agent: agent, sessionId: sessionId) {
                            Button("Show in Finder") { MacFinder.reveal(local) }
                        }
                        #endif
                        Button("Copy Path") { Platform.copy(parsed.path); Haptics.selection() }
                    }
                } else if let tooLarge {
                    ContentUnavailableView {
                        Label("File Too Large", systemImage: "doc")
                    } description: {
                        Text(tooLarge)
                    } actions: {
                        Button("Copy Path") { Platform.copy(parsed.path); Haptics.selection() }
                    }
                } else if let error {
                    ContentUnavailableView("Can't open file", systemImage: "doc.questionmark", description: Text(error))
                } else if let p = downloadProgress, p.totalBytes > 0 {
                    VStack(spacing: 12) {
                        Image(systemName: FileRef.symbol(for: name))
                            .font(.system(size: 32, weight: .regular))
                            .foregroundStyle(.secondary)
                        Text(name)
                            .font(.headline)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        ProgressView(value: p.fraction)
                            .progressViewStyle(.linear)
                            .frame(maxWidth: 260)
                        Text("\(FileRef.sizeText(p.receivedBytes)) / \(FileRef.sizeText(p.totalBytes)) · \(Int((p.fraction * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                } else {
                    ProgressView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).padding(8).frame(maxWidth: .infinity) }
        }
    }

    private var viewer: some View {
        pane
        .navigationTitle(name)
        .inlineNavigationTitle()
        .toolbar {
            if isText { ToolbarItem(placement: .trailingBar) { wrapButton } }
            ToolbarItem(placement: .trailingBar) { shareButton }
        }
        .task { await load() }
    }

    private func textView(_ text: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView(wrap ? .vertical : [.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { i, l in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(i + 1)").foregroundStyle(.tertiary).frame(minWidth: 34, alignment: .trailing)
                            Text(l.isEmpty ? " " : l).fixedSize(horizontal: !wrap, vertical: false)
                        }
                        .font(.caption.monospaced())
                        .background(parsed.line == i + 1 ? Color.yellow.opacity(0.25) : Color.clear)
                        .id(i + 1)
                    }
                }
                .padding(8)
                .textSelection(.enabled)
            }
            .onAppear { if let l = parsed.line { proxy.scrollTo(l, anchor: .center) } }
        }
    }

    /// Images, PDFs, media and HTML read better in QuickLook even when their bytes are text (SVG, HTML).
    private static func prefersPreview(_ name: String) -> Bool {
        guard let t = FileRef.type(of: name) else { return false }
        return t.conforms(to: .image) || t.conforms(to: .pdf) || t.conforms(to: .audiovisualContent) || t.conforms(to: .html)
    }

    private func load() async {
        downloadProgress = nil
        do {
            let f = try await model.downloadFile(parsed.path, agent: agent, sessionId: sessionId) { progress in
                downloadProgress = progress
            }
            fileURL = f.url
            if !f.binary, f.size <= 2 * 1024 * 1024, !Self.prefersPreview(f.name),
               let data = try? Data(contentsOf: f.url),
               let s = String(data: data, encoding: .utf8) {
                content = .text(s)
            } else {
                content = .preview(f.url)
            }
        } catch is CancellationError {
            return
        } catch let e as BridgeError where e.problem?.kind == .notAFile {
            isDirectory = true
        } catch let e as BridgeError where e.code == AppModel.fileTooLarge {
            // fallback when connected to an older bridge without chunked downloads
            if let r = try? await model.readTextPreview(parsed.path, agent: agent, sessionId: sessionId), !r.binary, let t = r.text {
                content = .text(t)
                note = String(localized: "Showing the first 512 KB · too large to download")
            } else {
                tooLarge = e.localizedDescription
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
