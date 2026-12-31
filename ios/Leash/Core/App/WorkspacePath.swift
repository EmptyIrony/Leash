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
