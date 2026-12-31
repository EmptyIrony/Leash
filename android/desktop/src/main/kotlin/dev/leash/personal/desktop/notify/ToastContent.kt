package dev.leash.personal.desktop.notify

import dev.leash.personal.core.LeashLink
import java.security.MessageDigest

/** What a toast is about: with the tag, the name Windows knows it by. A newer toast of the same name replaces the older one. */
internal enum class ToastGroup(val id: String) { Request("req"), TurnEnd("end") }

/** One notification: its words ([subtitle] and [body] when there are any) and the leash:// link a click hands back ([launch]). */
internal data class ToastContent(
    val group: ToastGroup,
    val tag: String,
    val title: String,
    val subtitle: String?,
    val body: String?,
    val launch: String,
) {
    /** The toast's XML (ToastGeneric), its texts cut well inside Windows' 5 KB payload; the banner shows a few lines of them. */
    fun xml(): String = buildString {
        append("<toast launch=\"").append(escape(launch)).append("\"><visual><binding template=\"ToastGeneric\">")
        for (line in listOf(cut(title, TITLE_MAX), subtitle?.let { cut(it, TITLE_MAX) }, body?.let { cut(it, BODY_MAX) })) {
            if (!line.isNullOrBlank()) append("<text>").append(escape(line)).append("</text>")
        }
        append("</binding></visual></toast>")
    }

    companion object {
        private const val TITLE_MAX = 120
        private const val BODY_MAX = 400
        private const val TAG_MAX = 64

        /** A request key or conversation id as a toast's tag: Windows takes at most 64 characters, a longer one goes in as its hash. */
        fun tag(id: String): String =
            if (id.length <= TAG_MAX) id
            else MessageDigest.getInstance("SHA-256").digest(id.toByteArray()).joinToString("") { "%02x".format(it) }

        /** At most [max] characters with an ellipsis, never half of a surrogate pair. */
        fun cut(text: String, max: Int): String {
            if (text.length <= max) return text
            val end = if (text[max - 2].isHighSurrogate()) max - 2 else max - 1
            return text.substring(0, end).trimEnd() + "…"
        }

        /** Text for an XML element or attribute; characters XML 1.0 has no way to write are left out. */
        fun escape(text: String): String = buildString(text.length) {
            var i = 0
            while (i < text.length) {
                val c = text.codePointAt(i)
                i += Character.charCount(c)
                when {
                    c == '&'.code -> append("&amp;")
                    c == '<'.code -> append("&lt;")
                    c == '>'.code -> append("&gt;")
                    c == '"'.code -> append("&quot;")
                    c == '\''.code -> append("&apos;")
                    c == 0x9 || c == 0xA || c == 0xD || c in 0x20..0xD7FF || c in 0xE000..0xFFFD || c > 0xFFFF -> appendCodePoint(c)
                }
            }
        }

        /** Where a click leads. Only places in the app: a toast never pairs, and anything unreadable just shows the window. */
        fun target(launch: String): LeashLink = when (val link = LeashLink.parse(launch)) {
            is LeashLink.Session, is LeashLink.Thread, is LeashLink.Project -> link
            else -> LeashLink.Open
        }
    }
}
