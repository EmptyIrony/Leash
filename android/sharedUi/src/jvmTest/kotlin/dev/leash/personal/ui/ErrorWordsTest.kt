package dev.leash.personal.ui

import dev.leash.personal.core.Issue
import dev.leash.personal.core.Problem
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.LockHolder
import dev.leash.personal.ui.components.ErrorWords
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Test
import org.w3c.dom.Element

/** The error wording reads exactly strings_errors.xml and fills its templates as stringResource does. */
class ErrorWordsTest {
    private fun texts(dir: String): Map<String, String> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/commonMain/composeResources/$dir/strings_errors.xml")).documentElement
        return (0 until doc.childNodes.length).mapNotNull { doc.childNodes.item(it) as? Element }
            .associate { it.getAttribute("name") to it.textContent }
    }

    private fun words(dir: String): ErrorWords {
        val t = texts(dir)
        return ErrorWords(ErrorWords.keys.associateWith { t.getValue(it.key) })
    }

    @Test fun keysAreTheWholeFile() {
        assertEquals(texts("values").keys, ErrorWords.keys.map { it.key }.toSet())
    }

    @Test fun issuesAndCallsAreWordedWithTheirDetails() {
        val en = words("values")
        assertEquals("Connection closed by the bridge (1006)", en.problemText(Problem("closed", Issue.ClosedByBridge, "1006")))
        assertEquals("This conversation is busy in Claude Code in a terminal. Wait until it finishes.",
            en.problemText(Problem("locked", call = CallProblem(CallFailure.LockedElsewhere, holder = LockHolder(entrypoint = "cli")))))
        assertEquals("Codex is not running.", en.problemText(Problem("x", call = CallProblem(CallFailure.AgentNotReady, agent = "codex"), agentName = "Codex")))
        assertEquals("The worktree has work that is not merged yet.", en.problemText(Problem("x", call = CallProblem(CallFailure.WorktreeUnmerged))))
        assertEquals("A command is still running in the worktree: npm run watch. Stop it or wait for it.",
            en.problemText(Problem("x", call = CallProblem(CallFailure.CommandRunning, command = "npm run watch"))))
        assertEquals("Leash on that computer does not let agents work in /Users/me/app yet. Add the folder there in Settings › Local › Allowed Folders.",
            en.problemText(Problem("x", call = CallProblem(CallFailure.WorkspaceFolderNotAllowed, path = "/Users/me/app"))))
        assertEquals("Leash on that computer does not let agents work in this folder yet. Add the folder there in Settings › Local › Allowed Folders.",
            en.problemText(Problem("x", call = CallProblem(CallFailure.WorkspaceFolderNotAllowed))))
        assertEquals("Leash on that computer does not let agents work in this folder yet. Add the folder there in Settings › Local › Allowed Folders.",
            en.problemText(Problem("x", call = CallProblem(CallFailure.WorkspaceFolderNotAllowed, path = ""))))
        assertEquals("plain words", en.problemText(Problem("plain words")))
        val zh = words("values-zh-rCN")
        assertEquals("那台电脑上的 Leash 尚未允许 Agent 在 /Users/me/app 中工作。请在那里的“设置 › 本机 › 允许访问的文件夹”中添加。",
            zh.problemText(Problem("x", call = CallProblem(CallFailure.WorkspaceFolderNotAllowed, path = "/Users/me/app"))))
        assertEquals("那台电脑上的 Leash 尚未允许 Agent 在这个文件夹中工作。请在那里的“设置 › 本机 › 允许访问的文件夹”中添加。",
            zh.problemText(Problem("x", call = CallProblem(CallFailure.WorkspaceFolderNotAllowed))))
        assertEquals(texts("values-zh-rCN").getValue("issue_closed_by_bridge"), zh.linkText("closed", Issue.ClosedByBridge, null))
        assertEquals("a system reason", en.linkText("a system reason", null, null))
    }
}
