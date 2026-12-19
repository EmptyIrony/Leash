package dev.leash.personal.desktop

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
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
}
