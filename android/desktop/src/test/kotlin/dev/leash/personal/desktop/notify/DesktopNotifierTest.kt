package dev.leash.personal.desktop.notify

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

@OptIn(ExperimentalCoroutinesApi::class)
class DesktopNotifierTest {
    /** Action Center as Windows keeps it: one toast per group and tag. */
    private class FakeToasts : NativeToasts {
        val shown = LinkedHashMap<Pair<ToastGroup, String>, String>()
        var setting = ToastSetting.Enabled
        var broken = false
        override fun setting() = setting
        override fun show(toast: ToastContent) {
            if (broken) throw HResultException("Show", 0x80070005.toInt())
            shown[toast.group to toast.tag] = toast.title
        }
        override fun remove(group: ToastGroup, tag: String) { shown.remove(group to tag) }
        override fun tags(group: ToastGroup) = shown.keys.filter { it.first == group }.map { it.second }
        override fun clear() = shown.clear()
    }

    private class Rig(scope: TestScope) {
        val native = FakeToasts()
        val balloons = mutableListOf<String>()
        val logs = mutableListOf<String>()
        val notifier = DesktopNotifier(scope.backgroundScope, StandardTestDispatcher(scope.testScheduler), { balloons += it.title }, { logs += it })
    }

    private fun toast(group: ToastGroup, id: String, title: String) = ToastContent(group, ToastContent.tag(id), title, null, null, "leash://open")

    private fun DesktopNotifier.show(group: ToastGroup, id: String, title: String) = show { toast(group, id, title) }

    @Test
    fun aNewerOneReplacesTheOlderOfTheSameThing() = runTest {
        val r = Rig(this)
        r.notifier.start { r.native }
        r.notifier.show(ToastGroup.TurnEnd, "s1", "first")
        r.notifier.show(ToastGroup.TurnEnd, "s1", "second")
        r.notifier.show(ToastGroup.Request, "s1", "a request")
        runCurrent()
        assertEquals(listOf("second", "a request"), r.native.shown.values.toList())
        assertTrue(r.balloons.isEmpty() && r.logs.isEmpty())
    }

    @Test
    fun aRequestAnsweredWhileItsToastIsWordedLeavesNone() = runTest {
        val r = Rig(this)
        val words = CompletableDeferred<String>()
        r.notifier.start { r.native }
        r.notifier.show { toast(ToastGroup.Request, "k", words.await()) }
        r.notifier.remove(ToastGroup.Request, "k")
        runCurrent()
        words.complete("late")
        runCurrent()
        assertTrue(r.native.shown.isEmpty())
    }

    @Test
    fun onlyWaitingRequestsStayAfterAReconnect() = runTest {
        val r = Rig(this)
        val long = "k".repeat(100)
        r.notifier.start { r.native }
        r.notifier.show(ToastGroup.Request, "gone", "gone")
        r.notifier.show(ToastGroup.Request, long, "waiting")
        r.notifier.show(ToastGroup.TurnEnd, "s1", "finished")
        r.notifier.keepOnly(ToastGroup.Request, setOf(long))
        runCurrent()
        assertEquals(listOf("waiting", "finished"), r.native.shown.values.toList())
        r.notifier.clear()
        runCurrent()
        assertTrue(r.native.shown.isEmpty())
    }

    @Test
    fun withoutNativeToastsTheTrayStandsInAndItIsSaidOnce() = runTest {
        val r = Rig(this)
        r.notifier.start { throw UnsatisfiedLinkError("combase") }
        r.notifier.show(ToastGroup.Request, "a", "one")
        r.notifier.show(ToastGroup.Request, "b", "two")
        r.notifier.remove(ToastGroup.Request, "a")
        runCurrent()
        assertEquals(listOf("one", "two"), r.balloons)
        assertEquals(1, r.logs.size)
    }

    @Test
    fun aFailedCallFallsBackForThatOneOnly() = runTest {
        val r = Rig(this)
        r.notifier.start { r.native }
        r.native.broken = true
        r.notifier.show(ToastGroup.Request, "a", "one")
        runCurrent()
        r.native.broken = false
        r.notifier.show(ToastGroup.Request, "b", "two")
        runCurrent()
        assertEquals(listOf("one"), r.balloons)
        assertEquals(listOf("two"), r.native.shown.values.toList())
        assertEquals(1, r.logs.size)
    }

    @Test
    fun aPolicyFallsBackButTheUsersOwnChoiceDoesNot() = runTest {
        val r = Rig(this)
        r.notifier.start { r.native }
        r.native.setting = ToastSetting.Unavailable
        r.notifier.show(ToastGroup.Request, "a", "policy")
        runCurrent()
        assertFalse(r.notifier.offByUser.value)
        r.native.setting = ToastSetting.OffByUser
        r.notifier.show(ToastGroup.Request, "b", "switched off")
        runCurrent()
        assertTrue(r.notifier.offByUser.value)
        r.native.setting = ToastSetting.Enabled
        r.notifier.refresh()
        runCurrent()
        assertFalse(r.notifier.offByUser.value)
        assertEquals(listOf("policy"), r.balloons)
        assertTrue(r.native.shown.isEmpty())
    }

    @Test
    fun theSwitchInWindowsIsFollowedOnEachLook() = runTest {
        val r = Rig(this)
        val seen = mutableListOf<Boolean>()
        backgroundScope.launch { r.notifier.offByUser.collect { seen += it } }
        r.native.setting = ToastSetting.OffByUser
        r.notifier.start { r.native }
        runCurrent()
        assertEquals(listOf(false, true), seen, "switched off before the app started")
        r.notifier.refresh()
        runCurrent()
        assertEquals(listOf(false, true), seen, "nothing new, nothing said")
        r.native.setting = ToastSetting.Enabled
        r.notifier.refresh()
        runCurrent()
        assertEquals(listOf(false, true, false), seen)
    }

    @Test
    fun aDemoRunUsesTheTrayWithoutAWord() = runTest {
        val r = Rig(this)
        r.notifier.start(null)
        r.notifier.show(ToastGroup.TurnEnd, "s", "finished")
        runCurrent()
        assertEquals(listOf("finished"), r.balloons)
        assertTrue(r.logs.isEmpty())
    }
}
