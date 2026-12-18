package dev.leash.personal.core.team

import dev.leash.personal.core.AppState
import dev.leash.personal.core.LeashLink
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TeamModelTest {

    @Test
    fun parsesThreadDeepLink() {
        val link = LeashLink.parse("leash://thread?id=thr-42")
        assertEquals(LeashLink.Thread("thr-42"), link)
    }

    @Test
    fun parsesLiveBoardMembersThreadsSchedulesAndCounts() {
        val raw = Json.parseToJsonElement(
            """
            {
              "members": [
                {"id": "claude", "label": "Claude Code", "state": "ready", "working": true, "home": "/Users/me"},
                {"id": "codex", "label": "Codex", "state": "ready", "working": false, "machine": "remote:box"}
              ],
              "threads": [
                {
                  "id": "t1",
                  "ref": "#12",
                  "title": "Fix race condition",
                  "holder": "claude",
                  "running": true,
                  "round": 2,
                  "participants": ["claude", "codex"],
                  "sessions": {"claude": "s-1"},
                  "entries": []
                },
                {
                  "id": "t2",
                  "title": "Review PR",
                  "holder": null,
                  "participants": [],
                  "sessions": {},
                  "entries": []
                }
              ],
              "done": [
                {"id": "t0", "title": "Ship release", "merged": true, "participants": ["codex"], "sessions": {}, "entries": []}
              ],
              "schedules": [
                {"id": "sc1", "agent": "codex", "title": "Nightly triage", "text": "Check CI", "cwd": "/repo", "time": "09:30", "days": [1,2,3,4,5], "enabled": true}
              ],
              "doneToday": 3,
              "autoLimit": 10
            }
            """.trimIndent(),
        )
        val board = TeamModelParsing.parseLiveBoard(raw, AppState(), isZh = false)
        assertEquals(2, board.members.size)
        assertTrue(board.member("codex")?.isRemote == true)
        assertEquals(TeamPresence.Working, board.presence("claude"))
        assertEquals(TeamPresence.Idle, board.presence("codex"))
        assertEquals(2, board.open.size)
        assertEquals(1, board.unassigned.size)
        assertEquals(1, board.needsYouCount)
        assertEquals(setOf("s-1"), board.activeSessionIds)
        assertEquals(1, board.done.size)
        assertEquals(3, board.doneToday)
        assertEquals(10, board.autoLimit)
        assertEquals(1, board.schedules.size)
        assertEquals(TeamRepeat.Weekdays, board.schedules.first().repeatRule)
    }

    @Test
    fun sampleBoardPopulatesAndStepsApplyCleanly() {
        val initial = SampleTeam.board()
        assertTrue(initial.members.isNotEmpty())
        assertTrue(initial.open.isNotEmpty())
        assertNotNull(SampleTeam.steps.firstOrNull())
        val stepped = SampleTeam.steps.first().apply(initial, 1_700_000_000_000L)
        assertTrue(stepped.members.isNotEmpty())
    }
}
