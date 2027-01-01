package dev.leash.personal.ui.chat

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.LiveChecklist
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.ThoughtTranslationState
import dev.leash.personal.core.ThoughtTranslator
import dev.leash.personal.core.ThoughtTranslatorText
import dev.leash.personal.ui.components.ObserveChat
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.ToastCenter
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.markdown.InlineText
import dev.leash.personal.ui.markdown.MarkdownStreamSanitizer
import dev.leash.personal.ui.markdown.pointerSelectsText
import dev.leash.personal.ui.markdown.rememberInline
import dev.leash.personal.ui.markdown.withScriptAwareItalics
import kotlinx.coroutines.launch
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.copied
import dev.leash.personal.ui.res.copy
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.design.plainTextClipEntry
import dev.leash.personal.ui.res.plan_steps_progress
import dev.leash.personal.ui.res.thought_translation_downloading_pack
import dev.leash.personal.ui.res.thought_translation_in_progress

/**
 * Top-level inline thought row rendered during live turns (mirrors iOS `ThoughtRow.swift`):
 * 18dp brain glyph (pulsing accent while live, else thoughtInk@0.72) + italic warm thoughtInk prose.
 */
@Composable
fun ThoughtRow(
    item: MessageItem,
    live: Boolean,
    modifier: Modifier = Modifier,
    translateToTarget: Boolean = false,
    translator: ThoughtTranslator? = null,
    onUpdated: () -> Unit = {},
) {
    ObserveChat()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val openFile = LocalOpenFile.current
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    val copiedLabel = stringResource(Res.string.copied)
    var menu by remember { mutableStateOf(false) }

    val trState = translator?.state?.collectAsStateWithLifecycle()?.value ?: ThoughtTranslationState()
    val shouldTranslate = translator != null && translateToTarget && trState.enabled
    val raw = item.text.trim()

    LaunchedEffect(item.id, live, shouldTranslate, trState.readinessVersion, trState.targetLanguage, translator) {
        if (!shouldTranslate) return@LaunchedEffect
        if (live) translator.translateCompletedParagraphsIfNeeded(item, onUpdated)
        else translator.translateIfNeeded(item, live = false, onUpdated = onUpdated)
    }

    val preparing = shouldTranslate && trState.isDownloading && item.translatedText == null &&
        ThoughtTranslatorText.needsTranslationFromEnglish(raw, trState.targetLanguage)
    val translating = shouldTranslate && ((!live && item.isTranslating) || preparing)
    val dimForTranslation = translating && item.translatedText == null

    val pulseAlpha = if ((live || translating) && !reduced) {
        rememberInfiniteTransition(label = "thoughtPulse").animateFloat(
            initialValue = 0.55f,
            targetValue = 1.0f,
            animationSpec = infiniteRepeatable(tween(900), RepeatMode.Reverse),
            label = "thoughtAlpha",
        )
    } else null

    val displayed = item.displayedThoughtText(translate = shouldTranslate)
    val shown = remember(displayed, live) { if (live) MarkdownStreamSanitizer.sanitizeInline(displayed) else displayed }
    val ink = if (dimForTranslation) c.thoughtInk.copy(alpha = 0.78f) else c.thoughtInk
    val annotated = rememberInline(shown, openFile, baseColor = ink)
    val italicAnnotated = remember(annotated) { annotated.withScriptAwareItalics() }

    val row: @Composable (Modifier) -> Unit = { press ->
        Row(
            Modifier
                .fillMaxWidth()
                .then(press)
                .padding(vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Box(Modifier.width(18.dp).padding(top = 2.dp), contentAlignment = Alignment.Center) {
                Icon(
                    LeashIcons.think,
                    contentDescription = null,
                    tint = if (live || translating) c.accent else c.thoughtInk.copy(alpha = 0.72f),
                    modifier = Modifier.size(15.dp).graphicsLayer {
                        compositingStrategy = CompositingStrategy.ModulateAlpha
                        alpha = pulseAlpha?.value ?: 1f
                    },
                )
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                if (shown.isNotEmpty()) {
                    InlineText(
                        text = italicAnnotated,
                        style = Leash.type.subheadline.copy(fontSize = 14.sp, lineHeight = 20.sp),
                        color = ink,
                    )
                }
                AnimatedVisibility(visible = translating) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Spinner(size = 11.dp)
                        DisableSelection {
                            Text(
                                stringResource(if (trState.isDownloading) Res.string.thought_translation_downloading_pack else Res.string.thought_translation_in_progress),
                                style = Leash.type.caption,
                                color = c.textTertiary,
                            )
                        }
                    }
                }
                if (item.images.isNotEmpty()) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        item.images.forEachIndexed { idx, img -> MessageImage(img, idx + 1, maxWidth = 220.dp, maxHeight = 220.dp) }
                    }
                }
            }
        }
    }
    if (pointerSelectsText) {
        // holding the button down is the start of a selection: the menu is on the right-click, as on the other messages
        MessageMenu(displayed, markdown = true, modifier.fillMaxWidth()) { row(Modifier) }
        return
    }
    Box(modifier.fillMaxWidth()) {
        row(Modifier.pressable(scale = PressScale.Text, onLongClick = { menu = true }, onClick = {}))
        LeashMenu(menu, { menu = false }) {
            LeashMenuItem(
                stringResource(Res.string.copy),
                {
                    menu = false
                    scope.launch {
                        clipboard.setClipEntry(plainTextClipEntry("thought", displayed))
                        ToastCenter.show(copiedLabel)
                    }
                },
                icon = LeashIcons.copy,
            )
        }
    }
}

/**
 * Inline live plan checklist emitted at its latest refresh position in the running timeline (mirrors iOS `LiveChecklistRow.swift`).
 */
@Composable
fun LiveChecklistRow(checklist: LiveChecklist, store: ChatStore, modifier: Modifier = Modifier) {
    ObserveChat()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val expanded = store.isLiveChecklistExpanded(checklist.id)
    val done = checklist.steps.count { it.status == "completed" }
    val total = checklist.steps.size
    val progress = if (total > 0) done.toFloat() / total.toFloat() else 0f
    val rot by animateFloatAsState(if (expanded) 180f else 0f, Motion.disclose(), label = "checklistChevron")
    val bg = if (checklist.isLatest) c.bgRaised else c.bgSunken.copy(alpha = 0.78f)

    Column(
        modifier
            .fillMaxWidth()
            .clip(LeashShapes.row)
            .background(bg)
            .border(1.dp, c.hairline, LeashShapes.row)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .pressable(scale = PressScale.Text) { store.toggleLiveChecklist(checklist.id) },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            RingGauge(
                fraction = progress,
                size = 13.dp,
                stroke = 2.dp,
                tint = if (done == total && total > 0) c.success else c.accent,
            )
            Text(
                text = stringResource(Res.string.plan_steps_progress, done, total),
                style = Leash.type.footnote.medium().tabular(),
                color = if (checklist.isLatest) c.textPrimary else c.textSecondary,
                modifier = Modifier.weight(1f),
            )
            Icon(
                LeashIcons.chevronDown,
                contentDescription = null,
                tint = c.textTertiary,
                modifier = Modifier.size(14.dp).rotate(rot),
            )
        }
        AnimatedVisibility(
            visible = expanded,
            enter = Motion.layoutEnter(reduced),
            exit = Motion.layoutExit(reduced),
        ) {
            ChecklistView(checklist.steps, Modifier.padding(start = 26.dp))
        }
    }
}
