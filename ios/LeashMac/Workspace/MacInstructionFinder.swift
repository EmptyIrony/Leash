import Foundation

/// Finds the instruction files an agent would read. A repository decides what its files say, so they may not lead anywhere:
/// a link or an import has to stay in the folder of the file, the user's own files in the user's home folder. An import is
/// judged by its spelling before anything looks at the disk (see `MacPathWalk`).
final class MacInstructionFinder {
    private static let maxFiles = 100
    private static let maxName = 200
    /// Files that import files, as deep as Claude Code goes.
    private static let maxDepth = 5

    private(set) var files: [WorkspaceInstructionFile] = []
    private(set) var omitted: [String] = []
    private let home: String
    private let args: WorkspaceContextArgs
    private var seen: Set<String> = []
    private var left: Int

    init(home: MacLocalHome, args: WorkspaceContextArgs) {
        self.home = MacPath.canonical(home.path) ?? home.path
        self.args = args
        left = args.maxChars
    }

    /// `folders`: from the root up, canonical.
    func find(_ folders: [String]) {
        switch args.instructions {
        case .claude: claude(folders.reversed())
        case .agents: agents(Self.inRepository(folders))
        case .codex:
            take(".codex/AGENTS.md", in: home, .user, imports: false)
            agents(Self.inRepository(folders), override: "AGENTS.override.md")
        }
    }

    private func claude(_ folders: [String]) {
        take(".claude/CLAUDE.md", in: home, .user)
        rules(".claude/rules", in: home, .user)
        for folder in folders {
            let own = ["CLAUDE.md", ".claude/CLAUDE.md"].filter { take($0, in: folder, .project) }
            if own.isEmpty { take("AGENTS.md", in: folder, .project) }
            rules(".claude/rules", in: folder, .project)
            take("CLAUDE.local.md", in: folder, .local)
        }
    }

    private func agents(_ folders: [String], override: String? = nil) {
        for folder in folders {
            if let override, take(override, in: folder, .project, imports: false) { continue }
            take("AGENTS.md", in: folder, .project, imports: false)
        }
    }

    /// From the top of the repository down; outside of one only the folder itself.
    private static func inRepository(_ folders: [String]) -> [String] {
        let top = folders.firstIndex { MacPath.hasEntry($0 + "/.git") } ?? 0
        return folders.prefix(top + 1).reversed()
    }

    /// Adds the file `name` of `folder`, which must really be in there, and what it imports. False when there is none; a
    /// link that leads nowhere counts as one: someone meant it to be there.
    @discardableResult
    private func take(_ name: String, in folder: String, _ scope: WorkspaceInstructionScope, depth: Int = 0, imports: Bool = true, isRule: Bool = false) -> Bool {
        let path = Self.join(folder, name)
        let end = MacPathWalk.follow(path, near: [folder])
        if case .missing = end { return false }
        var whole: String?
        if case .found(let real) = end, MacPath.isInside(real, folder) {
            guard !seen.contains(real) else { return true }
            if left > 0, files.count < Self.maxFiles { whole = read(real) }
            if whole != nil { seen.insert(real) }
        }
        guard let whole else {
            omitted.append(path)
            return true
        }
        let (onlyFor, body) = isRule ? Self.withoutFrontMatter(whole) : (nil, whole)
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = Self.shortened(trimmed, min(args.maxFileChars, left))
        left -= text.unicodeScalars.count
        if !text.isEmpty { files.append(WorkspaceInstructionFile(path: path, scope: scope, text: text, cut: text.utf8.count < trimmed.utf8.count, onlyFor: onlyFor)) }
        guard imports, depth < Self.maxDepth else { return true }
        for written in Self.imports(of: body) {
            if let target = target(written, from: (path as NSString).deletingLastPathComponent, in: folder) {
                take(target, in: folder, scope, depth: depth + 1)
            } else if (written as NSString).lastPathComponent.contains(".") {
                // words with an @ are often no files: a name, a package
                omitted.append(String(written.prefix(Self.maxName)))
            }
        }
        return true
    }

