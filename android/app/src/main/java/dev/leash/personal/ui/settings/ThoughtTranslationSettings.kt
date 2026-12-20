package dev.leash.personal.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.ThoughtTranslator
import dev.leash.personal.core.ThoughtTranslatorText
import dev.leash.personal.core.TranslationAvailability
import dev.leash.personal.ui.components.SectionGap
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.SectionFooter
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.ToggleRow
import dev.leash.personal.ui.design.components.ValueRow
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.thought_translation_downloading_pack
import org.jetbrains.compose.resources.stringResource

/**
 * On-device Gemini thought translation settings powered by Google ML Kit (English -> target language).
 * Enabling for the first time automatically downloads the offline ML Kit language pack.
 */
@Composable
internal fun ThoughtTranslationSettingsSection(model: AppModel) {
    val translator = model.thoughtTranslator
    val trState by translator.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    var langMenu by remember { mutableStateOf(false) }

    LaunchedEffect(trState.enabled, trState.targetLanguage) {
        if (trState.enabled) translator.refreshAvailability()
    }

    val targetLabel = ThoughtTranslatorText.languageLabel(trState.targetLanguage)
    val needsDownload = trState.availability == TranslationAvailability.DownloadRequired
    val showDownloadRow = trState.enabled && (needsDownload || trState.isDownloading)

    SectionGap()
    SectionHeader(stringResource(R.string.thought_translation_section))
    GroupCard {
        ToggleRow(
            stringResource(R.string.thought_translation_toggle),
            trState.enabled,
            { model.setTranslateThoughts(it) },
            last = !trState.enabled,
        )
        if (trState.enabled) {
            Box {
                ValueRow(
                    stringResource(R.string.thought_translation_target_lang),
                    value = targetLabel,
                    chevron = true,
                    onClick = { langMenu = true },
                )
                LeashMenu(langMenu, { langMenu = false }) {
                    ThoughtTranslatorText.supportedTargets.forEach { opt ->
                        LeashMenuItem(
                            opt.nativeName,
                            { langMenu = false; model.setTranslateTargetLang(opt.code) },
                            checkable = true,
                            checked = opt.code == trState.targetLanguage,
                        )
                    }
                }
            }
            ValueRow(
                stringResource(R.string.thought_translation_engine),
                last = !showDownloadRow && trState.downloadError == null,
                trailing = {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        when {
                            trState.isDownloading -> {
                                Spinner(size = 12.dp)
                                Text(stringResource(R.string.thought_translation_downloading), style = Leash.type.subheadline, color = c.textSecondary)
                            }
                            trState.availability == TranslationAvailability.Installed -> {
                                Box(Modifier.size(7.dp).clip(CircleShape).background(c.success))
                                Text(stringResource(R.string.thought_translation_ready), style = Leash.type.subheadline, color = c.textPrimary)
                            }
                            trState.availability == TranslationAvailability.DownloadRequired -> {
                                Box(Modifier.size(7.dp).clip(CircleShape).background(c.attention))
                                Text(stringResource(R.string.thought_translation_needs_download), style = Leash.type.subheadline, color = c.textSecondary)
                            }
                            trState.availability == TranslationAvailability.Unsupported -> {
                                Text(stringResource(R.string.thought_translation_unsupported), style = Leash.type.subheadline, color = c.textSecondary)
                            }
                            else -> {
                                Text(stringResource(R.string.thought_translation_checking), style = Leash.type.subheadline, color = c.textTertiary)
                            }
                        }
                    }
                },
            )
            if (showDownloadRow) {
                ValueRow(
                    if (trState.isDownloading) stringResource(Res.string.thought_translation_downloading_pack)
                    else stringResource(R.string.thought_translation_download_pack, targetLabel),
                    labelColor = if (trState.isDownloading) c.textTertiary else c.accent,
                    last = trState.downloadError == null,
                    onClick = if (trState.isDownloading) null else ({ translator.requestDownload(userInitiated = true) }),
                    trailing = if (trState.isDownloading) ({ Spinner(size = 14.dp, modifier = Modifier.padding(start = 6.dp)) }) else null,
                )
            }
            trState.downloadError?.let { err ->
                NoteRow(err, c.danger)
            }
        }
    }
    SectionFooter(stringResource(R.string.thought_translation_footer))
}
