package dev.leash.personal.core

import dev.leash.personal.core.platform.Base64Codec
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.UrlEncoding
import dev.leash.personal.core.platform.derived as platformDerived
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.platform.safeRoundToLong
import dev.leash.personal.core.protocol.LeashMeta
import dev.leash.personal.core.protocol.ProjectNote
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.leashMetaOrNull
import kotlinx.serialization.json.JsonElement

// Transcript item models, ported from ios Core/Chat/ChatEntryModels.swift. Items are mutable classes
// (streaming edits in place); ChatStore bumps its version after every change so the UI re-reads them.

/** A second stable id from an entry's own, for a row built around it (a group, a segment), so the two never collide. */
fun PlatformUuid.derived(salt: Int): PlatformUuid = platformDerived(salt)

enum class DurationUnit { Day, Hour, Minute, Second }

/** One unit of a duration, e.g. 3 minutes. */
data class DurationPart(val unit: DurationUnit, val value: Long)

/**
 * A duration as its largest [maxUnits] consecutive units, zero ones left out ("1m 3s", "42s", "1h 5m"; 1 h 0 m 5 s is just
 * "1h"), like iOS's narrow duration. The words and their order come from resources: see ui/chat/Format.kt.
 */
fun durationParts(seconds: Double, maxUnits: Int = 2): List<DurationPart> {
    val s = maxOf(0L, safeRoundToLong(seconds))
    val all = listOf(DurationUnit.Hour to s / 3600, DurationUnit.Minute to (s % 3600) / 60, DurationUnit.Second to s % 60)
    val first = all.indexOfFirst { it.second > 0 }.takeIf { it >= 0 } ?: return listOf(DurationPart(DurationUnit.Second, 0))
    return all.drop(first).take(maxUnits).filter { it.second > 0 }.map { DurationPart(it.first, it.second) }
}

internal fun lastPathComponent(p: String) = p.trimEnd('/').substringAfterLast('/')

private fun capitalizedWords(s: String): String =
    s.split(' ').joinToString(" ") { w -> if (w.isEmpty()) w else w.substring(0, 1).uppercase() + w.substring(1).lowercase() }

/** An attached or referenced file on the agent's host. */
data class FileRef(val name: String, val path: String, val size: Long? = null) {
    companion object {
        fun create(name: String?, path: String, size: Long? = null): FileRef {
            val n = name?.trim().orEmpty()
            return FileRef(n.ifEmpty { lastPathComponent(path) }, path, size)
        }

        /** From a resource_link / resource block ("file:///…" uri, or a plain absolute path). */
        fun fromBlock(b: JsonElement?): FileRef? {
            val uri = b["uri"].string ?: b["resource"]["uri"].string ?: ""
            val p = pathFromUri(uri) ?: return null
            return create(b["name"].string ?: b["title"].string, p, b["size"].long)
        }

        fun pathFromUri(uri: String): String? {
            if (uri.startsWith("/") || uri.startsWith("~/")) return uri
            if (!uri.lowercase().startsWith("file://")) return null
            val rest = uri.substring(7)
            val p = percentDecode(rest)
            return p.ifEmpty { null }
        }

        /** The "[@name](uri)" text Claude Code writes into its transcript (and the composer shows) for a resource_link. */
        fun linkText(block: JsonElement?): String? {
            if (block["type"].string != "resource_link") return null
            val uri = block["uri"].string ?: return null
            return "[@" + (block["name"].string ?: lastPathComponent(uri)) + "](" + uri + ")"
        }

        private val linkRegex = Regex("""\[@([^\]\n]+)\]\((file://[^)\s]+)\)""")

        /** The attachment links in a message's text, and the text without them. */
        fun extractLinks(text: String): Pair<String, List<FileRef>> {
            if (!text.contains("](file://")) return text to emptyList()
            val refs = mutableListOf<FileRef>()
            val out = StringBuilder()
            var cursor = 0
            for (m in linkRegex.findAll(text)) {
                out.append(text, cursor, m.range.first)
                cursor = m.range.last + 1
                pathFromUri(m.groupValues[2])?.let { refs += create(m.groupValues[1], it) }
            }
            out.append(text, cursor, text.length)
            return out.toString().trim() to refs
        }

        private fun percentDecode(s: String): String = UrlEncoding.percentDecodeUtf8(s)
    }
}

/**
 * An image of a message or a tool result: bytes this phone holds (the optimistic echo of what was just sent, or an inline
 * `data` block), or a reference to one the bridge keeps, fetched when it scrolls into view ([ImageDownloads]).
 */
