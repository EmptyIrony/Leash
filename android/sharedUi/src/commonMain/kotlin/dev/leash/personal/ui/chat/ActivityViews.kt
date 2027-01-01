package dev.leash.personal.ui.chat

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.ActivityGroup
import dev.leash.personal.core.CarriedStep
import dev.leash.personal.core.ChatImage
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.ToolContent
import dev.leash.personal.core.ChecklistStep
import dev.leash.personal.core.Clock
import dev.leash.personal.core.DiffLine
import dev.leash.personal.core.LineDiff
import dev.leash.personal.core.StepRowModel
import dev.leash.personal.core.StepSegment
import dev.leash.personal.core.SubagentItem
import dev.leash.personal.core.ThoughtTranslationState
import dev.leash.personal.core.ThoughtTranslatorText
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.ToolItem
import dev.leash.personal.core.pretty
import dev.leash.personal.ui.components.ObserveChat
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.OrbitLiveBeacon
import dev.leash.personal.ui.design.RoseWaitView
import dev.leash.personal.ui.design.isDesktopPlatform
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.components.ActivityHeader
import dev.leash.personal.ui.design.components.ActivityState
import dev.leash.personal.ui.design.components.DiffLineModel
import dev.leash.personal.ui.design.components.StepKind
import dev.leash.personal.ui.design.components.StepRail
import dev.leash.personal.ui.design.components.DiffBlock as DiffBlockView
import dev.leash.personal.ui.design.components.StepRow as StepRowView
import dev.leash.personal.ui.markdown.LocalSelectionRow
import dev.leash.personal.ui.markdown.PointerText
import dev.leash.personal.ui.markdown.inlineBlocks
import dev.leash.personal.ui.markdown.rememberInline
import org.jetbrains.compose.resources.stringResource
import org.jetbrains.compose.resources.pluralStringResource
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.failed
import dev.leash.personal.ui.res.failed_count_suffix
import dev.leash.personal.ui.res.live_message_next
import dev.leash.personal.ui.res.needs_approval
import dev.leash.personal.ui.res.read_files
import dev.leash.personal.ui.res.show_all_diff
import dev.leash.personal.ui.res.show_changes_only
import dev.leash.personal.ui.res.show_earlier_steps
import dev.leash.personal.ui.res.show_whole_file
import dev.leash.personal.ui.res.steps_count
import dev.leash.personal.ui.res.steps_progress
import dev.leash.personal.ui.res.stopped
import dev.leash.personal.ui.res.subagent_unnamed
import dev.leash.personal.ui.res.thinking_plain
import dev.leash.personal.ui.res.thought_translation_downloading_pack
import dev.leash.personal.ui.res.thought_translation_in_progress
import dev.leash.personal.ui.res.unchanged_lines
import dev.leash.personal.ui.res.waiting_approval
import dev.leash.personal.ui.res.worked_failed
import dev.leash.personal.ui.res.worked_for
import dev.leash.personal.ui.res.working

private fun ChatStore.toggleGroup(id: PlatformUuid) { expandedGroups = if (id in expandedGroups) expandedGroups - id else expandedGroups + id }
private fun ChatStore.toggleStep(id: PlatformUuid) { expandedSteps = if (id in expandedSteps) expandedSteps - id else expandedSteps + id }

