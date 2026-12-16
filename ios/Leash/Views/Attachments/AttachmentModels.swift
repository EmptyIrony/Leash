import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import ImageIO
#if os(macOS)
import Quartz
#endif

// Files in and out of a conversation:
// * attach any file in the composer: the bridge stores it on the agent's host (bridge/upload, ~/.leash/uploads/…)
//   and the prompt carries a resource_link the agent opens with its own tools;
// * open / save files the agent wrote or mentions (FileViewer: text with line numbers, or QuickLook, + Share);
// * images the agent puts in its answer (![…](…) or a path it lists) render inline.

extension EnvironmentValues {
    /// The conversation a transcript belongs to: relative paths in it are read from that conversation's folder.
    @Entry var transcriptSession: String? = nil
}

extension View {
    /// On the Mac, the right-click menu of a path on the agent's host: Show in Finder and Copy Path. None for nil.
    @ViewBuilder func fileMenu(_ path: String?) -> some View {
        #if os(macOS)
        modifier(MacFileMenu(path: path))
        #else
        self
        #endif
    }
}

// MARK: - File references

/// A file on the agent's host that a message refers to (an attachment, a link the agent wrote).
struct FileRef: Hashable, Identifiable {
    let name: String
    let path: String
    var size: Int? = nil
    var id: String { path }

    init(name: String? = nil, path: String, size: Int? = nil) {
        let n = name?.trimmingCharacters(in: .whitespaces) ?? ""
        self.name = n.isEmpty ? (path as NSString).lastPathComponent : n
        self.path = path
        self.size = size
    }

    /// From a resource_link / resource block ("file:///…" uri, or a plain absolute path).
    init?(block b: JSON) {
        let uri = b["uri"]?.string ?? b["resource"]?["uri"]?.string ?? ""
        guard let p = FileRef.path(fromURI: uri) else { return nil }
        self.init(name: b["name"]?.string ?? b["title"]?.string, path: p, size: b["size"]?.int)
    }

    static func path(fromURI uri: String) -> String? {
        if uri.hasPrefix("/") || uri.hasPrefix("~/") { return uri }
        guard uri.lowercased().hasPrefix("file://") else { return nil }
        let rest = String(uri.dropFirst(7))
        let p = rest.removingPercentEncoding ?? rest
        return p.isEmpty ? nil : p
    }

    /// Claude Code writes attached files into its transcript as "[@name](file:///…)".
    private static let linkRegex = try! NSRegularExpression(pattern: #"\[@([^\]\n]+)\]\((file://[^)\s]+)\)"#)

    private final class ExtractEntry: NSObject {
        let text: String
        let refs: [FileRef]
        init(text: String, refs: [FileRef]) { self.text = text; self.refs = refs }
    }

    private static let extractCache: NSCache<NSString, ExtractEntry> = {
        let c = NSCache<NSString, ExtractEntry>()
        c.countLimit = 256
        return c
    }()

    /// The attachment links in a message's text, and the text without them.
    static func extractLinks(_ text: String) -> (text: String, refs: [FileRef]) {
        guard text.contains("](file://") else { return (text, []) }
        let key = text as NSString
        if let hit = extractCache.object(forKey: key) { return (hit.text, hit.refs) }
        let ns = text as NSString
        var refs: [FileRef] = []
        var out = ""
        var cursor = 0
        for m in linkRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            cursor = m.range.location + m.range.length
            if let p = path(fromURI: ns.substring(with: m.range(at: 2))) { refs.append(FileRef(name: ns.substring(with: m.range(at: 1)), path: p)) }
        }
        out += ns.substring(from: cursor)
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        extractCache.setObject(ExtractEntry(text: trimmed, refs: refs), forKey: key)
        return (trimmed, refs)
    }

    var symbol: String { FileRef.symbol(for: name) }
    var isImage: Bool { FileRef.type(of: name)?.conforms(to: .image) ?? false }

    static func type(of name: String) -> UTType? {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : UTType(filenameExtension: ext)
    }

    static func symbol(for name: String) -> String {
        guard let t = type(of: name) else { return "doc" }
        if t.conforms(to: .pdf) { return "doc.richtext" }
        if t.conforms(to: .image) { return "photo" }
        if t.conforms(to: .audiovisualContent) && !t.conforms(to: .audio) { return "film" }
        if t.conforms(to: .audio) { return "waveform" }
        if t.conforms(to: .archive) { return "doc.zipper" }
        if t.conforms(to: .spreadsheet) || t.conforms(to: .commaSeparatedText) { return "tablecells" }
        if t.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if t.conforms(to: .text) { return "doc.text" }
        return "doc"
    }