sealed interface ChatImage {
    class Local(val data: ByteArray) : ChatImage
    /** [ref] is content-addressed; [size] is the decoded byte count; [width] and [height] are displayed pixels, both or neither. */
    data class Remote(val ref: String, val mimeType: String, val size: Long, val width: Int? = null, val height: Int? = null) : ChatImage

    companion object {
        fun parse(block: JsonElement?): ChatImage? {
            if (block["type"].string != "image") return null
            val data = block["data"].string
            if (!data.isNullOrEmpty()) return decodeBase64(data)?.let { Local(it) }
            val ref = block["ref"].string?.takeIf { it.isNotEmpty() } ?: return null
            val w = block["width"].int?.takeIf { it > 0 }
            val h = block["height"].int?.takeIf { it > 0 }
            val sized = w != null && h != null
            return Remote(ref, block["mimeType"].string ?: "image/png", block["size"].long ?: 0, w.takeIf { sized }, h.takeIf { sized })
        }

        fun parseAll(blocks: List<JsonElement>): List<ChatImage> = blocks.mapNotNull(::parse)
    }
}

class MessageItem(val role: Role, var text: String, var messageId: String?) {
    enum class Role { User, Agent, Thought }

    /** A user's message: the id its app sent it with (`_meta.leash.promptId`); null for one written elsewhere. */
    var promptId: String? = null

    val id: PlatformUuid = randomUuid()
    val images = mutableListOf<ChatImage>()
    val files = mutableListOf<FileRef>()
    var firstSeq: Int? = null
    var synthetic = false
    /** A user's message a project wrote for its agent (`_meta.leash.project`), preserving kind and events (ios `MessageItem.project`). */
    var project: ProjectNote? = null

    /** True for project-authored prompts except the user's own reply from a task page (`ProjectNoteKind.Reply`). */
    val fromProject: Boolean
        get() = project != null && project?.kind != ProjectNoteKind.Reply
    /** On-device ML Kit translated text for Gemini thoughts. */
    var translatedText: String? = null
    /** Exact trimmed source text (or completed-paragraph prefix) corresponding to [translatedText]. */
    var translatedSource: String? = null
    var isTranslating = false

    val hasVisibleContent: Boolean
        get() = images.isNotEmpty() || files.isNotEmpty() || text.any { !it.isWhitespace() }

    /**
     * Returns translated text merged seamlessly with any newly-streamed trailing English paragraph
     * so live streaming stays flicker-free (mirrors iOS `MessageItem.displayedThoughtText`).
     */
    fun displayedThoughtText(translate: Boolean): String {
        val trimmed = text.trim()
        val translated = translatedText
        if (!translate || translated.isNullOrEmpty()) return trimmed
        val source = translatedSource
        if (source.isNullOrEmpty() || trimmed == source) return translated
        if (trimmed.startsWith(source)) {
            val suffix = trimmed.substring(source.length)
            return if (suffix.isBlank()) translated else translated + suffix
        }
        return trimmed
    }
}

sealed interface ToolContent {
    data class Text(val text: String) : ToolContent
    data class Diff(val path: String, val old: String?, val new: String) : ToolContent
    data class Terminal(val terminalId: String) : ToolContent
    class Image(val image: ChatImage) : ToolContent
}

data class ChecklistStep(val index: Int, val title: String, /** pending | in_progress | completed */ val status: String) {
    companion object {
        fun normalize(s: String): String {
            val l = s.lowercase()
            if (listOf("completed", "complete", "done", "finished", "success", "succeeded").any { it in l }) return "completed"
            if (listOf("progress", "running", "active", "current", "doing", "started").any { it in l }) return "in_progress"
            return "pending"
        }
    }
}

class ToolItem(val toolCallId: String) {
    val id: PlatformUuid = randomUuid()
    /** When it began, measured only while watching live (a replay has no timestamps). */
    var startedAtMs: Long? = null
    var title = "Tool"
    var asked = false
    var kind = "other"
    var status = ""
    var content: List<ToolContent> = emptyList()
    var locations: List<String> = emptyList()
    var rawInput: JsonElement? = null
    var rawOutput: JsonElement? = null
    var autoApproved = false
    var name: String? = null
    // The bridge's notes on the tool (`_meta.leash.tool`, over everything the agent sent for it): its diffs' +/- line
    // counts, the file it changed, whether it wrote that file from nothing, whether it ran a git commit.
    var diffAdds = 0
    var diffDels = 0
    var editedPath: String? = null
    var created = false
    var commit = false

    val isUnfinished: Boolean get() = status == "in_progress" || status == "pending" || status.isEmpty()

    val isStepsTool: Boolean
        get() {
            val n = (name ?: "").lowercase()
            return "update_steps" in n || "update_plan" in n || "todo" in n
        }

