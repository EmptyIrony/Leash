package dev.leash.personal.ui.quota

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Clock
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.ToastCenter
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.res.done
import dev.leash.personal.ui.res.usage_period_today
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.copied
import org.jetbrains.compose.resources.stringResource

/**
 * Interactive 3D Holographic Obsidian Orbit Debrief sheet mirroring iOS `IOSDailyReceiptSheet.swift`
 * and `IOSDailyReceiptCard.swift` (with Light Mode & contrast fixes from `742fa91`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DailyReceiptSheet(
    model: AppModel,
    initialPeriod: UsagePeriod = UsagePeriod.Today,
    onDismiss: () -> Unit,
) {
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val haptics = rememberHaptics()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var period by remember { mutableStateOf(if (initialPeriod == UsagePeriod.Today) UsagePeriod.Today else UsagePeriod.Days7) }
    var report by remember { mutableStateOf(state.usageReports[period]) }
    var loading by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }

    LaunchedEffect(period) {
        report = state.usageReports[period]
        loading = true
        val fetched = model.refreshUsage(period)
        if (fetched != null) report = fetched
        loading = false
    }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1600L)
            copied = false
        }
    }

    // 3D holographic tilt pointer (0.5, 0.5 = resting center)
    var tilting by remember { mutableStateOf(false) }
    var pointerX by remember { mutableFloatStateOf(0.5f) }
    var pointerY by remember { mutableFloatStateOf(0.5f) }
    val targetRotY = if (tilting && !reduced) ((pointerX - 0.5f) * 20f).coerceIn(-10f, 10f) else 0f
    val targetRotX = if (tilting && !reduced) ((0.5f - pointerY) * 20f).coerceIn(-10f, 10f) else 0f
    val rotX by animateFloatAsState(targetRotX, Motion.jellyTilt(), label = "tiltX")
    val rotY by animateFloatAsState(targetRotY, Motion.jellyTilt(), label = "tiltY")
    val sheenX by animateFloatAsState(if (tilting) pointerX else 0.22f, Motion.jellyTilt(), label = "sheenX")
    val sheenY by animateFloatAsState(if (tilting) pointerY else 0.14f, Motion.jellyTilt(), label = "sheenY")

    val cardLayer = rememberGraphicsLayer()
    val activeReport = report
    val copiedToast = stringResource(Res.string.copied)

    fun exportPng(share: Boolean) {
        val r = activeReport ?: return
        if (exporting) return
        exporting = true
        scope.launch {
            try {
                val bitmap = cardLayer.toImageBitmap().asAndroidBitmap()
                val file = withContext(Dispatchers.IO) {
                    val dir = File(context.cacheDir, "leash-files").apply { mkdirs() }
                    val day = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(Clock.now()))
                    val tag = if (r.period == UsagePeriod.Today) "today" else "7d"
                    val out = File(dir, "leash-orbit-debrief-$tag-$day.png")
                    FileOutputStream(out).use { fos ->
                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, fos)
                    }
                    out
                }
                val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
                if (share) {
                    val intent = Intent(Intent.ACTION_SEND).apply {
                        type = "image/png"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    context.startActivity(Intent.createChooser(intent, context.getString(R.string.debrief_share_png)))
                } else {
                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    cm.setPrimaryClip(ClipData.newUri(context.contentResolver, "Orbit Debrief", uri))
                    copied = true
                    haptics.touch(Haptic.Success)
                    ToastCenter.show(copiedToast)
                }
            } catch (_: Exception) {
                haptics.touch(Haptic.Error)
            } finally {
                exporting = false
            }
        }
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = stringResource(R.string.debrief_sheet_title),
        doneLabel = stringResource(Res.string.done),
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding(),
        ) {
            Column(
                Modifier
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp)
                    .padding(top = 4.dp, bottom = 16.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                SegmentedControl(
                    options = listOf(stringResource(Res.string.usage_period_today), stringResource(R.string.debrief_7_days)),
                    selected = if (period == UsagePeriod.Today) 0 else 1,
                    onSelect = { idx -> period = if (idx == 0) UsagePeriod.Today else UsagePeriod.Days7 },
                    modifier = Modifier.fillMaxWidth(),
                )

                if (activeReport == null && loading) {
                    Row(Modifier.padding(vertical = 32.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Spinner(size = 18.dp)
                        Text(stringResource(R.string.debrief_syncing), style = Leash.type.subheadline, color = c.textSecondary)
                    }
                } else if (activeReport == null && state.usageError != null) {
                    Text(errorWords().problemText(state.usageError!!), style = Leash.type.footnote, color = c.attention, modifier = Modifier.padding(24.dp))
                } else {
                    Box(
                        Modifier
                            .widthIn(max = 390.dp)
                            .fillMaxWidth()
                            .dropShadow(
                                ContinuousShape(24.dp),
                                Shadow(
                                    radius = if (tilting) 28.dp else 18.dp,
                                    color = Color.Black,
                                    offset = DpOffset((-rotY * 1.1f).dp, (10f + rotX * 0.9f).dp),
                                    alpha = if (c.dark) 0.55f else 0.24f,
                                ),
                            )
                            .graphicsLayer {
                                rotationX = rotX
                                rotationY = rotY
                                cameraDistance = 12f * density
                            }
                            .pointerInput(reduced) {
                                if (reduced) return@pointerInput
                                awaitEachGesture {
                                    val down = awaitFirstDown(requireUnconsumed = false)
                                    val startTime = System.currentTimeMillis()
                                    var engaged = false
                                    var activeId = down.id
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        val change = event.changes.firstOrNull { it.id == activeId } ?: event.changes.firstOrNull() ?: break
                                        if (!change.pressed) break
                                        activeId = change.id
                                        val elapsed = System.currentTimeMillis() - startTime
                                        val moved = change.positionChange()
                                        if (!engaged) {
                                            if (elapsed >= 100L) {
                                                engaged = true
                                                tilting = true
                                                pointerX = (change.position.x / size.width.toFloat()).coerceIn(0f, 1f)
                                                pointerY = (change.position.y / size.height.toFloat()).coerceIn(0f, 1f)
                                                haptics.touch(Haptic.Selection)
                                            } else if (kotlin.math.abs(moved.y) > 12f && kotlin.math.abs(moved.y) > kotlin.math.abs(moved.x) * 1.5f) {
                                                // Let vertical scrolling win immediately if user flicks vertically before 100ms
                                                break
                                            }
                                        }
                                        if (engaged) {
                                            change.consume()
                                            pointerX = (change.position.x / size.width.toFloat()).coerceIn(0f, 1f)
                                            pointerY = (change.position.y / size.height.toFloat()).coerceIn(0f, 1f)
                                        }
                                    }
                                    if (engaged) {
                                        tilting = false
                                        haptics.touch(Haptic.Soft)
                                    }
                                }
                            }
                            .drawWithContent {
                                cardLayer.record { this@drawWithContent.drawContent() }
                                drawLayer(cardLayer)
                            },
                    ) {
                        OrbitDebriefCard(
                            report = activeReport,
                            period = period,
                            pointerX = sheenX,
                            pointerY = sheenY,
                            showSheen = tilting || true,
                        )
                    }

                    Text(
                        stringResource(R.string.debrief_tilt_hint),
                        style = Leash.type.caption,
                        color = c.textTertiary,
                    )
                }
            }

            // Sticky bottom action bar
            Row(
                Modifier
                    .fillMaxWidth()
                    .background(c.bgSheet)
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                LeashButton(
                    text = if (copied) stringResource(Res.string.copied) else stringResource(R.string.debrief_copy_image),
                    onClick = { exportPng(share = false) },
                    modifier = Modifier.weight(1f),
                    style = ButtonStyle.Tinted,
                    icon = if (copied) LeashIcons.check else LeashIcons.copy,
                    enabled = activeReport != null && !exporting,
                )
                LeashButton(
                    text = stringResource(R.string.debrief_share_png),
                    onClick = { exportPng(share = true) },
                    modifier = Modifier.weight(1f),
                    style = ButtonStyle.Prominent,
                    icon = LeashIcons.share,
                    enabled = activeReport != null && !exporting,
                )
            }
        }
    }
}
