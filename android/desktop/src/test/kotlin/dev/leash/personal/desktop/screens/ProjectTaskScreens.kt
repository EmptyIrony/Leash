package dev.leash.personal.desktop.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.snapshotFlow
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.projects.ProjectHandoffDraft
import dev.leash.personal.desktop.projects.ProjectTaskBridge
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.first

/** A task's page with the hand-over open over it. */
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
