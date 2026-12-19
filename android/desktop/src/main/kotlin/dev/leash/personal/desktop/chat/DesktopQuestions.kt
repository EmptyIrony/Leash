package dev.leash.personal.desktop.chat

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.bool
import dev.leash.personal.core.double
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.chatd_question_answer
import dev.leash.personal.desktop.res.chatd_question_answer_n
import dev.leash.personal.desktop.res.chatd_question_answered
import dev.leash.personal.desktop.res.chatd_question_choose
import dev.leash.personal.desktop.res.chatd_question_clear
import dev.leash.personal.desktop.res.chatd_question_continue
import dev.leash.personal.desktop.res.chatd_question_decline
import dev.leash.personal.desktop.res.chatd_question_done
import dev.leash.personal.desktop.res.chatd_question_keys
import dev.leash.personal.desktop.res.chatd_question_many
import dev.leash.personal.desktop.res.chatd_question_multi
import dev.leash.personal.desktop.res.chatd_question_one
import dev.leash.personal.desktop.res.chatd_question_open_full
import dev.leash.personal.desktop.res.chatd_question_other
import dev.leash.personal.desktop.res.chatd_question_other_optional
import dev.leash.personal.desktop.res.chatd_question_skip
import dev.leash.personal.desktop.res.chatd_question_submit
import dev.leash.personal.desktop.res.chatd_question_title
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.sheetRaised
import dev.leash.personal.ui.chat.Choice
import dev.leash.personal.ui.chat.ElicitField
import dev.leash.personal.ui.chat.ElicitationAnswers
import dev.leash.personal.ui.chat.ElicitationSpec
import dev.leash.personal.ui.chat.FieldKind
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.answeredCount
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSwitch
import dev.leash.personal.ui.design.components.OptionRow
import dev.leash.personal.ui.design.components.TextArea
import dev.leash.personal.ui.markdown.InlineText
import dev.leash.personal.ui.markdown.rememberInline
import kotlinx.serialization.json.JsonPrimitive
import org.jetbrains.compose.resources.stringResource

/**
 * The docked question (ios MacQuestionTray): one pick-from-a-few question is answered in place; anything bigger is one compact
 * bar (what is asked, Skip, Answer…) that opens [DesktopQuestionSheet]. The card stays put while the next request replaces
 * this one inside it.
 */
@Composable
internal fun DesktopQuestionTray(model: AppModel, request: PendingRequest, index: Int, total: Int) {
    Box(Modifier.fillMaxWidth().sheetRaised(DeskRadius.tray).padding(horizontal = 14.dp, vertical = 12.dp)) {
        AnimatedContent(request, contentKey = { it.key }, transitionSpec = { fadeIn(tween(160)) togetherWith fadeOut(tween(120)) }) { r ->
            QuestionBody(model, r, index, total)
        }
    }
}

@Composable
private fun QuestionBody(model: AppModel, request: PendingRequest, index: Int, total: Int) {
    val spec = remember(request.key) { ElicitationSpec.of(request) }
    var answers by remember(request.key) { mutableStateOf(ElicitationAnswers()) }
    // the open sheet and the field it puts the cursor in ("Other answer…")
    var sheet by remember(request.key) { mutableStateOf<String?>(null) }
    val skip = { sheet = null; model.answerElicitation(request, "decline") }
    val submit = { sheet = null; model.answerElicitation(request, "accept", answers.content(spec)) }
    if (spec.fitsTray || spec.url != null) Inline(model, request, spec, answers, { answers = it }, index, total, open = { sheet = it ?: "" }, skip = skip, submit = submit)
    else Compact(spec, answers, index, total, open = { sheet = "" }, skip = skip)
    sheet?.let { focus ->
        DesktopQuestionSheet(spec, answers, { answers = it }, focus.ifEmpty { null }, submit = submit, skip = skip, close = { sheet = null })
    }
}

