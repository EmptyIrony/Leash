package dev.leash.personal.desktop

import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_coord_requests_waiting
import dev.leash.personal.desktop.res.proj_files_count
import dev.leash.personal.desktop.res.proj_tasks_count
import dev.leash.personal.desktop.res.proj_tools_count
import dev.leash.personal.desktop.res.proj_turns_count
import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory
import kotlinx.coroutines.runBlocking
import org.jetbrains.compose.resources.getPluralString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/** The desktop's composeResources: every key in both languages, and nothing only Android's resource compiler understands. */
class DesktopStringsTest {
    private val root = File("src/main/composeResources")

    /** file name -> (key -> text) of one values directory */
    private fun values(dir: String): Map<String, Map<String, String>> =
        (File(root, dir).listFiles { f -> f.extension == "xml" } ?: emptyArray()).associate { f ->
            val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(f)
            val entries = mutableMapOf<String, String>()
            for (tag in listOf("string", "plurals", "string-array")) {
                val nodes = doc.getElementsByTagName(tag)
                for (i in 0 until nodes.length) {
                    val e = nodes.item(i) as Element
                    entries[tag + ":" + e.getAttribute("name")] = e.textContent
                }
            }
            f.name to entries
        }

    @Test fun everyKeyExistsInBothLanguages() {
        val en = values("values")
        val zh = values("values-zh-rCN")
        assertTrue("no desktop strings found under ${root.absolutePath}", en.isNotEmpty())
        assertEquals("string files", en.keys, zh.keys)
        for ((name, keys) in en) assertEquals("keys of $name", keys.keys, zh.getValue(name).keys)
    }

    @Test fun noAndroidOnlyFormatsOrEscapes() {
        val format = Regex("""%(\d+\$)?[-#+0,(]*\d*(\.\d+)?[a-zA-Z]""")
        val allowed = Regex("""%\d+\$[sd]""")
        for (dir in listOf("values", "values-zh-rCN")) for ((name, entries) in values(dir)) for ((key, text) in entries) {
            val where = "$dir/$name $key"
            format.findAll(text).forEach { assertTrue("$where: only %N\$s / %N\$d are replaced, not ${it.value}", allowed.matches(it.value)) }
            assertTrue("$where: %% is a plain % in composeResources", "%%" !in text)
            assertTrue("$where: no Android escapes", "\\'" !in text && "\\\"" !in text)
        }
    }

    @Test fun projectCountPluralsInEnglish() = runBlocking {
        val saved = Locale.getDefault()
        Locale.setDefault(Locale.US)
        try {
            assertEquals("1 file", getPluralString(Res.plurals.proj_files_count, 1, 1))
            assertEquals("2 files", getPluralString(Res.plurals.proj_files_count, 2, 2))
            assertEquals("1 task", getPluralString(Res.plurals.proj_tasks_count, 1, 1))
            assertEquals("2 tasks", getPluralString(Res.plurals.proj_tasks_count, 2, 2))
            assertEquals("1 turn", getPluralString(Res.plurals.proj_turns_count, 1, 1))
            assertEquals("2 turns", getPluralString(Res.plurals.proj_turns_count, 2, 2))
            assertEquals("1 tool", getPluralString(Res.plurals.proj_tools_count, 1, 1))
            assertEquals("2 tools", getPluralString(Res.plurals.proj_tools_count, 2, 2))
            assertEquals(
                "1 request is waiting in the coordinator’s conversation",
                getPluralString(Res.plurals.proj_coord_requests_waiting, 1, 1),
            )
            assertEquals(
                "2 requests are waiting in the coordinator’s conversation",
                getPluralString(Res.plurals.proj_coord_requests_waiting, 2, 2),
            )
        } finally {
            Locale.setDefault(saved)
        }
    }
}