    /// What an import written in a file of `folder` names in `folder`; nil when it leads out of there. Goes by the spelling
    /// alone.
    private func target(_ written: String, from place: String, in folder: String) -> String? {
        guard written.utf8.count <= 1000, !written.contains("\0") else { return nil }
        let spelled = written.hasPrefix("~/") ? home + written.dropFirst() : written.hasPrefix("/") ? written : place + "/" + written
        let path = MacPathWalk.normalized(spelled)
        guard path != folder, MacPath.isInside(path, folder) else { return nil }
        return MacWorkspaceFolder.relative(path, to: folder)
    }

    /// Every `.md` under the rules folder `name` of `folder`.
    private func rules(_ name: String, in folder: String, _ scope: WorkspaceInstructionScope, depth: Int = 0) {
        guard case .found(let real) = MacPathWalk.follow(Self.join(folder, name), near: [folder]), MacPath.isInside(real, folder),
              let info = MacWorkspaceFolder.info(real), info.kind == .folder, !info.isNotHere,
              let names = try? FileManager.default.contentsOfDirectory(atPath: real) else { return }
        for entry in names.sorted().prefix(Self.maxFiles) {
            // a linked folder is not entered: links to a parent go round in circles
            if MacWorkspaceFolder.info(Self.join(real, entry), link: true)?.kind == .folder {
                if depth < Self.maxDepth { rules("\(name)/\(entry)", in: folder, scope, depth: depth + 1) }
            } else if entry.hasSuffix(".md") {
                take("\(name)/\(entry)", in: folder, scope, isRule: true)
            }
        }
    }

    /// The text of a file, somewhat more than is shown of it at most. Nil for what is not text or not on this Mac.
    private func read(_ path: String) -> String? {
        guard let info = MacWorkspaceFolder.info(path), info.kind == .file, !info.isNotHere,
              var bytes = MacWorkspaceFolder.head(path, min(args.maxFileChars, 1_000_000) * 4 + 4), !bytes.contains(0) else { return nil }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        // as bytes: Swift takes "\r\n" for one character
        let lines = bytes.enumerated().filter { at, byte in !(byte == 13 && at + 1 < bytes.count && bytes[at + 1] == 10) }.map(\.element)
        return String(decoding: lines, as: UTF8.self)
    }

    private static func join(_ folder: String, _ name: String) -> String { (folder == "/" ? "" : folder) + "/" + name }

    /// At most `max` characters, whole lines where there are any.
    private static func shortened(_ text: String, _ max: Int) -> String {
        guard text.unicodeScalars.count > max else { return text }
        let part = String(String.UnicodeScalarView(text.unicodeScalars.prefix(Swift.max(0, max))))
        return part.lastIndex(of: "\n").map { String(part[..<$0]) } ?? part
    }

    /// The `paths:` of a rule's front matter as written there, and the rule without its front matter.
    static func withoutFrontMatter(_ text: String) -> (onlyFor: String?, body: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return (nil, text) }
        var paths: [String] = []
        var inside = false
        for line in lines[1..<end] {
            if line.hasPrefix("paths:") {
                inside = true
                paths.append(line.dropFirst("paths:".count).trimmingCharacters(in: .whitespaces))
            } else if inside, let first = line.first, " \t-".contains(first) {
                paths.append(line.trimmingCharacters(in: .whitespaces).drop { $0 == "-" }.trimmingCharacters(in: .whitespaces))
            } else {
                inside = false
            }
        }
        paths.removeAll(where: \.isEmpty)
        return (paths.isEmpty ? nil : paths.joined(separator: ", "), lines[(end + 1)...].joined(separator: "\n"))
    }

    /// The `@path` words of a text outside of code.
    static func imports(of text: String) -> [String] {
        var found: [String] = []
        var fence = false
        for line in text.split(separator: "\n") {
            let start = line.drop { $0 == " " || $0 == "\t" }
            if start.hasPrefix("```") || start.hasPrefix("~~~") { fence.toggle(); continue }
            if fence { continue }
            for (at, prose) in line.split(separator: "`", omittingEmptySubsequences: false).enumerated() where at % 2 == 0 {
                for word in prose.split(whereSeparator: { $0 == " " || $0 == "\t" }) where word.hasPrefix("@") {
                    var name = word.dropFirst().prefix { $0 != "#" }
                    while let last = name.last, ",;:).!?".contains(last) { name.removeLast() }
                    if let first = name.first, first.isLetter || first.isNumber || "./~_".contains(first) { found.append(String(name)) }
                }
            }
        }
        return Array(found.prefix(maxFiles))
    }
}
