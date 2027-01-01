package dev.leash.personal.desktop.settings

import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.ThoughtTranslationState
import dev.leash.personal.core.ThoughtTranslatorText
import dev.leash.personal.core.TranslationAvailability
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.tr_checking
import dev.leash.personal.desktop.res.tr_delete
import dev.leash.personal.desktop.res.tr_delete_tooltip
import dev.leash.personal.desktop.res.tr_download_pack
import dev.leash.personal.desktop.res.tr_downloading
import dev.leash.personal.desktop.res.tr_downloading_percent
import dev.leash.personal.desktop.res.tr_engine
import dev.leash.personal.desktop.res.tr_failed
import dev.leash.personal.desktop.res.tr_footer
import dev.leash.personal.desktop.res.tr_needs_download
import dev.leash.personal.desktop.res.tr_ready
import dev.leash.personal.desktop.res.tr_section
import dev.leash.personal.desktop.res.tr_stored
import dev.leash.personal.desktop.res.tr_target_language
import dev.leash.personal.desktop.res.tr_toggle
import dev.leash.personal.desktop.res.tr_toggle_download
import dev.leash.personal.desktop.res.tr_unsupported
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.welcome.AccentLinkButton
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashSwitch
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.res.Res as SharedRes
import dev.leash.personal.ui.res.retry
import org.jetbrains.compose.resources.stringResource

/**
 * On-device translation of Gemini's thoughts (Android's ThoughtTranslationSettingsSection). As there, turning it on downloads the
 * language pack; how much that is stands under the switch before. Leash keeps the packs itself on Windows, so it also deletes them.
 */
@Composable
internal fun ThoughtTranslationSection() {
    val c = Leash.colors
    val model = LocalDesktopShell.current.model
    val translator = model.thoughtTranslator
    val state by translator.state.collectAsState()
    LaunchedEffect(state.enabled, state.targetLanguage) { translator.refreshAvailability() }

    val language = ThoughtTranslatorText.languageLabel(state.targetLanguage)
    val size = translator.modelSize()?.let(FileLimits::sizeText).orEmpty()
    val missing = state.availability == TranslationAvailability.DownloadRequired
    FormSection(stringResource(Res.string.tr_section), footer = stringResource(Res.string.tr_footer)) {
        FormRow(
            stringResource(Res.string.tr_toggle),
            detail = if (missing && !state.enabled) stringResource(Res.string.tr_toggle_download, language, size) else null,
        ) { LeashSwitch(state.enabled, model::setTranslateThoughts, enabled = state.enabled || state.availability != TranslationAvailability.Unsupported) }
        if (state.enabled) {
            FormDivider()
            FormRow(stringResource(Res.string.tr_target_language)) { LanguagePicker(state.targetLanguage, language, model::setTranslateTargetLang) }
            FormDivider()
            FormRow(
                stringResource(Res.string.tr_engine),
                detail = if (state.downloadError != null) stringResource(Res.string.tr_failed) else null,
                detailColor = c.danger,
            ) { EngineStatus(state) }
            if (missing && !state.isDownloading) {
                FormDivider()
                FormBlock {
                    AccentLinkButton(
                        if (state.downloadError != null) stringResource(SharedRes.string.retry) else stringResource(Res.string.tr_download_pack, language, size),
                        if (state.downloadError != null) LeashIcons.refresh else null,
                    ) { translator.requestDownload() }
                }
            }
        }
        if (state.storedBytes > 0 && !state.isDownloading) {
            FormDivider()
            FormRow(stringResource(Res.string.tr_stored)) {
                Text(FileLimits.sizeText(state.storedBytes), style = DeskType.of(12.5f).tabular(), color = c.textSecondary)
                DeskTooltip(stringResource(Res.string.tr_delete_tooltip)) {
                    AccentLinkButton(stringResource(Res.string.tr_delete), null) {
                        model.setTranslateThoughts(false)
                        translator.deleteModels()
                    }
                }
            }
        }
    }
}

@Composable
private fun EngineStatus(state: ThoughtTranslationState) {
    val c = Leash.colors
    val style = DeskType.of(12.5f).tabular()
    val fraction = state.downloadFraction
    when {
        state.isDownloading -> {
            Spinner(size = 12.dp)
            Text(
                if (fraction == null) stringResource(Res.string.tr_downloading) else stringResource(Res.string.tr_downloading_percent, (fraction * 100).toInt()),
                style = style, color = c.textSecondary,
            )
        }
        state.availability == TranslationAvailability.Installed -> {
            FormDot(c.success)
            Text(stringResource(Res.string.tr_ready), style = style, color = c.textPrimary)
        }
        state.availability == TranslationAvailability.DownloadRequired -> {
            FormDot(c.attention)
            Text(stringResource(Res.string.tr_needs_download), style = style, color = c.textSecondary)
        }
        state.availability == TranslationAvailability.Unsupported -> Text(stringResource(Res.string.tr_unsupported), style = style, color = c.textSecondary)
        else -> Text(stringResource(Res.string.tr_checking), style = style, color = c.textTertiary)
    }
}

@Composable
private fun LanguagePicker(code: String, label: String, onPick: (String) -> Unit) {
    val c = Leash.colors
    var open by remember { mutableStateOf(false) }
    val shape = ContinuousShape(6.dp)
    Box {
        Row(
            Modifier.height(24.dp)
                .pressable(scale = PressScale.Compact, onClickLabel = stringResource(Res.string.tr_target_language)) { open = true }
                .border(1.dp, c.hairline, shape)
                .deskHover(cornerRadius = 6.dp)
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Text(label, style = DeskType.of(12.5f, FontWeight.Medium), color = c.textPrimary, maxLines = 1)
            Icon(LeashIcons.chevronDown, null, Modifier.size(12.dp), tint = c.textTertiary)
        }
        LeashMenu(open, { open = false }) {
            ThoughtTranslatorText.supportedTargets.forEach { option ->
                LeashMenuItem(option.nativeName, { open = false; onPick(option.code) }, checkable = true, checked = option.code == code)
            }
        }
    }
}
