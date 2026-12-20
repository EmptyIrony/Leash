package dev.leash.personal.ui.voice

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.voice.AndroidVoiceInput
import dev.leash.personal.core.voice.GeminiTranscriptionMode
import dev.leash.personal.core.voice.VoiceLocaleChoice
import dev.leash.personal.core.voice.VoiceStrings
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.voice_status_connecting_ai
import dev.leash.personal.ui.res.voice_status_polishing
import org.jetbrains.compose.resources.stringResource

// MARK: - Composer Voice Status Strip

/**
 * Compact status bar rendered inside the composer slab while actively capturing audio.
 * Shows real-time state (connecting / listening / finalizing) and a 1-tap language switcher.
 */
@Composable
fun VoiceStatusBar(
    model: AppModel,
    ownerId: String,
    tint: Color = Leash.colors.accent,
    onCycleLocale: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val snap by AndroidVoiceInput.shared.state.collectAsStateWithLifecycle()
    if (!snap.isActivelyCapturing(ownerId)) return

    val appState by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val context = LocalContext.current
    val haptics = rememberHaptics()
    val reduced = LocalReduceMotion.current

    val mode = GeminiTranscriptionMode.fromStored(appState.voiceMode)
    val locale = VoiceLocaleChoice.fromStored(appState.voiceLocale)
    val dotScale by animateFloatAsState(
        targetValue = if (reduced) 1f else 0.85f + snap.audioLevel * 0.45f,
        animationSpec = spring(dampingRatio = 0.72f, stiffness = 700f),
        label = "voiceStatusDot",
    )

    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 8.dp)
            .padding(top = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.weight(1f),
        ) {
            when {
                snap.isFinalizing -> {
                    Spinner(size = 12.dp, color = tint)
                    Text(
                        text = stringResource(Res.string.voice_status_polishing),
                        style = Leash.type.caption.medium(),
                        color = tint,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                snap.isConnecting -> {
                    Spinner(size = 12.dp, color = c.danger)
                    Text(
                        text = stringResource(Res.string.voice_status_connecting_ai),
                        style = Leash.type.caption.medium(),
                        color = c.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                else -> {
                    Box(
                        Modifier
                            .size(6.dp)
                            .scale(dotScale)
                            .shadow(3.dp, CircleShape, ambientColor = c.danger, spotColor = c.danger)
                            .clip(CircleShape)
                            .background(c.danger),
                    )
                    Text(
                        text = if (mode == GeminiTranscriptionMode.Smart) {
                            VoiceStrings.statusSmartBadge()
                        } else {
                            VoiceStrings.statusVerbatimBadge()
                        },
                        style = Leash.type.caption.medium(),
                        color = c.danger,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }

        if (!snap.isFinalizing) {
            val switchLabel = VoiceStrings.switchLocaleLabel()
            Box(
                modifier = Modifier
                    .semantics {
                        contentDescription = switchLabel
                        role = Role.Button
                    }
                    .pressable(scale = PressScale.Compact) {
                        haptics.touch(Haptic.Selection)
                        if (onCycleLocale != null) {
                            onCycleLocale()
                        } else {
                            AndroidVoiceInput.shared.cycleLocale(model = model, context = context)
                        }
                    }
                    .clip(LeashShapes.capsule)
                    .background(c.danger.copy(alpha = 0.14f))
                    .padding(horizontal = 8.dp, vertical = 3.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = locale.shortLabel,
                    style = Leash.type.caption2.semibold(),
                    color = c.danger,
                    maxLines = 1,
                )
            }
        }
    }
}

// MARK: - Composer Microphone / Waveform Stop Button

/**
 * Compact 34 dp mic button that morphs smoothly into a danger-tinted capsule pill with live 4-bar
 * amplitude waveform + stop icon while recording (matches `IOSVoiceButton`).
 */
@Composable
fun VoiceButton(
    model: AppModel,
    ownerId: String,
    currentDraft: String,
    enabled: Boolean = true,
    onDraftUpdate: (String) -> Unit,
    onStartCapture: () -> Unit = {},
    onError: (String) -> Unit = {},
    onMissingApiKey: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val snap by AndroidVoiceInput.shared.state.collectAsStateWithLifecycle()
    val appState by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val context = LocalContext.current
    val haptics = rememberHaptics()

    val latestDraft by rememberUpdatedState(currentDraft)
    val latestOnDraftUpdate by rememberUpdatedState(onDraftUpdate)
    val latestOnStartCapture by rememberUpdatedState(onStartCapture)
    val latestOnError by rememberUpdatedState(onError)
    val latestOnMissingApiKey by rememberUpdatedState(onMissingApiKey)

    val activeHere = snap.isActivelyCapturing(ownerId)
    val hasApiKey = appState.voiceApiKey.isNotBlank()
    val isInteractive = (enabled || activeHere) && !snap.isFinalizing

    // Subtle selection tick when SMART polish completes on this composer.
    LaunchedEffect(snap.isShowingPolishCompletion, snap.activeOwnerId) {
        if (snap.isShowingPolishCompletion && snap.activeOwnerId == ownerId) {
            haptics.touch(Haptic.Selection)
        }
    }

    val permissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            latestOnStartCapture()
            haptics.touch(Haptic.Light)
            AndroidVoiceInput.shared.toggle(
                context = context,
                model = model,
                ownerId = ownerId,
                currentDraft = latestDraft,
                onDraftUpdate = latestOnDraftUpdate,
                onError = latestOnError,
                onMissingApiKey = latestOnMissingApiKey,
            )
        } else {
            haptics.touch(Haptic.Error)
            latestOnError(VoiceStrings.micPermissionDenied())
        }
    }

    val bgColor by animateColorAsState(
        targetValue = if (activeHere) c.danger.copy(alpha = 0.90f) else Color.Transparent,
        animationSpec = Motion.quick(),
        label = "voiceBtnBg",
    )
    val fgColor by animateColorAsState(
        targetValue = when {
            activeHere -> Color.White
            hasApiKey -> c.textSecondary
            else -> c.textTertiary
        },
        animationSpec = Motion.quick(),
        label = "voiceBtnFg",
    )
    val a11yLabel = if (activeHere) VoiceStrings.stopVoiceLabel() else VoiceStrings.startVoiceLabel()

    Box(
        modifier = modifier
            .heightIn(min = 48.dp)
            .defaultMinSize(minWidth = 40.dp)
            .semantics {
                contentDescription = a11yLabel
                role = Role.Button
            }
            .pressable(enabled = isInteractive, scale = PressScale.Compact) {
                if (activeHere) {
                    haptics.touch(Haptic.Light)
                    AndroidVoiceInput.shared.toggle(
                        context = context,
                        model = model,
                        ownerId = ownerId,
                        currentDraft = latestDraft,
                        onDraftUpdate = latestOnDraftUpdate,
                        onError = latestOnError,
                        onMissingApiKey = latestOnMissingApiKey,
                    )
                } else if (!hasApiKey) {
                    haptics.touch(Haptic.Warning)
                    latestOnMissingApiKey()
                } else if (
                    ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                    PackageManager.PERMISSION_GRANTED
                ) {
                    latestOnStartCapture()
                    haptics.touch(Haptic.Light)
                    AndroidVoiceInput.shared.toggle(
                        context = context,
                        model = model,
                        ownerId = ownerId,
                        currentDraft = latestDraft,
                        onDraftUpdate = latestOnDraftUpdate,
                        onError = latestOnError,
                        onMissingApiKey = latestOnMissingApiKey,
                    )
                } else {
                    permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                }
            }
            .alpha(if (isInteractive || activeHere) 1f else 0.45f),
        contentAlignment = Alignment.Center,
    ) {
        val pillModifier = Modifier
            .animateContentSize(Motion.quick())
            .height(34.dp)
            .defaultMinSize(minWidth = 34.dp)
            .clip(LeashShapes.capsule)
            .background(bgColor)
            .then(
                if (activeHere) {
                    Modifier.border(0.75.dp, Color.White.copy(alpha = 0.22f), LeashShapes.capsule)
                } else {
                    Modifier
                },
            )
            .padding(horizontal = if (activeHere) 11.dp else 0.dp)

        Box(modifier = pillModifier, contentAlignment = Alignment.Center) {
            val visualState = when {
                activeHere && snap.isFinalizing -> 2
                activeHere -> 1
                else -> 0
            }
            val quickFade = Motion.quick<Float>()
            AnimatedContent(
                targetState = visualState,
                transitionSpec = { fadeIn(quickFade) togetherWith fadeOut(quickFade) },
                label = "voiceBtnContent",
            ) { modeState ->
                when (modeState) {
                    2 -> Spinner(size = 14.dp, color = Color.White)
                    1 -> Row(
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        VoiceMeter(level = snap.audioLevel)
                        Icon(
                            imageVector = Icons.Rounded.Stop,
                            contentDescription = null,
                            tint = Color.White,
                            modifier = Modifier.size(12.dp),
                        )
                    }
                    else -> Icon(
                        imageVector = Icons.Rounded.Mic,
                        contentDescription = null,
                        tint = fgColor,
                        modifier = Modifier.size(20.dp),
                    )
                }
            }
        }
    }
}

/** Real microphone-reactive 4-bar waveform moving strictly with live voice amplitude. */
@Composable
private fun VoiceMeter(level: Float, modifier: Modifier = Modifier) {
    val reduced = LocalReduceMotion.current
    val weights = VOICE_METER_WEIGHTS
    Row(
        modifier = modifier.height(14.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        weights.forEachIndexed { idx, w ->
            val targetH = if (reduced) {
                (6f + 4f * w).dp
            } else {
                (3.5f + level * 11.5f * w).coerceIn(3.5f, 14f).dp
            }
            val barHeight by animateDpAsState(
                targetValue = targetH,
                animationSpec = spring(dampingRatio = 0.72f, stiffness = 800f),
                label = "meterBar$idx",
            )
            Box(
                Modifier
                    .width(2.2.dp)
                    .height(barHeight)
                    .clip(LeashShapes.capsule)
                    .background(Color.White),
            )
        }
    }
}

private val VOICE_METER_WEIGHTS = floatArrayOf(0.55f, 1.0f, 0.78f, 0.45f)