    val checklist: List<ChecklistStep>
        get() {
            val r = rawInput ?: return emptyList()
            var arr: List<JsonElement>? = null
            for (k in listOf("steps", "Steps", "items", "Items", "todos", "Todos", "tasks", "Tasks", "plan", "Plan")) {
                r[k].array?.let { arr = it; break }
            }
            if (arr == null) arr = r.obj?.values?.firstOrNull { it.array != null }?.array
            if (arr == null) {
                val s = r["steps"].string ?: r["Steps"].string
                if (s != null) arr = runCatching { parseJson(s) }.getOrNull().array
            }
            val out = mutableListOf<ChecklistStep>()
            (arr ?: emptyList()).forEachIndexed { i, e ->
                val str = e.string
                if (str != null) { out += ChecklistStep(i, str, "pending"); return@forEachIndexed }
                var title: String? = null
                for (k in listOf("title", "Title", "name", "Name", "description", "Description", "step", "Step", "content", "Content", "text", "summary", "Summary")) {
                    val s = e[k].string
                    if (!s.isNullOrEmpty()) { title = s; break }
                }
                if (title == null) return@forEachIndexed
                var status = "pending"
                for (k in listOf("status", "Status", "state", "State")) {
                    e[k].string?.let { status = ChecklistStep.normalize(it); break }
                }
                if (e["done"].bool == true || e["completed"].bool == true || e["Done"].bool == true) status = "completed"
                out += ChecklistStep(i, title, status)
            }
            return out
        }

    /** A request's `toolCall` on its own (approval trays, notifications): its notes read from it. */
    fun apply(u: JsonElement) = apply(u, leashMetaOrNull(u))

    /** One of the tool's events, with the `_meta.leash` its store already read ([leashMetaOf]). */
    fun apply(u: JsonElement, leash: LeashMeta?) {
        u["name"].string?.let { name = it }
        u["title"].string?.takeIf { it.isNotEmpty() }?.let { title = it; asked = false }
        val q = (u["args"] ?: u["rawInput"])["questions"][0]["question"].string
        val summary = u["args"]["toolSummary"].string
        if (name == "ask_question" && q != null) { title = q; asked = true }
        else if (!summary.isNullOrEmpty()) { title = summary; asked = false }
        else if (title == "Tool" && u["name"].string != null) title = capitalizedWords(u["name"].string!!.replace("_", " "))
        if (rawInput == null) u["args"]?.takeIf { !it.isJsonNull }?.let { rawInput = it }
        u["kind"].string?.let { kind = it }
        u["status"].string?.let { status = it }
        u["content"].array?.let { c -> content = c.mapNotNull(::parseContent) }
        leash?.tool?.let { n ->
            diffAdds = n.adds.toInt()
            diffDels = n.dels.toInt()
            editedPath = n.editedPath
            created = n.created
            commit = n.commit
        }
        u["locations"].array?.let { l ->
            locations = l.mapNotNull { loc ->
                val p = loc["path"].string ?: return@mapNotNull null
                val line = loc["line"].int
                if (line != null) "$p:$line" else p
            }
        }
        u["rawInput"]?.takeIf { !it.isJsonNull }?.let { rawInput = it }
        u["rawOutput"]?.takeIf { !it.isJsonNull }?.let { rawOutput = it }
    }

    val images: List<ChatImage> get() = content.mapNotNull { (it as? ToolContent.Image)?.image }
    val firstDiff: ToolContent.Diff? get() = content.firstOrNull { it is ToolContent.Diff } as ToolContent.Diff?
    val diffs: List<ToolContent.Diff> get() = content.filterIsInstance<ToolContent.Diff>()

    val commandPreview: String?
        get() {
            val r = rawInput ?: return null
            for (k in listOf("command", "CommandLine", "cmd", "commandLine", "code", "query", "url", "path", "file_path", "AbsolutePath", "pattern")) {
                val s = r[k].string
                if (!s.isNullOrEmpty()) return s
            }
            return null
        }

    companion object {
        fun parseContent(c: JsonElement): ToolContent? = when (c["type"].string) {
            "diff" -> ToolContent.Diff(c["path"].string ?: "", c["oldText"].string, c["newText"].string ?: "")
            "terminal" -> ToolContent.Terminal(c["terminalId"].string ?: "")
            "content" -> {
                val b = c["content"]
                if (b["type"].string == "text" && b["text"].string != null) ToolContent.Text(b["text"].string!!)
                else if (b["type"].string == "image") ChatImage.parse(b)?.let { ToolContent.Image(it) }
                else b["resource"]["text"].string?.let { ToolContent.Text(it) }
            }
            else -> null
        }
    }
}

fun decodeBase64(s: String): ByteArray? = Base64Codec.decodeOrNull(s)