/** One collapsible row per agent turn: "Worked for 2m 14s" with "Explored 12 files, ran 6 commands" under it (ios ActivityRow). */
@Composable
fun ActivityRow(group: ActivityGroup, store: ChatStore, blocked: Boolean, onOpenSubagent: (String) -> Unit) {
    ObserveChat()
    val expanded = group.id in store.expandedGroups
    val checklist = group.visibleChecklist
    val doneSteps = checklist.count { it.status == "completed" }
    val hasSteps = group.steps.isNotEmpty()
    val isPureThinking = group.live && !blocked && !hasSteps && !group.answerFollows
    val haptics = rememberHaptics()

    // Fire a gentle tick as completed checklist steps advance
    var lastDoneSteps by remember(group.id) { androidx.compose.runtime.mutableIntStateOf(doneSteps) }
    androidx.compose.runtime.LaunchedEffect(doneSteps) {
        if (doneSteps > lastDoneSteps && group.live) haptics.touch(dev.leash.personal.core.Haptic.Selection)
        lastDoneSteps = doneSteps
    }

    // While live with inline checklists, header checklist starts collapsed (tapping header pill peeks it).
    val showChecklist = if (group.live) store.isLiveHeaderChecklistExpanded(group.id) else store.isDoneChecklistExpanded(group.id)

    if (isPureThinking) {
        val fade = Motion.quick<Float>()
        val size = Motion.quick<IntSize>()
        AnimatedContent(
            group.carried, Modifier.fillMaxWidth(),
            transitionSpec = { fadeIn(fade) togetherWith fadeOut(fade) using SizeTransform(clip = false) { _, _ -> size } },
            contentAlignment = Alignment.CenterStart,
            contentKey = { it != null },
            label = "carried",
        ) { carried ->
            if (carried != null) {
                CarriedRow(carried, group.carriedGroup?.let { id -> { store.toggleGroup(id) } })
            } else {
                Box(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                    RoseWaitView(label = stringResource(Res.string.thinking_plain), startedAtMs = store.turnStartedAtMs)
                }
            }
        }
        return
    }

    val startedAt = store.turnStartedAtMs
    val liveTimer = if (group.live && startedAt != null) {
        val now by produceState(Clock.now(), startedAt) { while (true) { value = Clock.now(); kotlinx.coroutines.delay(1000) } }
        durationText((now - startedAt) / 1000.0)
    } else null
    val active = group.live || group.working
    val doneTitleIsSummary = !active && group.stats?.durationMs == null && !group.summary.isEmpty
    val header = if (active) {
        when {
            blocked -> stringResource(Res.string.waiting_approval)
            else -> stringResource(Res.string.working)
        }
    } else {
        val ms = group.stats?.durationMs
        if (ms != null) {
            if (group.failedCount > 0) stringResource(Res.string.worked_failed, durationText(ms / 1000.0), group.failedCount)
            else stringResource(Res.string.worked_for, durationText(ms / 1000.0))
        } else if (doneTitleIsSummary) {
            summaryText(group.summary)
        } else {
            val n = group.visibleTools.size
            pluralStringResource(Res.plurals.steps_count, n, n)
        }
    }
    val state = when {
        blocked -> ActivityState.Blocked
        active -> ActivityState.Live
        group.failedCount > 0 -> ActivityState.Failed
        group.stats?.stopReason == "cancelled" -> ActivityState.Stopped
        else -> ActivityState.Done
    }
    val subLine = if (active || doneTitleIsSummary || group.summary.isEmpty) null else summaryText(group.summary) + " ›"
    // the live header is 4 dp taller than the summary: above a message it takes the summary's height, so that nothing moves when
    // the step ends
    Column(Modifier.fillMaxWidth().padding(vertical = if (group.working) 0.dp else 2.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        ActivityHeader(
            header, state,
            subLine = subLine,
            timer = liveTimer,
            expandable = !group.live || hasSteps || expanded,
            expanded = expanded,
            checklist = if (checklist.isNotEmpty()) doneSteps to checklist.size else null,
            checklistLabel = if (checklist.isNotEmpty()) stringResource(Res.string.steps_progress, doneSteps, checklist.size) else null,
            onClick = { store.toggleGroup(group.id) },
            onChecklistClick = {
                if (group.live) store.toggleLiveHeaderChecklist(group.id) else store.toggleDoneChecklist(group.id)
            },
        )
        val reduced = dev.leash.personal.ui.design.LocalReduceMotion.current
        val sixDpPx = with(androidx.compose.ui.platform.LocalDensity.current) { 6.dp.roundToPx() }
        androidx.compose.animation.AnimatedVisibility(
            visible = showChecklist && checklist.isNotEmpty(),
            enter = Motion.revealEnter(reduced, sixDpPx),
            exit = Motion.revealExit(reduced),
        ) {
            ChecklistView(checklist, Modifier.padding(start = 26.dp))
        }
        androidx.compose.animation.AnimatedVisibility(
            visible = expanded,
            enter = Motion.revealEnter(reduced, sixDpPx),
            exit = Motion.revealExit(reduced),
        ) {
            StepList(StepRowModel.build(group.steps), store, onOpenSubagent, Modifier.padding(start = 8.dp), translateThoughts = store.isGeminiTurn(group))
        }
    }
}

/**
 * The step the agent is still at above the user's latest message (ChatStoreCarried.kt), where the wait for its answer would
 * stand; [onOpen] unfolds the group that step is listed in.
 */
@Composable
private fun CarriedRow(carried: CarriedStep, onOpen: (() -> Unit)?) {
    val c = Leash.colors
    val phase = rememberLivePhase(true)
    val startedAt = carried.startedAtMs
    val timer = if (startedAt != null) {
        val now by produceState(Clock.now(), startedAt) { while (true) { value = Clock.now(); kotlinx.coroutines.delay(1000) } }
        durationText(((now - startedAt) / 1000.0).coerceAtLeast(0.0))
    } else null
    Column(
        Modifier.fillMaxWidth().then(if (onOpen != null) Modifier.pressable(scale = PressScale.Text, onClick = onOpen) else Modifier)
            .padding(vertical = 2.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Row(
            Modifier.heightIn(min = 24.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(Modifier.width(18.dp), contentAlignment = Alignment.Center) { OrbitLiveBeacon(phase, size = 4.5.dp) }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    liveText(carried.action), style = Leash.type.footnote, color = c.textSecondary,
                    maxLines = 1, overflow = TextOverflow.MiddleEllipsis,
                    modifier = Modifier.weight(1f, fill = false).shimmer(true, phase, leadingInset = 26.dp),
                )
                if (timer != null) {
                    Text("·", style = Leash.type.footnote, color = c.textTertiary.copy(alpha = 0.75f))
                    Text(timer, style = Leash.type.footnote.tabular(), color = c.textTertiary, maxLines = 1)
                }
            }
        }
        if (carried.messageNext) {
            Text(
                stringResource(Res.string.live_message_next), Modifier.padding(start = 26.dp),
                style = Leash.type.caption, color = c.textTertiary,
            )
        }
    }
}

/** One run of tools in a live turn: "Explored 3 files, ran 2 commands", or the current action while it is the last run. */
@Composable
fun SegmentRow(segment: StepSegment, store: ChatStore, blocked: Boolean, onOpenSubagent: (String) -> Unit) {
    ObserveChat()
    val c = Leash.colors
    val open = segment.id in store.expandedGroups
    val rows = StepRowModel.build(segment.steps)
    val active = segment.liveLine != null
    val failed = segment.failedCount
    val phase = rememberLivePhase(active && !blocked)
    val rot by animateFloatAsState(if (open) 180f else 0f, Motion.disclose(), label = "chevron")
    val baseLabel = segment.liveLine?.let { liveText(it) } ?: summaryText(segment.summary)
    val label = if (!active && failed > 0) "$baseLabel · " + stringResource(Res.string.failed_count_suffix, failed) else baseLabel
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier.fillMaxWidth().pressable(scale = PressScale.Text) { store.toggleGroup(segment.id) }.heightIn(min = 24.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(Modifier.width(18.dp), contentAlignment = Alignment.Center) {
                when {
                    active && blocked -> Box(
                        Modifier.size(5.dp).clip(CircleShape).background(c.attention)
                    )
                    active -> OrbitLiveBeacon(phase, size = 4.5.dp)
                    failed > 0 -> Icon(LeashIcons.failed, null, Modifier.size(13.dp), tint = c.danger)
                    else -> Icon(LeashIcons.done, null, Modifier.size(13.dp), tint = c.textTertiary)
                }
            }
            Text(
                label, style = Leash.type.footnote,
                color = when {
                    blocked -> c.attention
                    !active && failed > 0 -> c.danger
                    active -> c.textSecondary
                    else -> c.textTertiary
                },
                maxLines = if (active) 1 else 2, overflow = if (active) TextOverflow.MiddleEllipsis else TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false).shimmer(active && !blocked, phase, leadingInset = 26.dp),
            )
            if (rows.isNotEmpty()) Icon(LeashIcons.chevronDown, null, Modifier.size(14.dp).rotate(rot), tint = c.textTertiary)
        }
        val reduced = dev.leash.personal.ui.design.LocalReduceMotion.current
        val sixDpPx = with(androidx.compose.ui.platform.LocalDensity.current) { 6.dp.roundToPx() }
        androidx.compose.animation.AnimatedVisibility(
            visible = open,
            enter = Motion.revealEnter(reduced, sixDpPx),
            exit = Motion.revealExit(reduced),
        ) {
            StepList(rows, store, onOpenSubagent, Modifier.padding(start = 8.dp), translateThoughts = store.isGemini)
        }
    }
}

