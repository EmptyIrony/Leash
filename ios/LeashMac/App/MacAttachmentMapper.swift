import Foundation

/// Maps local Mac file/folder URLs directly to paths reachable by the target agent on this Mac (or inside
/// containerized Claude Code's bind mounts), avoiding App Sandbox read failures on Finder ⌘V paste and avoiding
/// duplicate copies under `~/.leash/uploads/`.
enum MacAttachmentMapper {
    /// Host identity snapshot used to decide whether a local Mac URL can be mapped directly to an agent's filesystem.
    struct HostContext: Equatable, Sendable {
        let macHome: String
        let localHostname: String?
        let bridgeHome: String?
        let bridgeHostname: String?
        let bridgePlatform: String?
        let agentId: String
        let agentHome: String?
        let ccMounts: [Mount]

        struct Mount: Equatable, Sendable {
            let container: String
            let macTilde: String
        }

        static let defaultCCMounts: [Mount] = [
            Mount(container: "/config/workspace", macTilde: "~/workspace"),
            Mount(container: "/config/Downloads", macTilde: "~/Downloads"),
        ]
    }

    struct MappedPath: Equatable, Sendable {
        let localURL: URL
        let agentPath: String
        let name: String
        let isDirectoryHint: Bool
    }

    /// Real POSIX hostname of this Mac (matches Rust bridge's `gethostname()`).
    static let localHostname: String? = {
        var buf = [CChar](repeating: 0, count: 256)
        guard gethostname(&buf, buf.count) == 0 else { return nil }
        let s = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }()

    @MainActor
    static func context(for agentId: String, in model: AppModel) -> HostContext {
        HostContext(
            macHome: MacWorkspaceMapper.macHome,
            localHostname: localHostname,
            bridgeHome: model.bridgeHome,
            bridgeHostname: model.bridgeHostname,
            bridgePlatform: model.bridgePlatform,
            agentId: agentId,
            agentHome: model.agent(agentId)?.home,
            ccMounts: MacWorkspaceMapper.ccMounts.map { .init(container: $0.container, macTilde: $0.macTilde) }
        )
    }

    /// True when the connected bridge runs on this Mac (not a remote Linux/Windows box or another Mac).
    static func isLocalBridge(_ ctx: HostContext) -> Bool {
        if let platform = ctx.bridgePlatform?.trimmingCharacters(in: .whitespacesAndNewlines), !platform.isEmpty,
           platform.lowercased() != "darwin" {
            return false
        }
        if let remoteHost = normalizeHost(ctx.bridgeHostname), let localHost = normalizeHost(ctx.localHostname),
           remoteHost != localHost {
            return false
        }
        return true
    }

    /// True when `ctx.agentId` is containerized Claude Code (home under `/config`).
    static func isContainerizedCC(_ ctx: HostContext) -> Bool {
        if let h = ctx.agentHome, !h.isEmpty {
            return h == "/config" || h.hasPrefix("/config/")
        }
        return ctx.agentId == "claude"
    }

    /// Maps a local Mac file/folder URL to the path `ctx.agentId` can open directly, or `nil` if the agent cannot
    /// reach that path (e.g. outside Claude Code's bind mounts, or a remote/SSH agent) and bytes must be uploaded.
    static func mapToAgentPath(_ url: URL, context ctx: HostContext) -> MappedPath? {
        guard url.isFileURL, isLocalBridge(ctx) else { return nil }
        let resolved = ((url as NSURL).filePathURL ?? url).standardizedFileURL
        let rawPath = resolved.path
        guard rawPath.hasPrefix("/") else { return nil }

        let dirHint = url.hasDirectoryPath || resolved.hasDirectoryPath
        let cleanPath = stripTrailingSlash(rawPath)
        let name = (cleanPath as NSString).lastPathComponent
        let cleanMacHome = stripTrailingSlash(ctx.macHome)

        if isContainerizedCC(ctx) {
            for m in ctx.ccMounts {
                let mountMac = expandMacMount(m.macTilde, macHome: cleanMacHome)
                let mountContainer = stripTrailingSlash(m.container)
                if cleanPath == mountMac {
                    return MappedPath(localURL: resolved, agentPath: mountContainer, name: name.isEmpty ? mountContainer : name, isDirectoryHint: true)
                }
                if cleanPath.hasPrefix(mountMac + "/") {
                    let suffix = String(cleanPath.dropFirst(mountMac.count))
                    let mapped = mountContainer + suffix
                    return MappedPath(localURL: resolved, agentPath: mapped, name: name.isEmpty ? mapped : name, isDirectoryHint: dirHint)
                }
            }
            return nil
        }

        // Native Mac agent: agentHome matches this Mac's real home (or before `ready` arrives, both homes are nil on
        // this local Mac). Any non-Mac agentHome (e.g. SSH `/home/ubuntu`) returns nil so bytes are uploaded instead.
        let effectiveHome = (ctx.agentHome?.isEmpty == false ? ctx.agentHome : ctx.bridgeHome).map(stripTrailingSlash)
        if let effectiveHome {
            guard effectiveHome == cleanMacHome || effectiveHome.hasPrefix(cleanMacHome + "/") else {
                return nil
            }
        }
        return MappedPath(localURL: resolved, agentPath: cleanPath, name: name.isEmpty ? cleanPath : name, isDirectoryHint: dirHint)
    }

    /// Builds a `file://` URI matching bridge-rs `platform::file_uri`, plus escaping parentheses so markdown
    /// `[@name](file://…)` links stay intact for filenames like `foo (1).png`.
    static func fileURI(forPath path: String) -> String {
        let clean = stripTrailingSlash(path)
        var out = "file://"
        out.reserveCapacity(clean.utf8.count + 16)
        for ch in clean {
            switch ch {
            case "%": out += "%25"
            case "#": out += "%23"
            case "?": out += "%3F"
            case " ": out += "%20"
            case "\t": out += "%09"
            case "\r": out += "%0D"
            case "\n": out += "%0A"
            case "(": out += "%28"
            case ")": out += "%29"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Compact display label for a mapped path's parent folder (e.g. `/config/Downloads` or `~/Downloads`).
    static func compactFolderLabel(for mappedPath: String, macHome: String) -> String {
        let parent = (stripTrailingSlash(mappedPath) as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return mappedPath }
        let cleanHome = stripTrailingSlash(macHome)
        if parent == cleanHome { return "~" }
        if parent.hasPrefix(cleanHome + "/") {
            return "~" + parent.dropFirst(cleanHome.count)
        }
        return parent
    }

    private static func expandMacMount(_ macTilde: String, macHome: String) -> String {
        let trimmed = stripTrailingSlash(macTilde)
        if trimmed == "~" { return macHome }
        if trimmed.hasPrefix("~/") { return macHome + String(trimmed.dropFirst(1)) }
        return trimmed
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    private static func normalizeHost(_ host: String?) -> String? {
        guard var h = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !h.isEmpty else { return nil }
        if h.hasSuffix(".local") { h = String(h.dropLast(6)) }
        return h.isEmpty ? nil : h
    }
}
