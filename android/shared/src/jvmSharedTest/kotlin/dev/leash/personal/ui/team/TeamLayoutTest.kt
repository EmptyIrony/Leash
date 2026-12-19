package dev.leash.personal.ui.team

import dev.leash.personal.core.ActivityGroup
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.LiveAction
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.StepSegment
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.team.TeamEntry
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TeamLayoutTest {
    @Test fun theTurnTimerShowsHoursOnlyPastAnHour() {
        assertEquals("0:00", teamElapsedTimer(10_000, 9_000))
        assertEquals("0:07", teamElapsedTimer(0, 7_400))
        assertEquals("4:05", teamElapsedTimer(0, 245_000))
        assertEquals("59:59", teamElapsedTimer(0, 3_599_000))
        assertEquals("1:02:03", teamElapsedTimer(0, 3_723_000))
        assertEquals("27:00:00", teamElapsedTimer(0, 27L * 3_600_000))
    }

    @Test fun theRelayTrailEndsWithTheHolder() {
        assertEquals(listOf("agy", "codex", "claude"), teamRelayTrail(listOf("agy", "claude", "codex"), "claude"))
        assertEquals(listOf("agy", "claude"), teamRelayTrail(listOf("agy", "claude"), null))
        assertEquals(listOf("codex"), teamRelayTrail(emptyList(), "codex"))
    }

    @Test fun theTimelineEndsWithTheNoteBeingWrittenOrTheHolderAtWork() {
        val entry = TeamEntry("e1", 0, TeamEntry.Kind.Event(agent = null, text = "x"))
        val base = TeamThread(id = "t", title = "T", holder = "claude", entries = listOf(entry), heldSinceMs = 0)
        assertEquals(listOf("e1"), teamTimelineRows(base).map { it.key })
        assertEquals(listOf("e1", "timeline.working"), teamTimelineRows(base.copy(running = true)).map { it.key })
        val writing = base.copy(running = true, handoff = TeamHandoff.Writing(from = "agy", question = "q"))
        assertEquals(TeamTimelineRow.Writing("agy"), teamTimelineRows(writing).last())
        assertEquals(emptyList<TeamTimelineRow>(), teamTimelineRows(base.copy(entries = emptyList(), holder = null, running = true)))
    }

    private fun user(text: String) = DisplayItem.User(MessageItem(MessageItem.Role.User, text, null))
    private fun answer(text: String) = DisplayItem.Answer(MessageItem(MessageItem.Role.Agent, text, null))
    private fun thought(text: String) = DisplayItem.Thought(MessageItem(MessageItem.Role.Thought, text, null))

    @Test fun theLiveStepIsTheLatestActionOrLineAfterYourMessage() {
        val running = DisplayItem.Segment(StepSegment(randomUuid(), emptyList(), LiveAction.Running("npm test")))
        assertEquals(TeamLiveStep.Action(LiveAction.Running("npm test")), teamLiveStep(listOf(user("go"), answer("old"), running), false))
        // a finished segment says nothing; the answer above it does
        val done = DisplayItem.Segment(StepSegment(randomUuid(), emptyList(), null))
        assertEquals(TeamLiveStep.Line("Now the tests"), teamLiveStep(listOf(user("go"), answer("Looking.\n  Now the tests  \n\n"), done), false))
        // a live activity group: its action (Thinking with no steps yet)
        val live = DisplayItem.Activity(ActivityGroup(randomUuid()).apply { this.live = true })
        assertEquals(TeamLiveStep.Action(LiveAction.Thinking), teamLiveStep(listOf(user("go"), live), false))
        // an idle group and a blank answer are skipped; a thought's last line, translated when asked
        val idle = DisplayItem.Activity(ActivityGroup(randomUuid()))
        val t = MessageItem(MessageItem.Role.Thought, "Planning\nChecking the build", null).apply {
            translatedText = "正在检查构建"
            translatedSource = "Planning\nChecking the build"
        }
        assertEquals(TeamLiveStep.Line("Checking the build"), teamLiveStep(listOf(DisplayItem.Thought(t), idle, answer("  ")), false))
        assertEquals(TeamLiveStep.Line("正在检查构建"), teamLiveStep(listOf(DisplayItem.Thought(t), idle), true))
        // nothing after your message yet
        assertNull(teamLiveStep(listOf(thought("earlier"), user("go")), false))
        assertNull(teamLiveStep(emptyList(), false))
    }
}
