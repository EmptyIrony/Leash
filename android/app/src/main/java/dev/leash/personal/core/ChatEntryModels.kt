package dev.leash.personal.core

import java.util.UUID
import kotlinx.serialization.json.JsonElement

// Transcript item models, ported from ios Core/Chat/ChatEntryModels.swift. Items are mutable classes
// (streaming edits in place); ChatStore bumps its version after every change so the UI re-reads them.

/** A second stable id from an entry's own, for a row built around it (a group, a segment), so the two never collide. */
fun UUID.derived(salt: Int): UUID = UUID(mostSignificantBits, leastSignificantBits xor salt.toLong())

enum class DurationUnit { Day, Hour, Minute, Second }

/** One unit of a duration, e.g. 3 minutes. */
data class DurationPart(val unit: DurationUnit, val value: Long)

/**
 * A duration as its largest [maxUnits] consecutive units, zero ones left out ("1m 3s", "42s", "1h 5m"; 1 h 0 m 5 s is just
 * "1h"), like iOS's narrow duration. The words and their order come from resources: see ui/chat/Format.kt.
 */
fun durationParts(seconds: Double, maxUnits: Int = 2): List<DurationPart> {
    val s = maxOf(0L, Math.round(seconds))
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

        private fun percentDecode(s: String): String {
            if ('%' !in s) return s
            val bytes = java.io.ByteArrayOutputStream()
            var i = 0
            while (i < s.length) {
                val c = s[i]
                if (c == '%' && i + 2 < s.length) {
                    val v = s.substring(i + 1, i + 3).toIntOrNull(16)
                    if (v != null) { bytes.write(v); i += 3; continue }
                }
                bytes.write(c.toString().toByteArray(Charsets.UTF_8))
                i++
            }
            return String(bytes.toByteArray(), Charsets.UTF_8)
        }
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

    val id: UUID = UUID.randomUUID()
    val images = mutableListOf<ChatImage>()
    val files = mutableListOf<FileRef>()
    var firstSeq: Int? = null
    var synthetic = false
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

data class UndoPreview(
    val supported: Boolean,
    val mode: String,
    val promptText: String,
    val turnIndex: Int,
    val turnsRemoved: Int,
    val canRevertFiles: Boolean,
    val changedFileCount: Int,
    val changedFiles: List<String>,
    val headChanged: Boolean,
    val fileRevertUnavailableReason: String?,
    val reason: String?,
) {
    companion object {
        fun parse(j: JsonElement): UndoPreview = UndoPreview(
            supported = j["supported"].bool == true,
            mode = j["mode"].string ?: "",
            promptText = j["promptText"].string ?: "",
            turnIndex = j["turnIndex"].int ?: 0,
            turnsRemoved = j["turnsRemoved"].int ?: 0,
            canRevertFiles = j["canRevertFiles"].bool == true,
            changedFileCount = j["changedFileCount"].int ?: 0,
            changedFiles = (j["changedFiles"].array ?: emptyList()).mapNotNull { it.string },
            headChanged = j["headChanged"].bool == true,
            fileRevertUnavailableReason = j["fileRevertUnavailableReason"].string,
            reason = j["reason"].string,
        )
    }
}

data class UndoResult(
    val mode: String,
    val sessionId: String,
    val newSessionId: String?,
    val promptText: String,
    val filesReverted: Boolean,
    val revertedFileCount: Int,
) {
    companion object {
        fun parse(j: JsonElement): UndoResult = UndoResult(
            mode = j["mode"].string ?: "",
            sessionId = j["sessionId"].string ?: "",
            newSessionId = j["newSessionId"].string?.takeIf { it.isNotEmpty() },
            promptText = j["promptText"].string ?: "",
            filesReverted = j["filesReverted"].bool == true,
            revertedFileCount = j["revertedFileCount"].int ?: 0,
        )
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
    val id: UUID = UUID.randomUUID()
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
    var diffAdds = 0
    var diffDels = 0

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

    fun apply(u: JsonElement) {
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
        u["content"].array?.let { c ->
            content = c.mapNotNull(::parseContent)
            val blocks = diffs
            var add = 0
            var del = 0
            for (d in blocks) { val s = LineDiff.stats(LineDiff.compute(d.old, d.new)); add += s.first; del += s.second }
            diffAdds = add
            diffDels = del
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

    val editedPath: String?
        get() {
            firstDiff?.path?.takeIf { it.isNotEmpty() }?.let { return it }
            val l = locations.firstOrNull() ?: return null
            return l.replace(Regex(""":\d+$"""), "")
        }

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
                if (b["type"].string == "text" && b["text"].string != null) ToolContent.Text(stripCommandPreamble(b["text"].string!!))
                else if (b["type"].string == "image") ChatImage.parse(b)?.let { ToolContent.Image(it) }
                else b["resource"]["text"].string?.let { ToolContent.Text(it) }
            }
            else -> null
        }

        fun stripCommandPreamble(t: String): String {
            if (!t.startsWith("Created At:")) return t
            val marker = "Command output:\n"
            val at = t.indexOf(marker)
            if (at < 0) return t
            val exit = Regex("Command exited with code [0-9]+").find(t)?.value
            val body = t.substring(at + marker.length).replace("\r\n", "\n")
            if (exit != null && !exit.endsWith(" 0")) return "[" + exit + "]\n" + body
            return body
        }
    }
}

fun decodeBase64(s: String): ByteArray? = runCatching { java.util.Base64.getDecoder().decode(s) }.getOrNull()
