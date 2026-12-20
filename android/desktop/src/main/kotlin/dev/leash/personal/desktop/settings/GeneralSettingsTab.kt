package dev.leash.personal.desktop.settings

import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.voice.GeminiTranscribeClient
import dev.leash.personal.core.voice.GeminiTranscribeConfig
import dev.leash.personal.core.voice.GeminiTranscriptionMode
import dev.leash.personal.core.voice.VoiceLocaleChoice
import dev.leash.personal.core.voice.VoiceStrings
import dev.leash.personal.core.voice.VoiceVocabulary
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.ambient.DesktopAmbientPill
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.ShellCommand
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.set_feel
import dev.leash.personal.desktop.res.set_feel_footer
import dev.leash.personal.desktop.res.set_pill
import dev.leash.personal.desktop.res.set_pill_always
import dev.leash.personal.desktop.res.set_ignition
import dev.leash.personal.desktop.res.set_notif_footer
import dev.leash.personal.desktop.res.set_notif_on
import dev.leash.personal.desktop.res.set_notif_open
import dev.leash.personal.desktop.res.set_notif_unavailable
import dev.leash.personal.desktop.res.set_notifications
import dev.leash.personal.desktop.res.set_reading
import dev.leash.personal.desktop.res.set_reading_sample
import dev.leash.personal.desktop.res.set_reset
import dev.leash.personal.desktop.res.set_status
import dev.leash.personal.desktop.res.set_text_bigger
import dev.leash.personal.desktop.res.set_text_pt
import dev.leash.personal.desktop.res.set_text_size
import dev.leash.personal.desktop.res.set_text_smaller
import dev.leash.personal.desktop.team.TeamTabsPicker
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopTextScale
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.welcome.AccentLinkButton
import dev.leash.personal.desktop.welcome.FieldClearButton
import dev.leash.personal.desktop.welcome.LocalWelcomeEnvironment
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSwitch
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource
import androidx.compose.ui.window.isTraySupported

private const val AI_STUDIO_KEY_URL = "https://aistudio.google.com/apikey"
private const val WINDOWS_NOTIFICATION_SETTINGS = "ms-settings:notifications"

/**
 * General (ios MacGeneralSettingsTab): reading size, voice input (AI Studio live transcription), the launch ignition and
 * the ambient pill, notifications. The Mac's local SenseVoice engine, thought translation and sidebar thread toggle are not here.
 */
@Composable
internal fun GeneralSettingsTab() {
    ReadingSection()
    VoiceSection()
    FeelSection()
    NotificationsSection()
}