/** The steps of a long list that are folded away until one asks for them: all but the first three and the last ten. */
internal fun foldedSteps(count: Int): IntRange = if (count > 30) 3 until count - 10 else IntRange.EMPTY

/** Rows of an expanded run on the step rail; a long list shows its first three and last ten steps. */
@Composable
fun StepList(
    rows: List<StepRowModel>,
    store: ChatStore,
    onOpenSubagent: (String) -> Unit,
    modifier: Modifier = Modifier,
    translateThoughts: Boolean = false,
) {
    var showAll by rememberSaveable { mutableStateOf(false) }
    val folded = if (showAll) IntRange.EMPTY else foldedSteps(rows.size)
    val selectionRow = LocalSelectionRow.current
    if (showAll) SideEffect { selectionRow?.unfolded = true }
    StepRail(modifier) {
        val head = if (folded.isEmpty()) rows else rows.subList(0, folded.first)
        head.forEachIndexed { i, r -> StepRow(r, store, onOpenSubagent, translateThoughts, number = i) }
        if (!folded.isEmpty()) {
            Text(
                pluralStringResource(Res.plurals.show_earlier_steps, folded.count(), folded.count()),
                Modifier.pressable(scale = PressScale.Text) { showAll = true }.padding(start = 12.dp, top = 6.dp, bottom = 6.dp),
                style = Leash.type.footnote.medium(), color = Leash.colors.accent,
            )
            for (i in folded.last + 1..rows.lastIndex) StepRow(rows[i], store, onOpenSubagent, translateThoughts, number = i)
        }
    }
}

