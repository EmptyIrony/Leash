import Darwin
import Foundation

/// Follows paths that somebody else wrote: an agent, the bridge, a repository with its links and settings.
///
/// Only looking at some places of a Mac has an effect. `/net/<host>` and `/Network` connect to a computer whose name is in
/// the path, and a share under `/Volumes` can take for ever to answer. So this goes link by link, and decides by the
/// spelling of each step before it touches the disk.
enum MacPathWalk {
    enum End: Equatable {
        /// Canonical.
        case found(String)
        /// `existing` (canonical) is there, `rest` below it is not.
        case missing(existing: String, rest: [String])
        /// A link in it leads nowhere, or round in circles.
        case deadLink
        /// It leads to another volume or computer.
        case elsewhere
    }

    /// The volume or computer a path is on, going by its spelling; nil for this Mac's own disk.
    static func remotePlace(_ path: String) -> String? {
        // the file system does not tell upper from lower case, also not in letters such as "ſ"
        var parts = path.uppercased().lowercased().split(separator: "/").filter { $0 != "." }
        if parts.starts(with: ["system", "volumes", "data"]) { parts.removeFirst(3) }
        switch parts.first {
        case "net", "network", "home": return "/" + parts.prefix(2).joined(separator: "/")
        case "volumes": return parts.count > 1 ? "/volumes/\(parts[1])" : nil
        default: return nil
        }
    }

    /// `path` without "." and "..", going by its spelling alone.
    static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Where the absolute `path` really is. `near`: folders the user chose; the volumes they are on may be looked at.
    static func follow(_ path: String, near: [String] = []) -> End {
        let known = Set(near.compactMap(remotePlace))
        var open = path.split(separator: "/").reversed().map { (name: String($0), fromLink: false) }
        var at = ""
        var links = 0
        while let (name, fromLink) = open.popLast() {
            if name == "." { continue }
            if name == ".." { at = String(at[..<(at.lastIndex(of: "/") ?? at.startIndex)]); continue }
            let next = at + "/" + name
            if let place = remotePlace(next), !known.contains(place) { return .elsewhere }
            var info = stat()
            guard lstat(next, &info) == 0 else {
                guard !fromLink, let existing = MacPath.canonical(at.isEmpty ? "/" : at) else { return .deadLink }
                return .missing(existing: existing, rest: [name] + open.reversed().map(\.name))
            }
            guard info.st_mode & S_IFMT == S_IFLNK else { at = next; continue }
            links += 1
            guard links <= 40, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: next) else { return .deadLink }
            if target.hasPrefix("/") { at = "" }
            open += target.split(separator: "/").reversed().map { (name: String($0), fromLink: true) }
        }
        return MacPath.canonical(at.isEmpty ? "/" : at).map(End.found) ?? .deadLink
    }

    static func canonical(_ path: String, near: [String] = []) -> String? {
        guard path.hasPrefix("/"), !path.contains("\0"), case .found(let real) = follow(path, near: near) else { return nil }
        return real
    }
}
