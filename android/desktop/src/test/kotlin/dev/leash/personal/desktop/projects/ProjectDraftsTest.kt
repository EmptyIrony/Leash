package dev.leash.personal.desktop.projects

import dev.leash.personal.core.protocol.ProjectTaskDetail
import dev.leash.personal.desktop.screens.ProjectScreens
import org.junit.Assert.assertEquals
import org.junit.Test

class ProjectDraftsTest {
    @Test fun onlyTheTasksLookedAtLastKeepTheirRecord() {
        val detail = ProjectTaskDetail(ProjectScreens.sampleProject().tasks.first(), emptyList())
        val drafts = ProjectDrafts()
        repeat(KEPT_DETAILS) { drafts.keepDetail("t$it", detail) }
        drafts.keepDetail("t0", detail)   // loaded again: the latest now
        drafts.keepDetail("new", detail)
        assertEquals((listOf("t0", "new") + (2..<KEPT_DETAILS).map { "t$it" }).toSet(), drafts.details.keys.toSet())
    }
}