/** One step; what the agent wrote itself (a thought, a note) is message [number] of its row of the transcript. */
@Composable
fun StepRow(row: StepRowModel, store: ChatStore, onOpenSubagent: (String) -> Unit, translateThoughts: Boolean = false, number: Int = 0) {
    ObserveChat()
    val kind = row.kind
    if (kind is StepRowModel.Kind.Subagent) { SubagentStepRow(kind.item, onOpenSubagent); return }
    val c = Leash.colors
    val open = row.id in store.expandedSteps
    val openFile = LocalOpenFile.current
    val textRow = kind is StepRowModel.Kind.Thought || kind is StepRowModel.Kind.Note
    val translator = store.thoughtTranslator
    val trState = translator?.state?.collectAsStateWithLifecycle()?.value ?: ThoughtTranslationState()
    val shouldTranslate = translateThoughts && trState.enabled && kind is StepRowModel.Kind.Thought
    if (kind is StepRowModel.Kind.Thought && translator != null) {
        LaunchedEffect(kind.item.id, shouldTranslate, trState.readinessVersion, trState.targetLanguage) {
            if (shouldTranslate) translator.translateIfNeeded(kind.item, live = false) { store.touch() }
        }
    }
    val thoughtTranslating = if (kind is StepRowModel.Kind.Thought && shouldTranslate) {
        val raw = kind.item.text.trim()
        kind.item.isTranslating || (trState.isDownloading && kind.item.translatedText == null && ThoughtTranslatorText.needsTranslationFromEnglish(raw, trState.targetLanguage))
    } else false
    val icon: ImageVector = when (kind) {
        is StepRowModel.Kind.Thought -> LeashIcons.think
        is StepRowModel.Kind.Note -> LeashIcons.note
        is StepRowModel.Kind.Reads -> LeashIcons.read
        is StepRowModel.Kind.Tool -> LeashIcons.forTool(kind.item.kind)
        is StepRowModel.Kind.Subagent -> LeashIcons.subagent
    }
    var title = ""
    var stepKind = StepKind.Other
    var annotated: androidx.compose.ui.text.AnnotatedString? = null
    when (kind) {
        is StepRowModel.Kind.Thought -> {
            stepKind = StepKind.Thought
            annotated = rememberInline(kind.item.displayedThoughtText(shouldTranslate), openFile, baseColor = c.thoughtInk)
        }
        is StepRowModel.Kind.Note -> { stepKind = StepKind.Note; annotated = rememberInline(kind.item.text.trim(), openFile) }
        is StepRowModel.Kind.Reads -> title = pluralStringResource(Res.plurals.read_files, kind.items.size, kind.items.size)
        is StepRowModel.Kind.Tool -> {
            val t = kind.item
            val cmd = t.commandPreview
            val p = if (t.kind in listOf("edit", "delete", "move")) (t.firstDiff?.path ?: t.locations.firstOrNull()) else null
            when {
                t.kind == "execute" && cmd != null -> { title = cmd; stepKind = StepKind.Command }
                p != null -> { title = p.substringAfterLast('/'); stepKind = StepKind.Edit }
                else -> title = toolTitle(t.title, t.asked)
            }
        }
        is StepRowModel.Kind.Subagent -> Unit
    }
    val tool = (kind as? StepRowModel.Kind.Tool)?.item
    val written = when (kind) {   // what the agent wrote itself: selectable with the mouse, as its answer is
        is StepRowModel.Kind.Thought -> kind.item.displayedThoughtText(shouldTranslate)
        is StepRowModel.Kind.Note -> kind.item.text.trim()
        else -> null
    }?.takeIf { isDesktopPlatform }
    val view: @Composable () -> Unit = { StepRowView(
        icon, title, stepKind,
        open = open || thoughtTranslating,
        adds = tool?.takeIf { it.firstDiff != null }?.diffAdds,
        dels = tool?.takeIf { it.firstDiff != null }?.diffDels,
        autoApproved = tool?.autoApproved == true,
        failed = tool?.status == "failed",
        running = (tool?.status == "in_progress") || thoughtTranslating,
        onClick = { store.toggleStep(row.id) },
        annotatedTitle = annotated,
        annotatedText = { text, style, maxLines, m ->
            if (isDesktopPlatform) PointerText(text, style, Color.Unspecified, m, maxLines = maxLines, overflow = TextOverflow.MiddleEllipsis)
            else Text(text, style = style, maxLines = maxLines, overflow = TextOverflow.MiddleEllipsis, modifier = m)
        },
        detail = when {
            thoughtTranslating -> ({
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Spinner(size = 10.dp)
                    Text(
                        stringResource(if (trState.isDownloading) Res.string.thought_translation_downloading_pack else Res.string.thought_translation_in_progress),
                        style = Leash.type.caption2,
                        color = c.textTertiary,
                    )
                }
            })
            textRow -> null
            else -> ({
                when (kind) {
                    is StepRowModel.Kind.Reads -> ReadsDetail(kind.items)
                    is StepRowModel.Kind.Tool -> ToolDetail(kind.item)
                    else -> Unit
                }
            })
        },
    ) }
    if (written != null) MessageMenu(written, markdown = true, number = number, blocks = { inlineBlocks(written) }, content = view) else view()
}

