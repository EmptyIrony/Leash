import Foundation

/// Discovers local `SKILL.md` skills from standard desktop skill directories and serves confined `ReadSkill` reads.
enum MacLocalSkillScanner {
    struct DiscoveredSkill: Identifiable, Hashable, Sendable {
        var id: String { name }
        let name: String
        let description: String
        let path: String
        let directory: String
        let source: String

        var wire: WorkspaceSkillInfo {
            WorkspaceSkillInfo(name: name, description: description, path: path, source: source)
        }
    }

    static func scan(skillPaths: [String], projectRoot: String? = nil) -> [DiscoveredSkill] {
        var roots: [(path: String, source: String)] = skillPaths.map { raw in
            let expanded = MacLocalWorkspaceConfig.expandTilde(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            return (expanded, sourceTag(for: raw))
        }
        if let pr = projectRoot, !pr.isEmpty {
            roots.append(((pr as NSString).appendingPathComponent(".claude/skills"), "project"))
            roots.append(((pr as NSString).appendingPathComponent(".agents/skills"), "project"))
        }
        var byName: [String: DiscoveredSkill] = [:]
        let fm = FileManager.default
        for (dirPath, source) in roots where !dirPath.isEmpty {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dirPath, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let children = try? fm.contentsOfDirectory(atPath: dirPath) else { continue }
            for child in children.sorted() where !child.hasPrefix(".") {
                let skillDir = (dirPath as NSString).appendingPathComponent(child)
                let skillFile = (skillDir as NSString).appendingPathComponent("SKILL.md")
                guard fm.fileExists(atPath: skillFile),
                      let text = try? String(contentsOfFile: skillFile, encoding: .utf8)
                else { continue }
                let (name, desc) = parseSkillFrontmatter(text: text, fallbackName: child)
                if byName[name] == nil || source == "project" {
                    byName[name] = DiscoveredSkill(
                        name: name, description: desc, path: skillFile, directory: skillDir, source: source
                    )
                }
            }
        }
        return byName.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Confined read of a skill's `SKILL.md` (or a relative file inside its directory).
    static func readSkill(
        name: String,
        relativeFile: String?,
        skillPaths: [String],
        disabledSkills: Set<String>,
        projectRoot: String?
    ) throws -> String {
        guard !disabledSkills.contains(name) else {
            throw NSError(domain: "LeashSkill", code: 1, userInfo: [NSLocalizedDescriptionKey: "Skill '\(name)' is disabled"])
        }
        let all = scan(skillPaths: skillPaths, projectRoot: projectRoot)
        guard let skill = all.first(where: { $0.name == name }) else {
            throw NSError(domain: "LeashSkill", code: 2, userInfo: [NSLocalizedDescriptionKey: "Skill '\(name)' was not found"])
        }
        let targetRel = (relativeFile?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "SKILL.md"
        let baseURL = URL(fileURLWithPath: skill.directory).resolvingSymlinksInPath()
        let targetURL = baseURL.appendingPathComponent(targetRel).standardizedFileURL.resolvingSymlinksInPath()
        let basePrefix = baseURL.path.hasSuffix("/") ? baseURL.path : baseURL.path + "/"
        guard targetURL.path == baseURL.path || targetURL.path.hasPrefix(basePrefix) else {
            throw NSError(domain: "LeashSkill", code: 3, userInfo: [NSLocalizedDescriptionKey: "Path escapes skill directory"])
        }
        let data = try Data(contentsOf: targetURL)
        if data.count > 512 * 1024 {
            return String(decoding: data.prefix(512 * 1024), as: UTF8.self) + "\n… [truncated]"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func sourceTag(for raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains(".claude") { return "claude" }
        if lower.contains(".codex") { return "codex" }
        if lower.contains(".agents") { return "agents" }
        return "custom"
    }

    private static func parseSkillFrontmatter(text: String, fallbackName: String) -> (String, String) {
        let lines = text.components(separatedBy: .newlines)
        var name = fallbackName
        var description = ""
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var idx = 1
            while idx < lines.count {
                let line = lines[idx]
                if line.trimmingCharacters(in: .whitespaces) == "---" { break }
                if let colon = line.firstIndex(of: ":") {
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if key == "name", !val.isEmpty { name = val }
                    if key == "description", !val.isEmpty { description = val }
                }
                idx += 1
            }
        }
        if description.isEmpty {
            let body = lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("---") && !$0.hasPrefix("#") }
            description = body?.trimmingCharacters(in: .whitespaces) ?? "Local desktop skill"
        }
        return (name, String(description.prefix(240)))
    }
}