    static func sizeText(_ n: Int) -> String { sizeText(Int64(n)) }
    static func sizeText(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
}

// MARK: - Paste into the composer (Mac)

/// What ⌘V in the composer attaches instead of typing: files copied in the Finder, or a picture (a screenshot taken
/// to the clipboard, Copy Image in a browser or Preview).
enum PastedAttachment {
    case files([URL])
    /// PNG or TIFF data as the clipboard holds it
    case image(Data)

    #if os(macOS)
    /// nil: an ordinary paste. Text wins over a picture that comes with it (cells copied from a spreadsheet, a styled
    /// snippet carry a rendering of themselves); a browser's Copy Image may add the picture's address, which doesn't count.
    static func read(_ board: NSPasteboard) -> PastedAttachment? {
        // first: a Finder copy also carries the files' icon and names
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        guard let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return nil }
        if let s = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            let isAddress = !s.contains(where: \.isWhitespace) && (s.hasPrefix("http://") || s.hasPrefix("https://"))
            if !isAddress { return nil }
        }
        return .image(data)
    }
    #endif
}

extension ImageTools {
    /// Any image data as PNG (a pasted picture attached as a file to an agent that takes no images).
    static func png(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}

// MARK: - Composer keys (Mac)

extension View {
    /// Keys the Mac composer takes before its text field does, while `focused` (it has focus):
    /// * ⇧Return starts a new line (Return sends; ⌥Return already makes a new line);
    /// * ⌘V with files or a picture on the clipboard hands them to `take` instead of pasting them as text (only when
    ///   `pastes`). There the field editor answers Paste before any SwiftUI handler would.
    func composerKeys(focused: Bool, pastes: Bool, take: @escaping (PastedAttachment) -> Void) -> some View {
        #if os(macOS)
        return background { ComposerKeyMonitor(focused: focused, pastes: pastes, take: take).frame(width: 0, height: 0) }
        #else
        return self
        #endif
    }
}

#if os(macOS)
/// Watches the window's key presses (a local event monitor sees them before the Edit menu, the input method and the
/// field editor do) and takes the composer's own; every other key goes on as usual.
private struct ComposerKeyMonitor: NSViewRepresentable {
    var focused: Bool
    var pastes: Bool
    var take: (PastedAttachment) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        context.coordinator.view = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.focused = focused
        context.coordinator.pastes = pastes
        context.coordinator.take = take
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.remove() }

    @MainActor final class Coordinator {
        weak var view: NSView?
        var focused = false
        var pastes = false
        var take: (PastedAttachment) -> Void = { _ in }
        private var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let took = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return took ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            // only this chat's window (several can be open)
            guard focused, let window = view?.window, event.window === window else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])   // Caps Lock doesn't count
            // ⇧Return (or ⇧Enter on a keypad): a new line where the cursor is, undoable, as ⌥Return does. Not while an
            // input method is composing: there Return belongs to it
            if modifiers == .shift, event.keyCode == 36 || event.keyCode == 76 {
                guard let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText() else { return false }
                editor.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            // plain ⌘V (not ⌥⇧⌘V, Paste and Match Style)
            if pastes, modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v",
               let pasted = PastedAttachment.read(.general) {
                take(pasted)
                return true
            }
            return false
        }
    }

    /// Takes no clicks: it sits behind the whole chat.
    private final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif

// MARK: - Bridge calls

/// A whole file fetched from the agent's host.
struct FetchedFile {
    let path: String
    let data: Data
    let mimeType: String?
    let binary: Bool
    var name: String { (path as NSString).lastPathComponent }

    /// A local copy (for QuickLook and the share sheet); same file name, so "Save to Files" keeps it.
    func temporaryURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "leash-files/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: name.isEmpty ? "file" : name, directoryHint: .notDirectory)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Removes stale local preview copies written under `temporaryDirectory/leash-files/`.
    nonisolated static func cleanupStaleTempFiles(in root: URL? = nil, now: Date = Date(), maxAge: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        let base = root ?? fm.temporaryDirectory.appending(path: "leash-files", directoryHint: .isDirectory)
        guard let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey], options: []) else { return }
        for entry in entries {
            let mtime = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(mtime) > maxAge {
                try? fm.removeItem(at: entry)
            }
        }
    }
}

/// Progress of a streamed file download from the agent's host.
struct FileDownloadProgress: Equatable {
    let receivedBytes: Int64
    let totalBytes: Int64
    var fraction: Double { totalBytes > 0 ? min(1, max(0, Double(receivedBytes) / Double(totalBytes))) : 0 }
}

/// A file streamed directly to disk via `bridge/readFileChunk` (no 32 MB ceiling).
struct DownloadedFile {
    let path: String
    let url: URL
    let size: Int64
    let mimeType: String?
    let binary: Bool
    var name: String { (path as NSString).lastPathComponent }
}

