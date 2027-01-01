package dev.leash.personal.desktop.notify

import dev.leash.personal.core.LeashLink
import dev.leash.personal.core.NotificationContent
import javax.xml.parsers.DocumentBuilderFactory
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue
import org.w3c.dom.Element

class ToastContentTest {
    private fun toast(title: String = "Claude Code needs approval", subtitle: String? = null, body: String? = null, launch: String = "leash://open") =
        ToastContent(ToastGroup.Request, "k", title, subtitle, body, launch)

    private fun parse(xml: String): Element = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(xml.byteInputStream()).documentElement

    private fun Element.texts(): List<String> = getElementsByTagName("text").let { l -> List(l.length) { l.item(it).textContent } }

    @Test
    fun wordsAndLinkSurviveTheXml() {
        val launch = NotificationContent.link("s 1&\"<", "claude")
        val body = "Run <b>\"it's\"</b> && exit\n第二行 🎉"
        val root = parse(toast(title = "A & B", subtitle = "a < b", body = body, launch = launch).xml())
        assertEquals("toast", root.tagName)
        assertEquals(listOf("A & B", "a < b", body), root.texts())
        assertEquals(LeashLink.Session("s 1&\"<", "claude"), ToastContent.target(root.getAttribute("launch")))
    }

    @Test
    fun missingLinesAreLeftOut() {
        assertEquals(listOf("T"), parse(toast(title = "T", subtitle = null, body = "  ").xml()).texts())
    }

    @Test
    fun charactersXmlCannotCarryAreDropped() {
        // NUL, escape, a noncharacter and half of a surrogate pair
        val bad = "a" + 0.toChar() + "b" + 0x1B.toChar() + "[0mc" + 0xFFFE.toChar() + "d" + 0xD83D.toChar() + "e"
        assertEquals("ab[0mcde", ToastContent.escape(bad))
        assertEquals(listOf("ab[0mcde"), parse(toast(title = bad).xml()).texts())
    }

    @Test
    fun longTextIsCutBetweenCharacters() {
        assertEquals("abc", ToastContent.cut("abc", 3))
        assertEquals("ab…", ToastContent.cut("abcd", 3))
        assertEquals("a…", ToastContent.cut("a🎉bc", 3))
        val texts = parse(toast(title = "t".repeat(500), subtitle = "s".repeat(500), body = "&".repeat(5000)).xml()).texts()
        assertEquals(listOf(120, 120, 400), texts.map { it.length })
        assertTrue(toast(title = "审".repeat(500), subtitle = "\"".repeat(500), body = "\"".repeat(5000)).xml().toByteArray().size < 5000)
    }

    @Test
    fun aLongIdBecomesAStableTagWindowsAccepts() {
        assertEquals("claude:42", ToastContent.tag("claude:42"))
        val long = "x".repeat(65)
        assertEquals(64, ToastContent.tag(long).length)
        assertEquals(ToastContent.tag(long), ToastContent.tag(long))
        assertNotEquals(ToastContent.tag(long), ToastContent.tag(long + "y"))
    }

    @Test
    fun aClickOnlyLeadsToPlacesInTheApp() {
        assertEquals(LeashLink.Session("s1", null), ToastContent.target("leash://session?id=s1"))
        assertEquals(LeashLink.Thread("t1"), ToastContent.target("leash://thread?id=t1"))
        assertEquals(LeashLink.Project("p1", "t2"), ToastContent.target("leash://project?id=p1&task=t2"))
        assertEquals(LeashLink.Project("p1", null), ToastContent.target("leash://project?id=p1"))
        for (other in listOf("", "nonsense", "leash://open", "leash://session", "leash://project", "leash://pair?host=h&token=t")) {
            assertEquals(LeashLink.Open, ToastContent.target(other))
        }
    }
}