/** The files of a run of reads: each path, and under it what the read showed as images (a screenshot). */
@Composable
private fun ReadsDetail(items: List<ToolItem>) {
    ObserveChat()
    val openFile = LocalOpenFile.current
    var number = 0
    items.forEach { t ->
        val p = t.locations.firstOrNull() ?: t.commandPreview ?: t.title
        Text(p, Modifier.pressable(scale = PressScale.Text) { openFile(p) }, style = Leash.type.monoSmall, color = Leash.colors.accent, maxLines = 1, overflow = TextOverflow.StartEllipsis)
        t.images.forEach { ToolImage(it, ++number) }
    }
}

/** A tool result's screenshot in an opened step. */
@Composable
private fun ToolImage(image: ChatImage, number: Int) = MessageImage(image, number, maxWidth = 320.dp, maxHeight = 320.dp)

@Composable
private fun ToolDetail(t: ToolItem) {
    ObserveChat()
    val c = Leash.colors
    val openFile = LocalOpenFile.current
    val cmd = t.commandPreview
    if (t.kind != "execute" && cmd != null) Text(cmd, style = Leash.type.monoSmall, color = c.textSecondary)
    t.firstDiff?.let { d -> DiffBlock(d.path, d.old, d.new) }
    var number = 0
    t.content.forEach { ct ->
        when (ct) {
            is ToolContent.Text -> CodeText(ct.text, 12)
            is ToolContent.Image -> ToolImage(ct.image, ++number)
            is ToolContent.Diff, is ToolContent.Terminal -> Unit
        }
    }
    if (t.content.isEmpty()) t.rawOutput.pretty().takeIf { it.isNotEmpty() }?.let { CodeText(it, 12) }
    t.locations.take(3).forEach { loc ->
        Text(loc, Modifier.pressable(scale = PressScale.Text) { openFile(loc) }, style = Leash.type.monoSmall, color = c.accent, maxLines = 1, overflow = TextOverflow.StartEllipsis)
    }
}

