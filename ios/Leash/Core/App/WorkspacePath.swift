import Foundation

/// Paths of a desktop, which may be a Windows PC: going by the text alone, as the file is not on this device.
enum WorkspacePath {
    /// `C:\…`, also as a file URL has it (`/C:/…`), or a network path.
    static func isWindows(_ path: String) -> Bool {
        if path.hasPrefix("\\\\") { return true }
        let head = Array(path.drop { $0 == "/" }.prefix(3))
        guard head.count >= 2, head[0].isASCII, head[0].isLetter, head[1] == ":" else { return false }
        return head.count == 2 || isSeparator(head[2])
    }

    /// The last component, for a title; the path itself when it has none ("/"). On a Mac a backslash is part of a name.
    static func name(_ path: String) -> String {
        parts(path, windows: isWindows(path)).last ?? path
    }

    /// "~", "~/…" and "~\\…" in full, for the desktop whose home folder is `home`.
    static func expandHome(_ raw: String, home: String?) -> String {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path == "~" || path.hasPrefix("~/") || path.hasPrefix("~\\"), let home, !home.isEmpty else { return path }
        if path == "~" { return home }
        let rest = String(path.dropFirst(2))
        if home.contains("\\") && !home.contains("/") {
            let tail = rest.replacingOccurrences(of: "/", with: "\\")
            return home.hasSuffix("\\") ? home + tail : home + "\\" + tail
        }
        return (home as NSString).appendingPathComponent(rest)
    }

    /// `path` with `~` for `home`, when it is that folder or in it: not `/Users/me2` for `/Users/me`.
    static func withTilde(_ path: String, home: String?) -> String {
        home.flatMap { rest(of: path, in: $0) }.map { "~" + $0 } ?? path
    }

    /// `path` as it is seen from `folder`, when it is in it.
    static func relative(_ path: String, to folder: String) -> String {
        guard let rest = rest(of: path, in: folder), !rest.isEmpty else { return path }
        return String(rest.dropFirst())
    }

    /// What follows `folder` in `path`, from the separator on; nil when it is not in it.
    private static func rest(of path: String, in folder: String) -> Substring? {
        var base = folder[...]
        while let last = base.last, isSeparator(last) { base.removeLast() }
        guard !base.isEmpty, contains(path, in: folder) else { return nil }
        let head = path.prefix(base.count)
        // the same place can be written in another way (`/C:/…`, `//`): then these letters are not the folder's
        guard head == base || (isWindows(folder) && plain(head) == plain(base)) else { return nil }
        return path.dropFirst(base.count)
    }

    /// The home folder `path` lies in, by the usual places of macOS, Windows and Linux.
    static func usualHome(of path: String) -> String? {
        path.range(of: #"^([A-Za-z]:[/\\]Users|/Users|/home)[/\\][^/\\]+"#, options: [.regularExpression, .caseInsensitive]).map { String(path[$0]) }
    }

    private static func plain(_ windowsPath: Substring) -> String { windowsPath.lowercased().replacingOccurrences(of: "/", with: "\\") }

    /// Whether `path` is `folder` or in it. Windows paths take either slash and any case.
    static func contains(_ path: String, in folder: String) -> Bool {
        let windows = isWindows(folder)
        guard windows == isWindows(path), windows || path.hasPrefix("/") else { return false }
        let inside = parts(windows ? path.lowercased() : path, windows: windows)
        let outer = parts(windows ? folder.lowercased() : folder, windows: windows)
        return !inside.contains("..") && inside.starts(with: outer)
    }

    private static func parts(_ path: String, windows: Bool) -> [String] {
        path.split { $0 == "/" || (windows && $0 == "\\") }.map(String.init).filter { $0 != "." }
    }

    private static func isSeparator(_ c: Character) -> Bool { c == "/" || c == "\\" }
}
