package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceSkillInfo
import java.io.File

/** Discovers local `SKILL.md` directories and serves path-confined `ReadSkill` requests. */
object DesktopLocalSkillScanner {
    data class DiscoveredSkill(
        val name: String,
        val description: String,
        val path: String,
        val directory: String,
        val source: String,
    ) {
        fun toWire(): WorkspaceSkillInfo = WorkspaceSkillInfo(
            name = name,
            description = description,
            path = path,
            source = source,
        )
    }

    fun scan(skillPaths: List<String>, projectRoot: String? = null): List<DiscoveredSkill> {
        val roots = mutableListOf<Pair<String, String>>()
        for (raw in skillPaths) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) continue
            roots += DesktopLocalWorkspaceConfig.expandHome(trimmed) to sourceTag(trimmed)
        }
        if (!projectRoot.isNullOrBlank()) {
            roots += File(File(projectRoot, ".claude"), "skills").path to "project"
            roots += File(File(projectRoot, ".agents"), "skills").path to "project"
        }
        val byName = linkedMapOf<String, DiscoveredSkill>()
        for ((dirPath, source) in roots) {
            // a project's links are the repository's, and none may lead to another computer
            val local = { file: File -> source != "project" || DesktopLocalPaths.withoutLinks(file.toPath().toAbsolutePath()) != null }
            val dir = File(dirPath)
            if (!local(dir) || !dir.isDirectory) continue
            val children = dir.listFiles()?.sortedBy { it.name.lowercase() }.orEmpty()
            for (child in children) {
                if (child.name.startsWith(".") || !local(child) || !child.isDirectory) continue
                val skillFile = File(child, "SKILL.md")
                if (!local(skillFile) || !skillFile.isFile) continue
                val text = runCatching { skillFile.readText(Charsets.UTF_8) }.getOrNull() ?: continue
                val (name, desc) = parseFrontmatter(text, child.name)
                if (name !in byName || source == "project") {
                    byName[name] = DiscoveredSkill(
                        name = name,
                        description = desc,
                        path = skillFile.path,
                        directory = child.path,
                        source = source,
                    )
                }
            }
        }
        return byName.values.sortedBy { it.name.lowercase() }
    }

    fun readSkill(
        name: String,
        relativeFile: String?,
        skillPaths: List<String>,
        disabledSkills: Set<String>,
        projectRoot: String?,
    ): String {
        if (name in disabledSkills) error("Skill '$name' is disabled")
        val skill = scan(skillPaths, projectRoot).firstOrNull { it.name == name }
            ?: error("Skill '$name' was not found")
        val targetRel = relativeFile?.trim()?.takeIf { it.isNotEmpty() } ?: "SKILL.md"
        if ('\u0000' in targetRel) error("invalid skill file path")
        val base = File(skill.directory).toPath().toRealPath()
        val target = (DesktopLocalPaths.withoutLinks(base.resolve(targetRel).normalize()) ?: error("path escapes skill directory")).toRealPath()
        if (!target.startsWith(base)) error("path escapes skill directory")
        val bytes = target.toFile().readBytes()
        val cap = 512 * 1024
        return if (bytes.size > cap) {
            String(bytes, 0, cap, Charsets.UTF_8) + "\n… [truncated]"
        } else {
            String(bytes, Charsets.UTF_8)
        }
    }

    private fun sourceTag(raw: String): String {
        val lower = raw.lowercase()
        return when {
            ".claude" in lower -> "claude"
            ".codex" in lower -> "codex"
            ".agents" in lower -> "agents"
            else -> "custom"
        }
    }

    private fun parseFrontmatter(text: String, fallbackName: String): Pair<String, String> {
        val lines = text.lines()
        var name = fallbackName
        var description = ""
        if (lines.firstOrNull()?.trim() == "---") {
            for (i in 1 until lines.size) {
                val line = lines[i]
                if (line.trim() == "---") break
                val colon = line.indexOf(':')
                if (colon > 0) {
                    val key = line.substring(0, colon).trim().lowercase()
                    val value = line.substring(colon + 1).trim().trim('"', '\'')
                    if (key == "name" && value.isNotEmpty()) name = value
                    if (key == "description" && value.isNotEmpty()) description = value
                }
            }
        }
        if (description.isEmpty()) {
            description = lines.firstOrNull {
                val t = it.trim()
                t.isNotEmpty() && !t.startsWith("---") && !t.startsWith("#")
            }?.trim() ?: "Local desktop skill"
        }
        return name to description.take(240)
    }
}