/**
 * A line diff of one edit: changed lines with their context, long ones clipped to [maxLines] ("Show all"). With [wholeFile]
 * (the changes sheet) a toggle swaps the changes for the whole file, up to 5000 lines (ios DiffView).
 */
@Composable
fun DiffBlock(path: String, old: String?, new: String, maxLines: Int = 12, wholeFile: Boolean = false) {
    val openFile = LocalOpenFile.current
    val full = remember(old, new) { LineDiff.compute(old, new) }
    val hunks = remember(full) { LineDiff.hunks(full) }
    var all by rememberSaveable(path, new.length) { mutableStateOf(false) }
    var whole by rememberSaveable(path, new.length, "whole") { mutableStateOf(false) }
    val lines = if (whole) full.take(5_000) else hunks
    val shown = if (all || whole) lines else lines.take(maxLines)
    val (adds, dels) = remember(full) { LineDiff.stats(full) }
    val models = shown.map { l ->
        when (l) {
            is DiffLine.Add -> DiffLineModel.Add(l.text)
            is DiffLine.Del -> DiffLineModel.Del(l.text)
            is DiffLine.Same -> DiffLineModel.Same(l.text)
            is DiffLine.Gap -> DiffLineModel.Gap("⋯ " + pluralStringResource(Res.plurals.unchanged_lines, l.skipped, l.skipped))
        }
    }
    val canWhole = whole || hunks.size != full.size
    DiffBlockView(
        path.ifEmpty { "—" }, adds, dels, models,
        toggleLabel = when {
            canWhole && (wholeFile || all || lines.size <= maxLines) -> stringResource(if (whole) Res.string.show_changes_only else Res.string.show_whole_file)
            lines.size > maxLines && !all -> stringResource(Res.string.show_all_diff, lines.size)
            else -> null
        },
        onToggle = {
            if (canWhole && (wholeFile || all || lines.size <= maxLines)) whole = !whole
            else all = true
        },
        onPath = { if (path.isNotEmpty()) openFile(path) },
    )
}

@Composable
fun ChecklistView(steps: List<ChecklistStep>, modifier: Modifier = Modifier) {
    val c = Leash.colors
    Column(modifier.padding(vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        steps.forEach { s ->
            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(
                    when (s.status) { "completed" -> LeashIcons.doneFilled; "in_progress" -> LeashIcons.radioOn; else -> LeashIcons.radioOff },
                    null, Modifier.padding(top = 1.dp).size(15.dp), tint = when (s.status) { "in_progress" -> c.accent; "completed" -> c.success; else -> c.textTertiary },
                )
                Text(
                    s.title, style = Leash.type.footnote, color = if (s.status == "completed") c.textTertiary else c.textPrimary,
                    textDecoration = if (s.status == "completed") TextDecoration.LineThrough else null,
                )
            }
        }
    }
}

/** A subagent in a step list: its title, then "type · model · current action"; it opens the subagent's own transcript. */
@Composable
fun SubagentStepRow(item: SubagentItem, onOpen: (String) -> Unit) {
    ObserveChat()
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().pressable(scale = PressScale.Row) { onOpen(item.sessionId) }.padding(start = 6.dp).heightIn(min = 40.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(LeashIcons.subagent, null, Modifier.size(16.dp), tint = c.textTertiary)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(item.displayTitle ?: stringResource(Res.string.subagent_unnamed), style = Leash.type.footnote, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(subagentLineText(item.secondaryLine), style = Leash.type.caption, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
        }
        when {
            item.needsAction -> Icon(LeashIcons.needsYou, stringResource(Res.string.needs_approval), Modifier.size(15.dp), tint = c.attention)
            item.isRunning -> Spinner(size = 11.dp)
            item.stopReason == "cancelled" -> Icon(LeashIcons.stopped, stringResource(Res.string.stopped), Modifier.size(15.dp), tint = c.textTertiary)
            item.stopReason != null && item.stopReason != "end_turn" -> Icon(LeashIcons.close, stringResource(Res.string.failed), Modifier.size(13.dp), tint = c.danger)
        }
        Icon(LeashIcons.chevronRight, null, Modifier.size(16.dp), tint = c.textTertiary)
    }
}

/** The tool glyph by kind (kept for callers outside the step list). */
fun toolIcon(kind: String): ImageVector = LeashIcons.forTool(kind)
