package dev.leash.personal.desktop.translation

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class TermKeeperTest {
    private fun terms(text: String) = DeveloperTerms.find(text).map { text.substring(it) }

    @Test
    fun formsAndSpelling() {
        assertEquals(listOf("Race conditions", "mutexes"), terms("Race conditions need mutexes."))
        assertEquals(listOf("debounced", "Throttling", "rebasing", "Cherry-picked"), terms("It is debounced. Throttling helps, rebasing does not. Cherry-picked."))
        assertEquals(listOf("curly braces", "memoizes", "stashes"), terms("Two curly braces; it memoizes and stashes."))
        assertEquals(listOf("race-condition"), terms("a race-condition"))
    }

    @Test
    fun longestTermWins() {
        assertEquals(listOf("socket pool", "socket"), terms("The socket pool hands out a socket."))
        assertEquals(listOf("access token", "token"), terms("The access token is a token."))
        assertEquals(listOf("exponential backoff", "backoff"), terms("Exponential backoff is a backoff.").map { it.lowercase() })
    }

    @Test
    fun wholeWordsOutsideCode() {
        assertEquals(emptyList(), terms("socketed tokenized recommit rehook"))
        assertEquals(emptyList(), terms("src/hooks/hook.ts, socket.close(), callback(), my_token, --diff, token-based, LEASHCODE0TOKEN"))
        assertEquals(listOf("socket", "mutex"), terms("The socket's buffer needs a **mutex**."))
    }

    @Test
    fun everydayMeaningsAreLeftAlone() {
        for (text in listOf(
            "I'll commit to this approach.", "I'm committed to a stable API.", "a token of appreciation", "Let me hook up the button.", "I'll hook the button up.",
            "It hooks into the lifecycle.", "I promise to be short.", "the promise of a faster start", "This gives the project closure.",
            "We can build on this.", "First build the list.", "The page builds the list.", "features that build on this", "The user prompts the agent.",
            "A prompt reply would help.", "It's a race against time.", "We await the result.", "a fork in the road", "to prop up the layout", "the skeleton of the plan",
            "Let me branch out.",
        )) assertEquals(emptyList(), terms(text), text)
        assertEquals(listOf("commit", "commits", "hook", "promise", "build", "prompt", "race"), terms(
            "The commit to revert is one of two commits to check; the hook returns a promise, the build reads the prompt, and there is a race.",
        ))
        assertEquals(listOf("commit"), terms("I'll commit the fix."))
    }

    @Test
    fun termsComeBackWithTheirSpaces() {
        assertEquals("mutex 之外，callback 会等待 deadlock。", TermKeeper.restore("X1之外，X2 会等待X3 。", listOf("mutex", "callback", "deadlock")))
        assertEquals("一个 mock socket（见 diff）", TermKeeper.restore("一个X1 X2 (见X3)", listOf("mock", "socket", "diff")))
        assertEquals("mutex、socket 和 callback：都在。", TermKeeper.restore("X1、X2和X3: 都在。", listOf("mutex", "socket", "callback")))
        assertEquals("首先，rebase；然后 commit。", TermKeeper.restore("首先，X1; 然后X2.", listOf("rebase", "commit")))
        assertEquals("debounce, throttle (mutex) - diff", TermKeeper.restore("X1, X2 (X3) - X4", listOf("debounce", "throttle", "mutex", "diff")))
        assertEquals("LEASHCODE0TOKEN 的 hook 有 3 个 tokens", TermKeeper.restore("LEASHCODE0TOKEN 的X1有 3 个X2", listOf("hook", "tokens")))
    }

    @Test
    fun aTermThatIsNotThereExactlyOnceIsRefused() {
        assertNull(TermKeeper.restore("没有", listOf("mutex")))
        assertNull(TermKeeper.restore("X1和X1", listOf("mutex")))
        assertNull(TermKeeper.restore("X1和X1", listOf("mutex", "socket")))
        assertNull(TermKeeper.restore("X1和X10", listOf("mutex")))
        assertNull(TermKeeper.restore("X11", listOf("mutex")))
    }

    @Test
    fun plainTranslationWhereTermsGetLost() {
        val asked = ArrayList<String>()
        fun translate(text: String, vararg answers: String): String {
            asked.clear()
            return TermKeeper.translate(text) { asked += it; answers[asked.size - 1] }
        }
        assertEquals("mutex 已释放。", translate("The mutex is released.", "X1已释放。"))
        assertEquals(listOf("The X1 is released."), asked)
        assertEquals("互斥锁已释放。", translate("The mutex is released.", "已释放。", "互斥锁已释放。"))
        assertEquals(listOf("The X1 is released.", "The mutex is released."), asked)
        // a text with an "X1" of its own cannot be told from a stand-in
        assertEquals("X1芯片和插座", translate("the X1 chip and the socket", "X1芯片和插座"))
        assertEquals(listOf("the X1 chip and the socket"), asked)
        assertEquals("好。", translate("Fine.", "好。"))
    }
}
