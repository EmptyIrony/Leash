package dev.leash.personal.ui.welcome

import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

class SloganEngineTest {
    private fun ctx(hour: Int, day: Int = 3, battery: BatteryState? = null, pending: Int = 0, working: Int = 0, online: Int = 1, project: String? = null) =
        SloganContext(hour, 7, day, online, working, pending, project, battery)

    @Test fun timeOfDayAndWeekdayPickTheirLines() {
        assertEquals(listOf(SloganKind.LateNight1, SloganKind.LateNight2, SloganKind.LateNight3), SloganEngine.candidates(ctx(3)).map { it.kind })
        assertEquals(listOf(SloganKind.Afternoon1, SloganKind.Afternoon2, SloganKind.Afternoon3, SloganKind.Friday), SloganEngine.candidates(ctx(15, day = 5)).map { it.kind })
        assertTrue(SloganKind.Weekend in SloganEngine.candidates(ctx(10, day = 7)).map { it.kind })
        assertTrue(SloganKind.Monday in SloganEngine.candidates(ctx(9, day = 1)).map { it.kind })
        assertEquals(Slogan(SloganKind.Dawn2, hour = 6, minute = 7), SloganEngine.candidates(ctx(6))[1])
    }

    @Test fun batteryAndActivityAddTheirs() {
        val pool = SloganEngine.candidates(ctx(12, battery = BatteryState(15, false), pending = 2, working = 1, online = 3, project = "Leash"))
        assertEquals(
            listOf(Slogan(SloganKind.BatteryLow, 15), Slogan(SloganKind.Pending, 2), Slogan(SloganKind.Working, 1), Slogan(SloganKind.RecentProject, project = "Leash"), Slogan(SloganKind.AllOnline, 3)),
            pool.take(5).map { it.copy(hour = 0, minute = 0) },
        )
        assertTrue(SloganEngine.candidates(ctx(12, battery = BatteryState(97, true))).any { it.kind == SloganKind.BatteryFull })
        assertTrue(SloganEngine.candidates(ctx(12, battery = BatteryState(50, false))).none { it.kind.badge == SloganBadge.Battery })
    }

    @Test fun aNewPickAvoidsTheLastOne() {
        val pool = SloganEngine.candidates(ctx(20))
        repeat(20) { seed ->
            assertNotEquals(pool[0], SloganEngine.pick(pool, pool[0], forceNew = true, random = Random(seed)))
        }
        assertEquals(pool[0], SloganEngine.pick(pool.take(1), pool[0], forceNew = true))
        assertEquals(null, SloganEngine.pick(emptyList(), null, forceNew = false))
    }
}
