import Foundation

/// A file or folder picked/pasted in the composer, not sent yet.
struct PendingFile: Identifiable, Equatable {
    enum Source: Equatable {
        case upload(Data)
        #if os(macOS)
        /// Local Mac path mapped directly to the agent's host (no upload copy, works for folders and files > 25 MB).
        case hostPath(localURL: URL, mappedPath: String, size: Int?, isDirectory: Bool)
        #endif
    }

    struct LoadResult: Equatable {
        var files: [PendingFile] = []
        var tooLarge: [String] = []
        var unreadable: [String] = []
        var unmountedDirectories: [String] = []
        var sandboxBlocked: [String] = []

        var errorMessage: String? {
            if !tooLarge.isEmpty {
                return String(localized: "Files over 25 MB can't be attached: \(tooLarge.joined(separator: ", "))")
            }
            if !unmountedDirectories.isEmpty {
                return String(localized: "Folders outside mounted folders (~/workspace, ~/Downloads) can't be attached: \(unmountedDirectories.joined(separator: ", "))")
            }
            if !sandboxBlocked.isEmpty {
                return String(localized: "Couldn't read from clipboard (drag & drop it, use +, or move to ~/Downloads): \(sandboxBlocked.joined(separator: ", "))")
            }
            if !unreadable.isEmpty {
                return String(localized: "Couldn't read: \(unreadable.joined(separator: ", "))")
            }
            return nil
        }
    }

    let id = UUID()
    let name: String
    let source: Source

    init(name: String, data: Data) {
        self.name = name
        self.source = .upload(data)
    }

    #if os(macOS)
    init(name: String, localURL: URL, mappedPath: String, size: Int?, isDirectory: Bool) {
        self.name = name
        self.source = .hostPath(localURL: localURL, mappedPath: mappedPath, size: size, isDirectory: isDirectory)
    }
    #endif

    var size: Int? {
        switch source {
        case .upload(let data): return data.count
        #if os(macOS)
        case .hostPath(_, _, let s, _): return s
        #endif
        }
    }

    var isDirectory: Bool {
        #if os(macOS)
        if case .hostPath(_, _, _, let dir) = source { return dir }
        #endif
        return false
    }

    var mappedHostPath: String? {
        #if os(macOS)
        if case .hostPath(_, let path, _, _) = source { return path }
        #endif
        return nil
    }

    /// Files from the document picker; ones over the upload limit are reported by name.
    static func load(_ result: Result<[URL], Error>) -> LoadResult {
        #if os(macOS)
        return load(result, hostContext: nil)
        #else
        return loadForUpload(result)
        #endif
    }

    #if os(macOS)
    @MainActor
    static func load(_ result: Result<[URL], Error>, agent: String, model: AppModel) -> LoadResult {
        load(result, hostContext: MacAttachmentMapper.context(for: agent, in: model))
    }

    static func load(_ result: Result<[URL], Error>, hostContext: MacAttachmentMapper.HostContext?) -> LoadResult {
        guard case .success(let urls) = result else { return LoadResult() }
        var out = LoadResult()
        for url in urls {
            if let hostContext, let mapped = MacAttachmentMapper.mapToAgentPath(url, context: hostContext) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let vals = try? mapped.localURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let isDir = vals?.isDirectory ?? mapped.isDirectoryHint
                let size: Int? = isDir ? nil : vals?.fileSize
                out.files.append(PendingFile(name: mapped.name, localURL: mapped.localURL, mappedPath: mapped.agentPath, size: size, isDirectory: isDir))
                continue
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if vals?.isDirectory == true || url.hasDirectoryPath {
                out.unmountedDirectories.append(url.lastPathComponent)
                continue
            }
            let size = vals?.fileSize ?? 0
            if size > AppModel.maxUpload { out.tooLarge.append(url.lastPathComponent); continue }
            do {
                let data = try Data(contentsOf: url)
                if data.count > AppModel.maxUpload { out.tooLarge.append(url.lastPathComponent); continue }
                out.files.append(PendingFile(name: url.lastPathComponent, data: data))
            } catch {
                if Self.isDirectoryReadError(error) {
                    out.unmountedDirectories.append(url.lastPathComponent)
                } else if Self.isPermissionReadError(error) {
                    out.sandboxBlocked.append(url.lastPathComponent)
                } else {
                    out.unreadable.append(url.lastPathComponent)
                }
            }
        }
        return out
    }

    private static func isPermissionReadError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.fileReadNoPermission.rawValue { return true }
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionReadError(underlying) }
        return false
    }

    private static func isDirectoryReadError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EISDIR) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isDirectoryReadError(underlying) }
        return false
    }
    #else
    private static func loadForUpload(_ result: Result<[URL], Error>) -> LoadResult {
        guard case .success(let urls) = result else { return LoadResult() }
        var out = LoadResult()
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > AppModel.maxUpload { out.tooLarge.append(url.lastPathComponent); continue }
            guard let data = try? Data(contentsOf: url) else { out.unreadable.append(url.lastPathComponent); continue }
            if data.count > AppModel.maxUpload { out.tooLarge.append(url.lastPathComponent); continue }
            out.files.append(PendingFile(name: url.lastPathComponent, data: data))
        }
        return out
    }
    #endif
}
