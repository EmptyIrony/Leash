package dev.leash.personal.desktop.chat

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.ConfigChoice
import dev.leash.personal.core.ConfigOption
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.Settings
import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.chat.DraftKind
import java.io.File
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalComposeUiApi::class)
class DesktopComposerBarTest {

    private data class BarSnapshot(
        val widthDp: Int,
        val texts: List<Pair<String, Rect>>,
        val controls: Map<String, Rect>,
    ) {
        fun hasText(value: String): Boolean = texts.any { it.first == value }
        fun control(matching: (String) -> Boolean): Pair<String, Rect>? =
            controls.entries.firstOrNull { matching(it.key) }?.toPair()
    }

    private fun sampleState(connected: Boolean = true, withQuota: Boolean = true): AppState {
        val quotas = if (withQuota) {
            mapOf(
                "claude" to QuotaInfo(
                    planTier = "max",
                    fetchedAt = 0L,
                    pools = listOf(
                        QuotaPool(
                            id = "all",
                            label = "Claude",
                            countsInSummary = true,
                            buckets = listOf(
                                QuotaBucket(
                                    id = "5h",
                                    window = "5h",
                                    remainingFraction = 0.80,
                                    resetMs = null,
                                    baselineCapUsd = null,
                                ),
                            ),
                        ),
                    ),
                ),
            )
        } else {
            emptyMap()
        }
        return AppState(
            connection = if (connected) LinkState.Connected else LinkState.Idle,
            quotas = quotas,
        )
    }

    private fun sampleStore(withContext: Boolean = true): ChatStore = ChatStore("bar-test").apply {
        agent = "claude"
        configOptions = listOf(
            ConfigOption(
                id = "model",
                name = "Model",
                category = "model",
                type = "select",
                current = JsonPrimitive("default"),
                choices = listOf(ConfigChoice("default", "Default (recommended)", null, null)),
            ),
            ConfigOption(
                id = "thought_level",
                name = "Effort",
                category = "thought_level",
                type = "select",
                current = JsonPrimitive("high"),
                choices = listOf(ConfigChoice("high", "High", null, null)),
            ),
            ConfigOption(
                id = "mode",
                name = "Mode",
                category = "mode",
                type = "select",
                current = JsonPrimitive("auto"),
                choices = listOf(ConfigChoice("auto", "Auto", null, null)),
            ),
        )
        if (withContext) usage = 92_000 to 200_000
    }