extension AppModel {
    /// Phone → host attachments (the bridge accepts frames up to 48 MiB; base64 adds a third).
    nonisolated static let maxUpload = 25 * 1024 * 1024
    /// Host → phone downloads (the bridge's cap; frames up to 64 MiB here).
    nonisolated static let maxDownload = 32 * 1024 * 1024
    nonisolated static let fileTooLarge = -32007

    /// A resource_link as the text Claude Code itself sends for it ("[@name](file://…)"), for putting a message back
    /// into the composer: the file is already on the host, so the link alone attaches it again.
    nonisolated static func linkText(_ block: JSON) -> String? {
        guard block["type"]?.string == "resource_link", let uri = block["uri"]?.string else { return nil }
        return "[@\(block["name"]?.string ?? (uri as NSString).lastPathComponent)](\(uri))"
    }

    /// Stores a picked file on the agent's host and returns the prompt block that points at it.
    func upload(_ f: PendingFile, to s: ChatStore) async throws -> JSON {
        try await upload(f, agent: s.agent, sessionId: s.sessionId)
    }

    #if os(macOS)
    /// Builds a direct `resource_link` block when a local Mac path is directly reachable by `context.agentId`
    /// (native Mac agent or inside Claude Code's bind mounts), avoiding any upload copy.
    nonisolated static func directResourceLink(
        for localURL: URL,
        name: String,
        size: Int?,
        isDirectory: Bool,
        context: MacAttachmentMapper.HostContext
    ) -> JSON? {
        guard let mapped = MacAttachmentMapper.mapToAgentPath(localURL, context: context) else { return nil }
        let uri = MacAttachmentMapper.fileURI(forPath: mapped.agentPath)
        var block: [String: JSON] = ["type": "resource_link", "uri": .string(uri), "name": .string(name)]
        if let size { block["size"] = JSON(size) }
        if !isDirectory, let mime = FileRef.type(of: name)?.preferredMIMEType { block["mimeType"] = .string(mime) }
        return .object(block)
    }
    #endif

    /// Stores a picked file on an agent's host (for a conversation, or a Team thread: the folder is named after
    /// `sessionId`, "misc" without one) and returns the prompt block that points at it.
    /// On macOS, files/folders directly reachable by the target agent return a direct `resource_link` without copying.
    func upload(_ f: PendingFile, agent: String, sessionId: String?) async throws -> JSON {
        switch f.source {
        case .upload(let data):
            return try await uploadData(data, name: f.name, agent: agent, sessionId: sessionId)
        #if os(macOS)
        case .hostPath(let localURL, _, let cachedSize, let cachedDir):
            let ctx = MacAttachmentMapper.context(for: agent, in: self)
            if let direct = Self.directResourceLink(for: localURL, name: f.name, size: cachedSize, isDirectory: cachedDir, context: ctx) {
                return direct
            }
            // Target agent changed (e.g. switched to containerized Claude Code) and can't see this path directly: fall back to temporary upload.
            let scoped = localURL.startAccessingSecurityScopedResource()
            defer { if scoped { localURL.stopAccessingSecurityScopedResource() } }
            let vals = try? localURL.resourceValues(forKeys: [.isDirectoryKey])
            if cachedDir || vals?.isDirectory == true || localURL.hasDirectoryPath {
                throw BridgeError(code: -3, message: String(localized: "Folders outside mounted folders (~/workspace, ~/Downloads) can't be attached: \(f.name)"))
            }
            guard let data = try? Data(contentsOf: localURL) else {
                throw BridgeError(code: -3, message: String(localized: "Couldn't read: \(f.name)"))
            }
            return try await uploadData(data, name: f.name, agent: agent, sessionId: sessionId)
        #endif
        }
    }

    private func uploadData(_ data: Data, name: String, agent: String, sessionId: String?) async throws -> JSON {
        guard data.count <= Self.maxUpload else {
            throw BridgeError(code: Self.fileTooLarge, message: String(localized: "\(name) is larger than 25 MB"))
        }
        var params: [String: JSON] = ["name": .string(name), "data": .string(data.base64EncodedString()), "agent": .string(agent)]
        if let sessionId, !sessionId.isEmpty { params["sessionId"] = .string(sessionId) }
        let r = try await link.call("bridge/upload", .object(params), timeout: 300)
        guard let uri = r["uri"]?.string else { throw BridgeError(code: -3, message: String(localized: "Upload failed")) }
        var b: [String: JSON] = ["type": "resource_link", "uri": .string(uri), "name": .string(r["name"]?.string ?? name), "size": JSON(data.count)]
        if let m = r["mimeType"]?.string { b["mimeType"] = .string(m) }
        return .object(b)
    }

