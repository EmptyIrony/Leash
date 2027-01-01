package dev.leash.personal.desktop.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.snapshotFlow
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.Settings
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.chat.DeskAttachment
import dev.leash.personal.desktop.projects.ProjectHandoffDraft
import dev.leash.personal.desktop.projects.ProjectTaskBridge
import dev.leash.personal.desktop.projects.ReplyAttachments
import dev.leash.personal.desktop.projects.ReplyPicture
import dev.leash.personal.desktop.projects.SentProjectReply
import java.awt.Color
import java.awt.GradientPaint
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.io.File
import javax.imageio.ImageIO
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.first

/** A task's page with the hand-over open over it, or with pictures and files in its reply. */
internal object ProjectTaskScreens {
    fun shell(scope: CoroutineScope): DesktopShell {
        val at = ProjectTaskBridge.AT
        val bridge = ProjectTaskBridge(scope, listOf(ProjectTaskBridge.task("t1", "给解析器补上错误恢复"))).apply {
            entries["t1"] = listOf(
                ProjectEntry("e2", at, ProjectEntryKind.Agent, agent = "claude", text = "出错后能继续往下解析了，测试还差两个。"),
                ProjectEntry("e1", at - 1_800_000L, ProjectEntryKind.Brief, text = "解析器遇到第一个错误就停。让它跳过坏的那一行，接着往下读。"),
            )
            answers["projects/taskHandoff"] = { throw ProjectTaskBridge.refused(CallFailure.NeedsFolder) }
        }
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), realLink = bridge, demoLink = { bridge })
        return DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json"))
    }

    /** A picture and two files in the reply; above it, one that is on its way. */
    @Composable
    fun Reply(shell: DesktopShell) {
        LaunchedEffect(Unit) {
            val drafts = shell.projectDrafts("p1")
            drafts.openTask("t1", openReply = true)
            drafts.replies["t1"] = "按截图里的样子改，样例在这两个文件里。"
            if (drafts.attachments("t1").isEmpty) {
                drafts.attach("t1", ReplyAttachments(listOf(ReplyPicture(screenshot())), listOf(file("错误样例.txt", 2_400), file("parser-trace.log", 184_000))))
                drafts.sentReplies["t1"] = listOf(SentProjectReply("s1", "先看这几张图。", ProjectTaskBridge.AT, attachments = 3))
            }
        }
        DesktopRoot(shell)
    }

    private fun file(name: String, size: Int) = DeskAttachment.Upload(PendingFile(name, ByteArray(size)))

    /** A drawn window with a few lines, as JPEG. */
    private fun screenshot(): ByteArray {
        val image = BufferedImage(320, 240, BufferedImage.TYPE_INT_RGB)
        val g = image.createGraphics()
        g.paint = GradientPaint(0f, 0f, Color(0x5B5BD6), 320f, 240f, Color(0x7CC6D6))
        g.fillRect(0, 0, 320, 240)
        g.color = Color.WHITE
        g.fillRoundRect(40, 40, 240, 160, 16, 16)
        g.color = Color(0xC9CDD8)
        for (i in 0..4) g.fillRect(60, 64 + i * 26, 200 - i * 28, 10)
        g.dispose()
        return ByteArrayOutputStream().also { ImageIO.write(image, "jpg", it) }.toByteArray()
    }

    @Composable
    fun Handoff(shell: DesktopShell, needsFolder: Boolean) {
        LaunchedEffect(Unit) {
            val drafts = shell.projectDrafts("p1")
            drafts.openTask("t1")
            val draft = ProjectHandoffDraft("t1")
            drafts.handoff = draft
            if (needsFolder) {
                draft.question = "把剩下的两个测试补完，再跑一遍全部测试。"
                snapshotFlow { draft.target }.first { it != null }
                draft.go(shell, drafts, "p1")
            }
        }
        DesktopRoot(shell)
    }
}