    private fun <T> withBarScene(
        state: AppState,
        store: ChatStore,
        initialWidthDp: Int = 760,
        locale: Locale = Locale.SIMPLIFIED_CHINESE,
        block: suspend (measureAt: suspend (Int) -> BarSnapshot) -> T,
    ): T = runBlocking(Dispatchers.Swing) {
        val prev = Locale.getDefault()
        Locale.setDefault(locale)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings(useDemo = true)))
        val shell = DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json"))
        val cs = DeskComposerState(shell.unsent.of(store.sessionId))
        var widthDp by mutableIntStateOf(initialWidthDp)
        val scene = ImageComposeScene(800, 180, Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(false) {
                CompositionLocalProvider(LocalDesktopShell provides shell) {
                    Box(Modifier.width(widthDp.dp)) {
                        DesktopComposer(
                            store = store,
                            cs = cs,
                            placeholder = PLACEHOLDER,
                            kind = DraftKind.Message,
                            enabled = true,
                            canSend = false,
                            canSteer = false,
                            trayVisible = false,
                            error = null,
                            modeStatus = null,
                            pickedCommand = null,
                            hostContext = hostContext(state, store.agent),
                            onSend = {},
                            onStop = {},
                            onSendNext = {},
                            onDismissError = {},
                            onDropFiles = {},
                            onPaste = { false },
                        ) {
                            DesktopComposerBar(
                                model = model,
                                state = state,
                                store = store,
                                cs = cs,
                                kind = DraftKind.Message,
                                enabled = true,
                                canWrite = true,
                                onPickPhotos = null,
                                onPickFiles = {},
                                onSecondOpinion = {},
                                onCustomSecondOpinion = {},
                                onOpenQuota = {},
                            )
                        }
                    }
                }
            }
        }
        var frame = 0
        try {
            val measureAt: suspend (Int) -> BarSnapshot = { w ->
                widthDp = w
                repeat(4) {
                    scene.render(frame * 16_000_000L)
                    frame++
                    yield()
                }
                val placed = placedNodes(scene)
                // Only inspect the control bar row (below the text field: field is y=0..42, bar row is y=42..90)
                val barNodes = placed.filter {
                    it.boundsInWindow.width > 0f && it.boundsInWindow.height > 0f &&
                        it.boundsInWindow.center.y >= 48f && it.boundsInWindow.top >= 36f
                }
                val texts = barNodes.mapNotNull { n ->
                    val t = n.config.getOrNull(SemanticsProperties.Text)?.joinToString("") ?: return@mapNotNull null
                    t to n.boundsInWindow
                }
                // Collect controls by ContentDescription or OnClick label (keeping the outer button box when both exist)
                val controls = linkedMapOf<String, Rect>()
                for (n in barNodes) {
                    val label = n.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString("")
                        ?: n.config.getOrNull(SemanticsActions.OnClick)?.label
                        ?: continue
                    val prevRect = controls[label]
                    if (prevRect == null || n.boundsInWindow.width > prevRect.width) {
                        controls[label] = n.boundsInWindow
                    }
                }
                BarSnapshot(w, texts, controls)
            }
            block(measureAt)
        } finally {
            scene.close()
            scope.cancel()
            Locale.setDefault(prev)
        }
    }

    private fun placedNodes(scene: ImageComposeScene): List<SemanticsNode> {
        fun collect(n: SemanticsNode, out: MutableList<SemanticsNode>) {
            if (!n.layoutInfo.isPlaced) return
            out += n
            for (c in n.children) collect(c, out)
        }
        val out = mutableListOf<SemanticsNode>()
        for (owner in scene.semanticsOwners) collect(owner.unmergedRootSemanticsNode, out)
        return out
    }

    private fun assertNoOverlapOrClipping(snap: BarSnapshot) {
        val barLeft = 8f
        val barRight = snap.widthDp - 8f
        val ordered = snap.controls.entries.sortedBy { it.value.left }
        assertTrue("width=${snap.widthDp}: expected controls in bar", ordered.size >= 7)

        for ((name, rect) in ordered) {
            assertTrue("width=${snap.widthDp}: '$name' left=${rect.left} < $barLeft", rect.left >= barLeft - 0.5f)
            assertTrue("width=${snap.widthDp}: '$name' right=${rect.right} > $barRight", rect.right <= barRight + 0.5f)
        }
        for (i in 0 until ordered.size - 1) {
            val (aName, a) = ordered[i]
            val (bName, b) = ordered[i + 1]
            assertTrue(
                "width=${snap.widthDp}: '$aName' (${a.left}..${a.right}) overlaps '$bName' (${b.left}..${b.right})",
                a.right <= b.left + 0.5f,
            )
        }
        for ((text, rect) in snap.texts) {
            assertTrue("width=${snap.widthDp}: text '$text' clipped left (${rect.left} < $barLeft)", rect.left >= barLeft - 0.5f)
            assertTrue("width=${snap.widthDp}: text '$text' clipped right (${rect.right} > $barRight)", rect.right <= barRight + 0.5f)
            assertTrue("width=${snap.widthDp}: text '$text' wrapped onto multiple lines (height=${rect.height})", rect.height < 24f)
        }

        // Mic and Send keep their full sizes and sit at the trailing edge
        val send = snap.control { it == "发送" }
        assertNotNull("width=${snap.widthDp}: Send button missing", send)
        assertEquals("width=${snap.widthDp}: Send button squeezed", 48f, send!!.second.width, 0.5f)
        assertEquals("width=${snap.widthDp}: Send button not at right edge", barRight, send.second.right, 0.5f)

        val mic = snap.control { "语音" in it || "麦克风" in it || "AI Studio" in it }
        assertNotNull("width=${snap.widthDp}: Voice button missing (controls=${snap.controls.keys})", mic)
        assertEquals("width=${snap.widthDp}: Voice button squeezed", 28f, mic!!.second.width, 0.5f)

        // Any visible gauge stays flush at the right end of FirstFit (right next to Voice)
        val quota = snap.control { it.startsWith("Claude") || it == "额度" }
        val context = snap.control { it.startsWith("上下文") }
        val rightmostGauge = listOfNotNull(quota, context).maxByOrNull { it.second.right }
        if (rightmostGauge != null) {
            val gapToMic = mic.second.left - rightmostGauge.second.right
            assertTrue(
                "width=${snap.widthDp}: gauge '${rightmostGauge.first}' not at right end (gapToMic=$gapToMic)",
                gapToMic in 0f..4f,
            )
        }
    }

    private fun classify(snap: BarSnapshot): String {
        val model = snap.hasText("Default")
        val effort = snap.hasText("高")
        val mode = snap.hasText("自动")
        val quotaText = snap.hasText("5h 80%")
        val quotaCtrl = snap.control { it.startsWith("Claude") }
        val ctxText = snap.hasText("46%")
        val ctxCtrl = snap.control { it.startsWith("上下文") }
        return when {
            model && effort && mode && quotaText && ctxText -> "Full"
            model && effort && mode && quotaText && ctxCtrl != null && !ctxText -> "CompactContext"
            model && effort && mode && quotaText && ctxCtrl == null -> "QuotaOnly"
            model && effort && mode && !quotaText && quotaCtrl != null && ctxCtrl != null && !ctxText -> "CompactGauges"
            model && effort && mode && !quotaText && quotaCtrl != null && ctxCtrl == null -> "QuotaRing"
            model && !effort && mode && !quotaText && quotaCtrl != null && ctxCtrl == null -> "NoEffort"
            model && !effort && !mode && !quotaText && quotaCtrl != null && ctxCtrl == null -> "NoModeLabel"
            !model && !effort && !mode && !quotaText && quotaCtrl != null && ctxCtrl == null -> "IconsOnly"
            !model && !effort && !mode && quotaCtrl == null && ctxCtrl == null -> "Bare"
            else -> "Unexpected(model=$model,effort=$effort,mode=$mode,qText=$quotaText,qCtrl=${quotaCtrl?.first},cText=$ctxText,cCtrl=${ctxCtrl?.first})"
        }
    }

    @Test
    fun barFoldsStepByStepAtKeyWidths() = withBarScene(sampleState(), sampleStore()) { measureAt ->
        val wide = measureAt(760)
        assertNoOverlapOrClipping(wide)
        assertEquals("Full", classify(wide))

        // Derive each step's width from the measured Full layout so the test holds across fonts and font scales.
        val modeCtrl = wide.control { it == "自动" }!!.second
        val quotaCtrl = wide.control { it.startsWith("Claude") }!!.second
        val ctxCtrl = wide.control { it.startsWith("上下文") }!!.second
        val quotaTextW = wide.texts.first { it.first == "5h 80%" }.second.width
        val ctxTextW = wide.texts.first { it.first == "46%" }.second.width
        val effortTextW = wide.texts.first { it.first == "高" }.second.width
        val dotTextW = wide.texts.first { it.first == "·" }.second.width
        val modeTextW = wide.texts.first { it.first == "自动" }.second.width
        val modelTextW = wide.texts.first { it.first == "Default" }.second.width

        // Full's spare room is the Spacer between ModeMenu and QuotaButton (minus the two 2 dp row gaps beside it).
        val fullMin = 760f - (quotaCtrl.left - modeCtrl.right - 4f).coerceAtLeast(0f)
        val compactCtxMin = fullMin - (ctxTextW + 4f)
        val quotaOnlyMin = fullMin - (ctxCtrl.width + 2f)
        val compactGaugesMin = compactCtxMin - (quotaTextW + 5f)
        val quotaRingMin = quotaOnlyMin - (quotaTextW + 5f)
        val noEffortMin = quotaRingMin - (effortTextW + dotTextW + 10f)
        val noModeLabelMin = noEffortMin - (modeTextW + 5f)
        val iconsOnlyMin = noModeLabelMin - (modelTextW + 5f)

        val wFull = kotlin.math.ceil(fullMin).toInt() + 18
        val wQuotaOnly = ((quotaOnlyMin + compactCtxMin) / 2f).toInt()
        val wQuotaRing = ((quotaRingMin + minOf(compactGaugesMin, quotaOnlyMin)) / 2f).toInt()
        val wNoModeLabel = ((noModeLabelMin + noEffortMin) / 2f).toInt()
        val wBare = minOf(300, kotlin.math.floor(iconsOnlyMin).toInt() - 10)
        assertTrue(
            "key widths must decrease monotonically: 760 > $wFull > $wQuotaOnly > $wQuotaRing > $wNoModeLabel > $wBare",
            760 > wFull && wFull > wQuotaOnly && wQuotaOnly > wQuotaRing && wQuotaRing > wNoModeLabel && wNoModeLabel > wBare,
        )

        val byWidth = linkedMapOf(760 to wide)
        for (w in listOf(wFull, wQuotaOnly, wQuotaRing, wNoModeLabel, wBare)) {
            val snap = measureAt(w)
            byWidth[w] = snap
            assertNoOverlapOrClipping(snap)
        }

        // Wide & just above Full's minimum: Full (quota text + context text)
        assertEquals("Full", classify(byWidth.getValue(wFull)))

        // Between QuotaOnly and CompactContext: quota text is visible (fails on old code, which dropped both gauges at once)
        val atQuotaOnly = byWidth.getValue(wQuotaOnly)
        assertTrue("expected quota text '5h 80%' at $wQuotaOnly dp, got ${atQuotaOnly.texts.map { it.first }}", atQuotaOnly.hasText("5h 80%"))
        assertEquals("QuotaOnly", classify(atQuotaOnly))

        // Between QuotaRing and CompactGauges: quota ring kept with full model/effort/mode, tooltip names window and percentage
        val atQuotaRing = byWidth.getValue(wQuotaRing)
        assertEquals("QuotaRing", classify(atQuotaRing))
        val quotaRing = atQuotaRing.control { it.startsWith("Claude") }!!
        assertTrue("ring-only quota tooltip must name window and %: ${quotaRing.first}", "5h" in quotaRing.first && "80%" in quotaRing.first)

        // Between NoModeLabel and NoEffort: effort & mode name folded, quota ring still at right end with window + % tooltip
        val atNoModeLabel = byWidth.getValue(wNoModeLabel)
        assertEquals("NoModeLabel", classify(atNoModeLabel))
        val quotaNoMode = atNoModeLabel.control { it.startsWith("Claude") }!!
        assertTrue("ring-only quota tooltip must name window and %: ${quotaNoMode.first}", "5h" in quotaNoMode.first && "80%" in quotaNoMode.first)

        // Below IconsOnly: Bare (icons only, no gauges, mic and Send unsqueezed)
        val atBare = byWidth.getValue(wBare)
        assertEquals("Bare", classify(atBare))
    }

    @Test
    fun everyVariantAppearsInMonotonicOrderWithoutBoundaryFlicker() = withBarScene(sampleState(), sampleStore()) { measureAt ->
        val expectedOrder = listOf(
            "Full",
            "CompactContext",
            "QuotaOnly",
            "CompactGauges",
            "QuotaRing",
            "NoEffort",
            "NoModeLabel",
            "IconsOnly",
            "Bare",
        )
        val seen = linkedSetOf<String>()
        var prevIndex = -1
        // Sweep down in 2 dp steps across the entire folding range (512..290 dp)
        for (w in 512 downTo 290 step 2) {
            val snap = measureAt(w)
            assertNoOverlapOrClipping(snap)
            val variant = classify(snap)
            val idx = expectedOrder.indexOf(variant)
            assertTrue("unexpected variant '$variant' at $w dp", idx >= 0)
            assertTrue("variant moved backwards at $w dp: prev=${expectedOrder.getOrNull(prevIndex)} -> $variant", idx >= prevIndex)
            prevIndex = idx
            seen += variant

            if (variant == "CompactContext" || variant == "CompactGauges") {
                val ctx = snap.control { it.startsWith("上下文") }!!
                assertTrue(
                    "compact context tooltip missing token counts: ${ctx.first}",
                    "92k" in ctx.first.lowercase() && "200k" in ctx.first.lowercase(),
                )
            }
            if (variant in setOf("CompactGauges", "QuotaRing", "NoEffort", "NoModeLabel", "IconsOnly")) {
                val q = snap.control { it.startsWith("Claude") }!!
                assertTrue("ring-only quota tooltip missing window/% at $w dp: ${q.first}", "5h" in q.first && "80%" in q.first)
            }
        }
        assertEquals("every folding step must be reachable in order", expectedOrder, seen.toList())

        // Sweep back up across the same range to confirm no flicker/hysteresis
        var upPrevIndex = expectedOrder.size
        for (w in 290..512 step 4) {
            val idx = expectedOrder.indexOf(classify(measureAt(w)))
            assertTrue("variant moved backwards growing at $w dp", idx <= upPrevIndex)
            upPrevIndex = idx
        }
    }

    @Test
    fun disconnectedWithoutContextShowsNoGauges() = withBarScene(
        sampleState(connected = false, withQuota = false),
        sampleStore(withContext = false),
    ) { measureAt ->
        for (w in listOf(760, 475, 400, 360, 300)) {
            val snap = measureAt(w)
            assertNoOverlapOrClipping(snap)
            assertNull("disconnected bar must not show quota at $w dp", snap.control { it.startsWith("Claude") || it == "额度" })
            assertNull("bar without usage must not show context at $w dp", snap.control { it.startsWith("上下文") })
        }
        // At 475 dp without gauges, full model + effort + mode labels stay visible
        val at475 = measureAt(475)
        assertTrue(at475.hasText("Default"))
        assertTrue(at475.hasText("高"))
        assertTrue(at475.hasText("自动"))
    }

    @Test
    fun connectedWithoutQuotaDataKeepsPlaceholderLabelAndFoldsToRing() = withBarScene(
        sampleState(connected = true, withQuota = false),
        sampleStore(withContext = false),
    ) { measureAt ->
        val wide = measureAt(520)
        assertNoOverlapOrClipping(wide)
        assertTrue("expected placeholder quota label '额度' when wide", wide.hasText("额度"))

        val narrow = measureAt(360)
        assertNoOverlapOrClipping(narrow)
        assertFalse("expected ring-only quota at 360 dp", narrow.hasText("额度"))
        val q = narrow.control { it == "额度" }
        assertNotNull("expected ring-only quota button with '额度' tooltip at 360 dp", q)
    }

    private companion object {
        const val PLACEHOLDER = "问 Claude…"
    }
}