    /// The whole file (bridge/readFile in base64 mode); a relative path is taken from the conversation's folder.
    func fetchFile(_ path: String, agent: String, sessionId: String?, maxBytes: Int = AppModel.maxDownload) async throws -> FetchedFile {
        var p: [String: JSON] = ["path": .string(path), "agent": .string(agent), "mode": "base64", "maxBytes": JSON(maxBytes)]
        if let sessionId { p["sessionId"] = .string(sessionId) }
        let r = try await link.call("bridge/readFile", .object(p), timeout: 180)
        guard let b64 = r["data"]?.string, let data = Data(base64Encoded: b64) else {
            throw BridgeError(code: -3, message: String(localized: "The bridge sent no file data"))
        }
        return FetchedFile(path: r["path"]?.string ?? path, data: data, mimeType: r["mimeType"]?.string, binary: r["binary"]?.bool ?? true)
    }

    /// Streams any file from the agent's host straight to a temporary file on disk using `bridge/readFileChunk`.
    /// Falls back to one-shot `fetchFile` if connected to an older bridge that returns -32601.
    func downloadFile(
        _ path: String,
        agent: String,
        sessionId: String?,
        chunkBytes: Int = 1024 * 1024,
        onProgress: @escaping @MainActor (FileDownloadProgress) -> Void = { _ in }
    ) async throws -> DownloadedFile {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "leash-files/\(UUID().uuidString)", directoryHint: .isDirectory)
        var handle: FileHandle?
        var fileURL: URL?
        var resolvedPath = path
        var totalSize: Int64 = 0
        var mimeType: String?
        var binary = true
        var offset: Int64 = 0

        do {
            while true {
                try Task.checkCancellation()
                var p: [String: JSON] = [
                    "path": .string(path),
                    "agent": .string(agent),
                    "offset": .number(Double(offset)),
                    "length": JSON(chunkBytes),
                ]
                if let sessionId { p["sessionId"] = .string(sessionId) }
                let r: JSON
                do {
                    r = try await link.call("bridge/readFileChunk", .object(p), timeout: 120)
                } catch let e as BridgeError where offset == 0 && e.code == -32601 {
                    let f = try await fetchFile(path, agent: agent, sessionId: sessionId)
                    let url = try f.temporaryURL()
                    let sz = Int64(f.data.count)
                    onProgress(FileDownloadProgress(receivedBytes: sz, totalBytes: sz))
                    return DownloadedFile(path: f.path, url: url, size: sz, mimeType: f.mimeType, binary: f.binary)
                }
                guard let b64 = r["data"]?.string, let chunk = Data(base64Encoded: b64) else {
                    throw BridgeError(code: -3, message: String(localized: "The bridge sent no file data"))
                }
                if offset == 0 {
                    resolvedPath = r["path"]?.string ?? path
                    totalSize = Int64(r["size"]?.double ?? Double(chunk.count))
                    mimeType = r["mimeType"]?.string
                    binary = r["binary"]?.bool ?? true
                    let fileName = (resolvedPath as NSString).lastPathComponent
                    let safeName = fileName.isEmpty ? "file" : fileName
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    let target = dir.appending(path: safeName, directoryHint: .notDirectory)
                    fm.createFile(atPath: target.path, contents: nil)
                    handle = try FileHandle(forWritingTo: target)
                    fileURL = target
                }
                if !chunk.isEmpty {
                    try handle?.write(contentsOf: chunk)
                    offset += Int64(chunk.count)
                }
                let reportedTotal = max(totalSize, offset)
                onProgress(FileDownloadProgress(receivedBytes: offset, totalBytes: reportedTotal))
                let eof = r["eof"]?.bool ?? (offset >= totalSize || chunk.isEmpty)
                if eof || chunk.isEmpty || offset >= totalSize { break }
            }
            try handle?.close()
            handle = nil
            guard let url = fileURL else {
                throw BridgeError(code: -3, message: String(localized: "The bridge sent no file data"))
            }
            return DownloadedFile(path: resolvedPath, url: url, size: max(totalSize, offset), mimeType: mimeType, binary: binary)
        } catch {
            try? handle?.close()
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    /// The start of a text file (for files too large to download whole).
    func readTextPreview(_ path: String, agent: String, sessionId: String?) async throws -> (text: String?, truncated: Bool, binary: Bool) {
        var p: [String: JSON] = ["path": .string(path), "agent": .string(agent)]
        if let sessionId { p["sessionId"] = .string(sessionId) }
        let r = try await link.call("bridge/readFile", .object(p), timeout: 60)
        return (r["text"]?.string, r["truncated"]?.bool ?? false, r["binary"]?.bool ?? false)
    }
}