@Composable
private fun Header(title: String, index: Int, total: Int, trailing: @Composable () -> Unit = {}) {
    val c = Leash.colors
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(LeashIcons.question, null, Modifier.size(15.dp), tint = c.accent)
        Text(title, Modifier.weight(1f, fill = false), style = DeskType.trayTitle, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (total > 1) Text("$index/$total", style = DeskType.stats, color = c.textTertiary)
        Spacer(Modifier.weight(1f))
        trailing()
    }
}

/** Several questions or a form: what is asked, how far along, Skip and Answer… (the sheet answers). */
@Composable
private fun Compact(spec: ElicitationSpec, answers: ElicitationAnswers, index: Int, total: Int, open: () -> Unit, skip: () -> Unit) {
    val c = Leash.colors
    val answered = answers.answeredCount(spec)
    val count = spec.questions.size
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        DeskTooltip(stringResource(Res.string.chatd_question_open_full), Modifier.weight(1f)) {
            Column(Modifier.fillMaxWidth().pressable(onClick = open), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    Icon(LeashIcons.question, null, Modifier.size(15.dp), tint = c.accent)
                    Text(stringResource(Res.string.chatd_question_title), style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                    if (count > 0) StatusPill(answered, count)
                    if (total > 1) Text("$index/$total", style = DeskType.stats, color = c.textTertiary)
                }
                previewLine(spec)?.let { line ->
                    Text(line, style = DeskType.of(12f), color = c.textSecondary, maxLines = if (count > 1) 1 else 2, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        LeashButton(stringResource(Res.string.chatd_question_skip), skip, style = ButtonStyle.Tinted, size = ButtonSize.Small)
        LeashButton(stringResource(if (answered > 0) Res.string.chatd_question_continue else Res.string.chatd_question_answer), open, style = ButtonStyle.Prominent, size = ButtonSize.Small)
    }
}

@Composable
private fun StatusPill(answered: Int, count: Int) {
    val c = Leash.colors
    val done = answered > 0
    val text = when {
        done -> stringResource(Res.string.chatd_question_answered, answered.toString(), count.toString())
        count == 1 -> stringResource(Res.string.chatd_question_one)
        else -> stringResource(Res.string.chatd_question_many, count.toString())
    }
    val shape = ContinuousShape(100.dp)
    Text(
        text,
        Modifier.background(if (done) c.accent.copy(alpha = 0.10f) else c.bgSunken, shape)
            .then(if (done) Modifier else Modifier.border(1.dp, c.hairline, shape))
            .padding(horizontal = 7.dp, vertical = 1.5.dp),
        style = DeskType.of(11.5f, FontWeight.Medium), color = if (done) c.accent else c.textSecondary, maxLines = 1,
    )
}

/** Several questions: their titles in a row. One: what it asks. */
private fun previewLine(spec: ElicitationSpec): String? {
    val qs = spec.questions
    if (qs.size > 1) return qs.joinToString(" · ") { it.title }
    return listOf(qs.firstOrNull()?.detail, spec.message, qs.firstOrNull()?.title).mapNotNull { it?.trim() }.firstOrNull { it.isNotEmpty() }
}

/** One question with a few choices, answered in place (or a link to open). */
@Composable
private fun Inline(
    model: AppModel,
    request: PendingRequest,
    spec: ElicitationSpec,
    answers: ElicitationAnswers,
    onChange: (ElicitationAnswers) -> Unit,
    index: Int,
    total: Int,
    open: (String?) -> Unit,
    skip: () -> Unit,
    submit: () -> Unit,
) {
    val c = Leash.colors
    val q = spec.questions.firstOrNull()
    val title = q?.title?.trim()?.takeIf { it.isNotEmpty() && spec.url == null }
    val openFile = LocalOpenFile.current
    val uri = LocalUriHandler.current
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Header(title ?: stringResource(Res.string.chatd_question_title), index, total) {
            if (spec.url == null) DeskTooltip(stringResource(Res.string.chatd_question_open_full)) {
                Box(Modifier.size(22.dp).deskHover(5.dp).pressable { open(null) }, contentAlignment = Alignment.Center) {
                    Icon(LeashIcons.openExternal, stringResource(Res.string.chatd_question_open_full), Modifier.size(12.dp), tint = c.textSecondary)
                }
            }
        }
        inlinePrompt(spec, title)?.let { InlineText(rememberInline(it, openFile), DeskType.of(12.5f), c.textSecondary) }
        val url = spec.url
        if (url != null) {
            Row(Modifier.pressable { uri.openUri(url) }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(LeashIcons.openExternal, null, Modifier.size(13.dp), tint = c.accent)
                Text(url, style = DeskType.trayDetail, color = c.accent, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            }
        } else if (q != null) {
            val choices = (q.kind as? FieldKind.Single)?.choices ?: (q.kind as? FieldKind.Multi)?.choices
            if (choices != null) Column(Modifier.heightIn(max = 220.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                choices.forEach { ch -> OptionRow(ch.title, answers.isSelected(q, ch), { onChange(answers.toggle(q, ch)) }, detail = ch.detail?.takeIf { it.isNotEmpty() }, multi = q.kind is FieldKind.Multi) }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val custom = q?.let { spec.custom(it) }
            if (spec.url == null && custom != null) {
                Row(Modifier.deskHover(6.dp).pressable { open(custom.name) }.padding(horizontal = 6.dp, vertical = 3.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Icon(LeashIcons.edit, null, Modifier.size(13.dp), tint = c.accent)
                    Text(stringResource(Res.string.chatd_question_other), style = DeskType.of(12f, FontWeight.Medium), color = c.accent)
                }
            }
            Spacer(Modifier.weight(1f))
            if (spec.url != null) {
                LeashButton(stringResource(Res.string.chatd_question_decline), { model.answerElicitation(request, "decline") }, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                LeashButton(stringResource(Res.string.chatd_question_done), { model.answerElicitation(request, "accept") }, style = ButtonStyle.Prominent, size = ButtonSize.Small)
            } else {
                LeashButton(stringResource(Res.string.chatd_question_skip), skip, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                LeashButton(stringResource(Res.string.chatd_question_submit), submit, style = ButtonStyle.Prominent, size = ButtonSize.Small, enabled = answers.hasAnswer)
            }
        }
    }
}

/** The question's text under its title: its description, else the request's message, never the title again. */
private fun inlinePrompt(spec: ElicitationSpec, title: String?): String? {
    val detail = spec.questions.firstOrNull()?.detail?.trim()?.takeIf { it.isNotEmpty() }
    val message = spec.message?.trim()?.takeIf { it.isNotEmpty() }
    val picks = if (title == null) listOf(message, detail) else listOf(detail, message)
    return picks.filterNotNull().firstOrNull { it.lowercase() != title?.lowercase() }
}

/**
 * Every question at once (ios MacQuestionSheet): question-first cards, choices to click, a box for "Other", Ctrl+Enter to
 * submit. Esc and × only close it (the answers stay); Skip declines.
 */
@Composable
internal fun DesktopQuestionSheet(
    spec: ElicitationSpec,
    answers: ElicitationAnswers,
    onChange: (ElicitationAnswers) -> Unit,
    focusField: String?,
    submit: () -> Unit,
    skip: () -> Unit,
    close: () -> Unit,
) {
    val c = Leash.colors
    val count = spec.questions.size
    val openFile = LocalOpenFile.current
    DesktopWindowSheet(close, maxWidth = 620.dp) {
        Column(Modifier.onPreviewKeyEvent { e ->
            if (e.type == KeyEventType.KeyDown && e.key == Key.Enter && e.isCtrlPressed) { submit(); true } else false
        }) {
            SheetHeader(
                stringResource(Res.string.chatd_question_title), close = close,
                subtitle = if (count > 1) stringResource(Res.string.chatd_question_answer_n, count.toString()) else stringResource(Res.string.chatd_question_choose),
            )
            Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                val showMessage = spec.message?.trim()?.takeIf { m -> m.isNotEmpty() && spec.questions.none { it.title.trim().equals(m, ignoreCase = true) } }
                showMessage?.let { InlineText(rememberInline(it, openFile), DeskType.of(13f), c.textPrimary) }
                spec.questions.forEach { q -> QuestionCard(spec, q, answers, onChange, focusField) }
            }
            SheetFooter(leading = {
                Text(stringResource(Res.string.chatd_question_keys), style = DeskType.meta, color = c.textTertiary)
            }) {
                val answered = answers.answeredCount(spec)
                if (count > 1) Text(stringResource(Res.string.chatd_question_answered, answered.toString(), count.toString()), style = DeskType.stats, color = c.textSecondary)
                LeashButton(stringResource(Res.string.chatd_question_skip), skip, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                LeashButton(stringResource(Res.string.chatd_question_submit), submit, style = ButtonStyle.Prominent, size = ButtonSize.Small)
            }
        }
    }
}

@Composable
private fun QuestionCard(spec: ElicitationSpec, q: ElicitField, answers: ElicitationAnswers, onChange: (ElicitationAnswers) -> Unit, focusField: String?) {
    val c = Leash.colors
    Column(Modifier.fillMaxWidth().sheetRaised().padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(q.title, Modifier.weight(1f), style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
            if (q.kind is FieldKind.Multi) Text(stringResource(Res.string.chatd_question_multi), style = DeskType.meta, color = c.textTertiary)
        }
        q.detail?.takeIf { it.isNotEmpty() }?.let { Text(it, style = DeskType.of(12.5f), color = c.textSecondary) }
        when (val k = q.kind) {
            is FieldKind.Single -> Choices(q, k.choices, answers, onChange)
            is FieldKind.Multi -> Choices(q, k.choices, answers, onChange)
            FieldKind.Bool -> Row(verticalAlignment = Alignment.CenterVertically) {
                Text(q.title, Modifier.weight(1f), style = DeskType.trayBody, color = c.textPrimary)
                LeashSwitch(answers.values[q.name].bool ?: q.defaultValue.bool ?: false, { onChange(answers.with(q.name, JsonPrimitive(it))) })
            }
            FieldKind.Number -> {
                var typed by remember(q.name) { mutableStateOf(answers.values[q.name].double?.let { d -> if (d % 1.0 == 0.0) d.toLong().toString() else d.toString() } ?: "") }
                TextArea(typed, { t -> typed = t; onChange(answers.with(q.name, t.toDoubleOrNull()?.let { JsonPrimitive(it) })) }, q.detail ?: q.title, singleLine = true)
            }
            FieldKind.Text -> TextArea(answers.text(q), { onChange(answers.with(q.name, JsonPrimitive(it))) }, q.detail ?: q.title)
        }
        spec.custom(q)?.let { cf ->
            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(Modifier.weight(1f)) {
                    val focus = remember { FocusRequester() }
                    TextArea(answers.text(cf), { onChange(answers.with(cf.name, JsonPrimitive(it))) }, stringResource(Res.string.chatd_question_other_optional), Modifier.focusRequester(focus))
                    // "Other answer…" in the tray opens the sheet with the cursor in this box
                    if (cf.name == focusField) LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
                }
                if (answers.text(cf).isNotEmpty()) {
                    val clear = stringResource(Res.string.chatd_question_clear)
                    DeskTooltip(clear) {
                        Icon(LeashIcons.close, clear, Modifier.size(24.dp).deskHover(6.dp).pressable(onClickLabel = clear) { onChange(answers.with(cf.name, null)) }.padding(6.dp), tint = c.textTertiary)
                    }
                }
            }
        }
    }
}

@Composable
private fun Choices(q: ElicitField, choices: List<Choice>, answers: ElicitationAnswers, onChange: (ElicitationAnswers) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        choices.forEach { ch ->
            OptionRow(ch.title, answers.isSelected(q, ch), { onChange(answers.toggle(q, ch)) }, detail = ch.detail?.takeIf { it.isNotEmpty() }, multi = q.kind is FieldKind.Multi)
        }
    }
}
