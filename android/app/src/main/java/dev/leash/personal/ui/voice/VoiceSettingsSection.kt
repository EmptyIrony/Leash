package dev.leash.personal.ui.voice

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.voice.AndroidVoiceInput
import dev.leash.personal.core.voice.GeminiTranscribeClient
import dev.leash.personal.core.voice.GeminiTranscribeConfig
import dev.leash.personal.core.voice.GeminiTranscriptionMode
import dev.leash.personal.core.voice.VoiceLocaleChoice
import dev.leash.personal.core.voice.VoiceStrings
import dev.leash.personal.ui.components.SectionGap
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.FieldRow
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SectionFooter
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.components.ValueRow
import kotlinx.coroutines.launch

private const val AI_STUDIO_KEY_URL = "https://aistudio.google.com/apikey"

/**
 * Settings > Voice Input section for configuring Google AI Studio real-time transcription
 * (matches `IOSVoiceSettingsSection`).
 */
@Composable
fun VoiceSettingsSection(
    model: AppModel,
    includeTopGap: Boolean = true,
) {
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val context = LocalContext.current
    val clipboard = LocalClipboard.current
    val haptics = rememberHaptics()
    val scope = rememberCoroutineScope()

    var keyDraft by rememberSaveable { mutableStateOf(state.voiceApiKey) }
    var seeded by rememberSaveable { mutableStateOf(false) }
    var revealKey by rememberSaveable { mutableStateOf(false) }
    var isTesting by remember { mutableStateOf(false) }
    var testResult by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var langMenu by remember { mutableStateOf(false) }
    var showVocabSheet by remember { mutableStateOf(false) }

    LaunchedEffect(state.settingsLoaded, state.voiceApiKey) {
        if (state.settingsLoaded && (!seeded || keyDraft.trim() != state.voiceApiKey.trim())) {
            keyDraft = state.voiceApiKey
            seeded = true
        }
    }

    val hasApiKey = state.voiceApiKey.isNotBlank()
    val mode = GeminiTranscriptionMode.fromStored(state.voiceMode)
    val locale = VoiceLocaleChoice.fromStored(state.voiceLocale)
    val vocabTerms = remember(state.voiceCustomVocabulary) {
        AndroidVoiceInput.effectiveVocabulary(state.voiceCustomVocabulary)
    }

    if (includeTopGap) SectionGap()
    SectionHeader(title = VoiceStrings.voiceSectionTitle(), icon = Icons.Rounded.Mic)
    GroupCard {
        // 1. Live model indicator
        ValueRow(
            label = VoiceStrings.liveModelLabel(),
            trailing = {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier
                            .size(7.dp)
                            .clip(CircleShape)
                            .background(if (hasApiKey) c.success else c.attention),
                    )
                    Text(
                        text = GeminiTranscribeClient.MODEL_ID,
                        style = Leash.type.monoSmall,
                        color = c.textPrimary,
                    )
                }
            },
        )

        // 2. Masked API Key input with Paste / Show-Hide / Clear
        FieldRow(
            label = VoiceStrings.apiKeyLabel(),
            value = keyDraft,
            onValueChange = { raw ->
                keyDraft = raw
                val cleaned = raw.trim()
                if (state.voiceApiKey != cleaned) {
                    model.setVoiceApiKey(cleaned)
                }
                testResult = null
            },
            placeholder = VoiceStrings.apiKeyPlaceholder(),
            mono = true,
            visualTransformation = if (revealKey) VisualTransformation.None else PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
            trailing = {
                if (keyDraft.isEmpty()) {
                    Box(
                        modifier = Modifier
                            .pressable(scale = PressScale.Compact) {
                                scope.launch {
                                    val clip = clipboard.getClipEntry()?.clipData
                                        ?.takeIf { it.itemCount > 0 }
                                        ?.getItemAt(0)?.text?.toString()
                                        ?.trim()
                                    if (!clip.isNullOrEmpty()) {
                                        keyDraft = clip
                                        model.setVoiceApiKey(clip)
                                        testResult = null
                                        haptics.touch(Haptic.Selection)
                                    }
                                }
                            }
                            .clip(LeashShapes.capsule)
                            .background(c.controlFill)
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                    ) {
                        Text(
                            text = VoiceStrings.paste(),
                            style = Leash.type.caption.semibold(),
                            color = c.accent,
                        )
                    }
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        val toggleLabel = if (revealKey) VoiceStrings.hideApiKey() else VoiceStrings.showApiKey()
                        Box(
                            Modifier
                                .size(36.dp)
                                .pressable(onClickLabel = toggleLabel) { revealKey = !revealKey },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = if (revealKey) LeashIcons.hide else LeashIcons.show,
                                contentDescription = toggleLabel,
                                modifier = Modifier.size(18.dp),
                                tint = c.textSecondary,
                            )
                        }
                        val clearLabel = VoiceStrings.clearApiKey()
                        Box(
                            Modifier
                                .size(36.dp)
                                .pressable(onClickLabel = clearLabel) {
                                    keyDraft = ""
                                    model.setVoiceApiKey("")
                                    testResult = null
                                    haptics.touch(Haptic.Selection)
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Cancel,
                                contentDescription = clearLabel,
                                modifier = Modifier.size(18.dp),
                                tint = c.textTertiary,
                            )
                        }
                    }
                }
            },
        )

        // 3. Test Connection & Get API Key actions
        GroupRow(verticalPadding = 8.dp) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier = Modifier
                        .pressable(enabled = !isTesting && hasApiKey, scale = PressScale.Compact) {
                            val key = keyDraft.trim()
                            model.setVoiceApiKey(key)
                            isTesting = true
                            testResult = null
                            val cfg = GeminiTranscribeConfig(
                                apiKey = key,
                                languageCodes = locale.geminiLanguageCodes,
                                mode = mode,
                                customVocabulary = vocabTerms,
                            )
                            scope.launch {
                                val res = GeminiTranscribeClient.testConnection(cfg)
                                isTesting = false
                                res.onSuccess {
                                    testResult = true to VoiceStrings.testConnectionReady(GeminiTranscribeClient.MODEL_ID)
                                    haptics.touch(Haptic.Success)
                                }.onFailure { err ->
                                    testResult = false to (err.localizedMessage ?: err.javaClass.simpleName)
                                    haptics.touch(Haptic.Error)
                                }
                            }
                        }
                        .heightIn(min = 34.dp)
                        .clip(LeashShapes.capsule)
                        .background(if (hasApiKey && !isTesting) c.controlFill else c.restFill)
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (isTesting) {
                        Spinner(size = 13.dp, color = c.accent)
                    }
                    Text(
                        text = if (isTesting) VoiceStrings.testingConnection() else VoiceStrings.testConnection(),
                        style = Leash.type.subheadline.semibold(),
                        color = if (hasApiKey && !isTesting) c.accent else c.textTertiary,
                    )
                }

                Row(
                    modifier = Modifier
                        .pressable(scale = PressScale.Text) {
                            runCatching {
                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(AI_STUDIO_KEY_URL)))
                            }
                        }
                        .heightIn(min = 34.dp)
                        .padding(horizontal = 6.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Key,
                        contentDescription = null,
                        modifier = Modifier.size(15.dp),
                        tint = c.accent,
                    )
                    Text(
                        text = VoiceStrings.getApiKey(),
                        style = Leash.type.subheadline.medium(),
                        color = c.accent,
                    )
                }
            }
        }

        // Optional inline connection test result
        testResult?.let { (ok, message) ->
            GroupRow(minHeight = 40.dp, verticalPadding = 8.dp) {
                Icon(
                    imageVector = if (ok) LeashIcons.doneFilled else LeashIcons.warning,
                    contentDescription = null,
                    modifier = Modifier.size(16.dp),
                    tint = if (ok) c.success else c.danger,
                )
                Text(
                    text = message,
                    style = Leash.type.caption,
                    color = if (ok) c.success else c.danger,
                    modifier = Modifier.weight(1f),
                )
            }
        }

        // 4. Mode segmented control (SMART / Verbatim)
        GroupRow(verticalPadding = 10.dp) {
            Text(
                text = VoiceStrings.modeLabel(),
                style = Leash.type.body,
                color = c.textPrimary,
                modifier = Modifier.weight(1f),
            )
            SegmentedControl(
                options = listOf(
                    GeminiTranscriptionMode.Smart.shortLabel,
                    GeminiTranscriptionMode.Verbatim.shortLabel,
                ),
                selected = if (mode == GeminiTranscriptionMode.Smart) 0 else 1,
                onSelect = { idx ->
                    val chosen = if (idx == 0) GeminiTranscriptionMode.Smart else GeminiTranscriptionMode.Verbatim
                    model.setVoiceMode(chosen.storedValue)
                },
                modifier = Modifier.width(172.dp),
            )
        }

        // 5. Language picker (Auto / Chinese / English)
        Box {
            ValueRow(
                label = VoiceStrings.languageLabel(),
                value = locale.displayName,
                chevron = true,
                onClick = { langMenu = true },
            )
            LeashMenu(expanded = langMenu, onDismiss = { langMenu = false }) {
                VoiceLocaleChoice.entries.forEach { choice ->
                    LeashMenuItem(
                        text = choice.displayName,
                        onClick = {
                            langMenu = false
                            haptics.touch(Haptic.Selection)
                            model.setVoiceLocale(choice.storedValue)
                        },
                        checkable = true,
                        checked = choice == locale,
                    )
                }
            }
        }

        // 6. Custom Vocabulary editor trigger
        ValueRow(
            label = VoiceStrings.customVocabulary(),
            value = VoiceStrings.vocabCount(vocabTerms.size),
            chevron = true,
            last = true,
            onClick = { showVocabSheet = true },
        )
    }
    SectionFooter(VoiceStrings.settingsFooter(mode.description))

    if (showVocabSheet) {
        VoiceVocabularySheet(model = model, onDismiss = { showVocabSheet = false })
    }
}

/**
 * Focused sheet opened when tapping the composer's mic button before an AI Studio API Key is set
 * (matches `IOSVoiceSettingsSheet`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VoiceSettingsSheet(
    model: AppModel,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    LeashSheet(
        onDismiss = onDismiss,
        title = VoiceStrings.voiceSettingsTitle(),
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
        ) {
            VoiceSettingsSection(model = model, includeTopGap = false)
        }
    }
}
