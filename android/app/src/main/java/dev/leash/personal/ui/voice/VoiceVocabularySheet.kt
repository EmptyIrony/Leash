package dev.leash.personal.ui.voice

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.voice.AndroidVoiceInput
import dev.leash.personal.core.voice.GeminiTranscribeClient
import dev.leash.personal.core.voice.VoiceStrings
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SectionFooter
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.TextArea

/**
 * Bottom sheet for editing custom vocabulary terms sent to Gemini Live, with batch quick-add,
 * live term counter, Reset to Defaults, and Clear (matches `IOSVoiceVocabularyView`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VoiceVocabularySheet(
    model: AppModel,
    onDismiss: () -> Unit,
) {
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val haptics = rememberHaptics()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    var vocabDraft by rememberSaveable { mutableStateOf(AndroidVoiceInput.resolveVocabularyRaw(state.voiceCustomVocabulary)) }
    var newTerm by rememberSaveable { mutableStateOf("") }
    val parsedTerms = remember(vocabDraft) { AndroidVoiceInput.parseVocabulary(vocabDraft) }

    fun addNewTerms() {
        val trimmed = newTerm.trim()
        if (trimmed.isEmpty()) return
        val updated = AndroidVoiceInput.appendVocabularyTerms(
            existingRaw = vocabDraft.ifEmpty { AndroidVoiceInput.EXPLICITLY_CLEARED_VOCAB },
            incomingInput = trimmed,
        )
        vocabDraft = updated
        model.setVoiceCustomVocabulary(updated.ifEmpty { AndroidVoiceInput.EXPLICITLY_CLEARED_VOCAB })
        newTerm = ""
        haptics.touch(Haptic.Selection)
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = VoiceStrings.customVocabulary(),
        doneLabel = VoiceStrings.done(),
        onDone = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            SectionHeader(title = VoiceStrings.quickAddHeader())
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextArea(
                    value = newTerm,
                    onValueChange = { newTerm = it },
                    placeholder = VoiceStrings.quickAddPlaceholder(),
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
                    modifier = Modifier.weight(1f),
                )
                LeashButton(
                    text = VoiceStrings.add(),
                    onClick = { addNewTerms() },
                    style = ButtonStyle.Tinted,
                    size = ButtonSize.Regular,
                    enabled = newTerm.isNotBlank(),
                )
            }

            SectionHeader(
                title = VoiceStrings.vocabContentHeader(),
                trailing = {
                    Text(
                        text = "${parsedTerms.size} / ${GeminiTranscribeClient.MAX_VOCABULARY_TERMS}",
                        style = Leash.type.caption.tabular(),
                        color = c.textTertiary,
                    )
                },
            )
            Box(Modifier.padding(horizontal = 16.dp)) {
                TextArea(
                    value = vocabDraft,
                    onValueChange = { updated ->
                        vocabDraft = updated
                        model.setVoiceCustomVocabulary(
                            if (updated.isBlank()) AndroidVoiceInput.EXPLICITLY_CLEARED_VOCAB else updated,
                        )
                    },
                    placeholder = VoiceStrings.vocabEditorPlaceholder(),
                    singleLine = false,
                    maxLines = 10,
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
                )
            }
            SectionFooter(VoiceStrings.vocabFooter())

            Spacer(Modifier.height(4.dp))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                LeashButton(
                    text = VoiceStrings.resetDefaultVocab(),
                    onClick = {
                        val defaults = AndroidVoiceInput.defaultVocabularyText
                        vocabDraft = defaults
                        model.setVoiceCustomVocabulary(defaults)
                        haptics.touch(Haptic.Selection)
                    },
                    style = ButtonStyle.Tinted,
                    size = ButtonSize.Regular,
                    modifier = Modifier.weight(1f),
                )
                LeashButton(
                    text = VoiceStrings.clearVocab(),
                    onClick = {
                        vocabDraft = ""
                        model.setVoiceCustomVocabulary(AndroidVoiceInput.EXPLICITLY_CLEARED_VOCAB)
                        haptics.touch(Haptic.Selection)
                    },
                    style = ButtonStyle.Destructive,
                    size = ButtonSize.Regular,
                    enabled = parsedTerms.isNotEmpty(),
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }
}