@Composable
private fun ReadingSection() {
    val c = Leash.colors
    val scale = LocalDesktopShell.current.textScale
    FormSection(stringResource(Res.string.set_reading)) {
        FormRow(stringResource(Res.string.set_text_size)) {
            StepButton(Icons.Rounded.Remove, stringResource(Res.string.set_text_smaller), scale.step > DesktopTextScale.RANGE.first) { scale.zoomOut() }
            Text(
                stringResource(Res.string.set_text_pt, DeskType.readingSize(scale.step).value.toInt()),
                style = DeskType.of(12.5f, FontWeight.Medium).tabular(),
                color = c.textPrimary,
                modifier = Modifier.width(44.dp),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
            StepButton(Icons.Rounded.Add, stringResource(Res.string.set_text_bigger), scale.step < DesktopTextScale.RANGE.last) { scale.zoomIn() }
            AccentLinkButton(stringResource(Res.string.set_reset), null, enabled = scale.step != 0) { scale.reset() }
        }
        FormDivider()
        FormBlock {
            Text(
                stringResource(Res.string.set_reading_sample),
                style = DeskType.of(DeskType.readingSize(scale.step).value),
                color = c.textSecondary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** A small bordered square with a glyph (ios .bordered .small). */
@Composable
private fun StepButton(icon: ImageVector, label: String, enabled: Boolean, onClick: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(6.dp)
    DeskTooltip(label) {
        Box(
            Modifier.size(24.dp)
                .alpha(if (enabled) 1f else 0.4f)
                .pressable(enabled, PressScale.Compact, onClickLabel = label, onClick = onClick)
                .border(1.dp, c.hairline, shape)
                .deskHover(cornerRadius = 6.dp),
            contentAlignment = Alignment.Center,
        ) { Icon(icon, label, Modifier.size(14.dp), tint = c.textPrimary) }
    }
}

@Composable
private fun VoiceSection() {
    val c = Leash.colors
    val model = LocalDesktopShell.current.model
    val state by model.state.collectAsState()
    val scope = rememberCoroutineScope()
    val clipboardText = LocalWelcomeEnvironment.current.clipboardText
    var keyDraft by remember { mutableStateOf(state.voiceApiKey) }
    var reveal by remember { mutableStateOf(false) }
    var testing by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var newTerm by remember { mutableStateOf("") }
    val hasKey = state.voiceApiKey.isNotBlank()
    val mode = GeminiTranscriptionMode.fromStored(state.voiceMode)
    val locale = VoiceLocaleChoice.fromStored(state.voiceLocale)
    // the editor's own text, so typing (and IME composition) is not round-tripped through the model; Add, Reset and Clear re-seed it
    var vocabDraft by remember { mutableStateOf(VoiceVocabulary.resolveRaw(state.voiceCustomVocabulary)) }
    fun setVocabulary(raw: String) {
        model.setVoiceCustomVocabulary(raw)
        vocabDraft = VoiceVocabulary.resolveRaw(raw)
    }
    val terms = remember(state.voiceCustomVocabulary) { VoiceVocabulary.effective(state.voiceCustomVocabulary) }

    fun setKey(raw: String) {
        keyDraft = raw
        model.setVoiceApiKey(raw.trim())
        result = null
    }
    fun addTerms() {
        if (newTerm.isBlank()) return
        setVocabulary(VoiceVocabulary.appendTerms(state.voiceCustomVocabulary, newTerm).ifEmpty { VoiceVocabulary.EXPLICITLY_CLEARED })
        newTerm = ""
    }
    fun test() {
        val key = keyDraft.trim()
        model.setVoiceApiKey(key)
        testing = true
        result = null
        scope.launch {
            val res = GeminiTranscribeClient.testConnection(GeminiTranscribeConfig(key, locale.geminiLanguageCodes, mode, terms))
            testing = false
            result = res.fold({ true to VoiceStrings.testConnectionReady(GeminiTranscribeClient.MODEL_ID) }, { false to (it.message ?: it::class.simpleName.orEmpty()) })
        }
    }

    FormSection(VoiceStrings.voiceSectionTitle(), footer = VoiceStrings.settingsFooter(mode.description)) {
        FormRow(VoiceStrings.liveModelLabel()) {
            FormDot(if (hasKey) c.success else c.attention)
            Text(GeminiTranscribeClient.MODEL_ID, style = DeskType.of(12f, FontWeight.Medium, mono = true), color = c.textPrimary, maxLines = 1)
        }
        FormDivider()
        FormBlock {
            Text(VoiceStrings.apiKeyLabel(), style = DeskType.of(13f), color = c.textPrimary)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FormField(keyDraft, ::setKey, VoiceStrings.apiKeyPlaceholder(), Modifier.weight(1f), secret = !reveal, mono = true)
                if (keyDraft.isEmpty()) {
                    AccentLinkButton(VoiceStrings.paste(), LeashIcons.copy) { clipboardText()?.trim()?.takeIf { it.isNotEmpty() }?.let(::setKey) }
                } else {
                    val toggle = if (reveal) VoiceStrings.hideApiKey() else VoiceStrings.showApiKey()
                    DeskTooltip(toggle) {
                        Icon(
                            if (reveal) LeashIcons.hide else LeashIcons.show, toggle,
                            Modifier.size(16.dp).pressable(onClickLabel = toggle) { reveal = !reveal },
                            tint = c.textSecondary,
                        )
                    }
                    FieldClearButton(VoiceStrings.clearApiKey(), size = 15.dp) { setKey("") }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LeashButton(
                    if (testing) VoiceStrings.testingConnection() else VoiceStrings.testConnection(), ::test,
                    style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = hasKey && !testing,
                )
                if (testing) Spinner(size = 13.dp)
                AccentLinkButton(VoiceStrings.getApiKey(), Icons.Rounded.Key) { scope.launch { DesktopOpener.openUrl(AI_STUDIO_KEY_URL) } }
                Spacer(Modifier.weight(1f))
            }
            result?.let { (ok, message) ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(if (ok) LeashIcons.doneFilled else LeashIcons.warning, null, Modifier.size(14.dp), tint = if (ok) c.success else c.danger)
                    Text(message, style = DeskType.of(11.5f), color = if (ok) c.success else c.danger)
                }
            }
        }
        FormDivider()
        FormRow(VoiceStrings.modeLabel()) {
            val modes = GeminiTranscriptionMode.entries
            TeamTabsPicker(modes.map { it.shortLabel }, modes.indexOf(mode)) { model.setVoiceMode(modes[it].storedValue) }
        }
        FormDivider()
        FormRow(VoiceStrings.languageLabel()) {
            val locales = VoiceLocaleChoice.entries
            TeamTabsPicker(locales.map { it.displayName }, locales.indexOf(locale)) { model.setVoiceLocale(locales[it].storedValue) }
        }
        FormDivider()
        FormBlock {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(VoiceStrings.customVocabulary(), style = DeskType.of(13f), color = c.textPrimary)
                Text(VoiceStrings.vocabCount(terms.size), style = DeskType.of(11.5f).tabular(), color = c.textTertiary)
                Spacer(Modifier.weight(1f))
                AccentLinkButton(VoiceStrings.resetDefaultVocab(), null) { setVocabulary(VoiceVocabulary.defaultText) }
                AccentLinkButton(VoiceStrings.clearVocab(), null, enabled = terms.isNotEmpty()) { setVocabulary(VoiceVocabulary.EXPLICITLY_CLEARED) }
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FormField(newTerm, { newTerm = it }, VoiceStrings.quickAddPlaceholder(), Modifier.weight(1f).onEnter(::addTerms))
                LeashButton(VoiceStrings.add(), ::addTerms, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = newTerm.isNotBlank())
            }
            FormField(
                vocabDraft,
                {
                    vocabDraft = it
                    model.setVoiceCustomVocabulary(if (it.isBlank()) VoiceVocabulary.EXPLICITLY_CLEARED else it)
                },
                VoiceStrings.vocabEditorPlaceholder(),
                Modifier.fillMaxWidth(),
                mono = true,
                singleLine = false,
                minLines = 4,
                maxLines = 4,
            )
            Text(VoiceStrings.vocabFooter(), style = DeskType.of(11.5f), color = c.textTertiary)
        }
    }
}

@Composable
private fun FeelSection() {
    val model = LocalDesktopShell.current.model
    val state by model.state.collectAsState()
    FormSection(stringResource(Res.string.set_feel), footer = stringResource(Res.string.set_feel_footer)) {
        FormRow(stringResource(Res.string.set_ignition)) { LeashSwitch(state.ignitionEnabled, model::setIgnitionEnabled) }
        val pill = LocalDesktopShell.current.ambientPill as? DesktopAmbientPill ?: return@FormSection
        FormDivider()
        FormRow(stringResource(Res.string.set_pill)) { LeashSwitch(pill.isEnabled, onCheckedChange = { pill.isEnabled = it }) }
        if (pill.isEnabled) {
            FormDivider()
            FormRow(stringResource(Res.string.set_pill_always, ShellCommand.AmbientPill.shortcutLabel.orEmpty())) {
                LeashSwitch(pill.alwaysShow, onCheckedChange = { pill.alwaysShow = it })
            }
        }
    }
}

/** Windows shows Leash's alerts from the notification area; with no tray there is nowhere to show them. */
@Composable
private fun NotificationsSection() {
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val on = isTraySupported
    FormSection(stringResource(Res.string.set_notifications), footer = stringResource(Res.string.set_notif_footer)) {
        FormRow(stringResource(Res.string.set_status)) {
            Text(
                stringResource(if (on) Res.string.set_notif_on else Res.string.set_notif_unavailable),
                style = DeskType.of(13f),
                color = if (on) c.success else c.textSecondary,
            )
        }
        FormDivider()
        FormBlock {
            LeashButton(
                stringResource(Res.string.set_notif_open),
                { scope.launch { DesktopOpener.openUrl(WINDOWS_NOTIFICATION_SETTINGS) } },
                style = ButtonStyle.Tinted,
                size = ButtonSize.Small,
            )
        }
    }
}
