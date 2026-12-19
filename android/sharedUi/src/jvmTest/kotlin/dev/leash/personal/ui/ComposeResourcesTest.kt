package dev.leash.personal.ui

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * The shared strings as Compose resources read them: every key in values exists in values-zh-rCN (and the reverse), and no
 * string keeps an Android-only format or escape (stringResource only fills %N$s / %N$d; it prints %%, %.1f and \' as they are).
 */
class ComposeResourcesTest {
    private val root = File("src/commonMain/composeResources")

    /** key -> its texts (a plural's items), over every values*.xml file of [dir]. */
    private fun strings(dir: String): Map<String, List<String>> {
        val files = File(root, dir).listFiles { f -> f.extension == "xml" }.orEmpty()
        assertTrue("no strings in $dir", files.isNotEmpty())
        val out = LinkedHashMap<String, List<String>>()
        val parser = DocumentBuilderFactory.newInstance().newDocumentBuilder()
        for (f in files.sortedBy { it.name }) {
            val res = parser.parse(f).documentElement
            for (i in 0 until res.childNodes.length) {
                val e = res.childNodes.item(i) as? Element ?: continue
                val name = e.getAttribute("name")
                val texts = when (e.tagName) {
                    "string" -> listOf(e.textContent)
                    "plurals", "string-array" -> (0 until e.getElementsByTagName("item").length).map { e.getElementsByTagName("item").item(it).textContent }
                    else -> error("${f.name}: unexpected <${e.tagName}>")
                }
                assertTrue("${f.name}: $name is defined twice in $dir", out.put("${e.tagName}/$name", texts) == null)
            }
        }
        return out
    }

    @Test fun everyKeyHasAChineseTranslationAndTheReverse() {
        val en = strings("values")
        val zh = strings("values-zh-rCN")
        assertEquals("keys only in values", emptySet<String>(), en.keys - zh.keys)
        assertEquals("keys only in values-zh-rCN", emptySet<String>(), zh.keys - en.keys)
    }

    @Test fun noAndroidOnlyFormatsOrEscapes() {
        val bad = listOf(
            Regex("%%") to "%% (write a plain %)",
            Regex("%(\\d+\\$)?[-#+0,(]*\\d*(\\.\\d+)?[a-zA-Z&&[^sd]]") to "a format other than %N\$s / %N\$d (format the number in Kotlin)",
            Regex("%[sd]") to "an unnumbered %s / %d (write %1\$s)",
            Regex("\\\\['\"@?]") to "an Android escape (write the plain character)",
        )
        val problems = mutableListOf<String>()
        for (dir in listOf("values", "values-zh-rCN")) {
            for ((key, texts) in strings(dir)) for (t in texts) for ((re, why) in bad) {
                if (re.containsMatchIn(t)) problems += "$dir/$key: \"$t\" has $why"
            }
        }
        assertEquals(emptyList<String>(), problems)
    }
}
