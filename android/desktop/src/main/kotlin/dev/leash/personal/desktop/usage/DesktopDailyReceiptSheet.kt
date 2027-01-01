package dev.leash.personal.desktop.usage

import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalContext
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.currentCompositionLocalContext
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.generatedAtMs
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.receipt_7d
import dev.leash.personal.desktop.res.receipt_copied
import dev.leash.personal.desktop.res.receipt_copied_toast
import dev.leash.personal.desktop.res.receipt_copy
import dev.leash.personal.desktop.res.receipt_copy_failed
import dev.leash.personal.desktop.res.receipt_export
import dev.leash.personal.desktop.res.receipt_hint
import dev.leash.personal.desktop.res.receipt_refreshing
import dev.leash.personal.desktop.res.receipt_save
import dev.leash.personal.desktop.res.receipt_save_failed
import dev.leash.personal.desktop.res.receipt_saved_toast
import dev.leash.personal.desktop.res.receipt_syncing
import dev.leash.personal.desktop.res.receipt_title
import dev.leash.personal.desktop.res.receipt_today
import dev.leash.personal.desktop.res.usage_done
import dev.leash.personal.desktop.res.usage_updated
import dev.leash.personal.desktop.team.TeamTabsPicker
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.quota.OrbitDebriefCard
import java.awt.FileDialog
import java.awt.Frame
import java.awt.Image
import java.awt.Toolkit
import java.awt.datatransfer.DataFlavor
import java.awt.datatransfer.Transferable
import java.awt.datatransfer.UnsupportedFlavorException
import java.io.ByteArrayInputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import javax.imageio.ImageIO
import kotlin.math.ceil
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.stringResource
import org.jetbrains.skia.EncodedImageFormat

private val CARD_WIDTH = 440.dp
private const val MAX_TILT = 5.5f
private const val EXPORT_SCALE = 2f

/**
 * The Orbit Debrief sheet (ios MacDailyReceiptSheet): the always-dark debrief card for Today or 7 Days, tilting under the
 * pointer, copied to the clipboard or saved as a 2x PNG.
 */
@Composable
fun DesktopDailyReceiptSheet(visible: Boolean, onDismiss: () -> Unit) {
    DesktopSheet(visible, onDismiss, maxWidth = 528.dp) { ReceiptBody(onDismiss) }
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun ReceiptBody(onDismiss: () -> Unit) {
    val model = LocalDesktopShell.current.model
    val state by model.state.collectAsState()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    var period by remember { mutableStateOf(UsagePeriod.Today) }
    var fetched by remember { mutableStateOf<UsageReport?>(null) }
    var loading by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    val active = fetched?.takeIf { it.period == period } ?: state.usageReports[period]

    LaunchedEffect(period) {
        loading = true
        try {
            model.refreshUsage(period)?.let { if (it.period == period) fetched = it }
        } finally {
            loading = false
        }
    }
    LaunchedEffect(copied) {
        if (copied) {
            delay(1500)
            copied = false
        }
    }

    // the pointer over the card, 0...1 each way; at rest in the middle
    var hovering by remember { mutableStateOf(false) }
    var px by remember { mutableFloatStateOf(0.5f) }
    var py by remember { mutableFloatStateOf(0.5f) }
    var cardPx by remember { mutableStateOf(IntSize.Zero) }
    val tilting = hovering && !reduced
    val spec = if (hovering) spring<Float>(dampingRatio = 0.84f, stiffness = Spring.StiffnessMediumLow * 4) else spring(dampingRatio = 0.72f, stiffness = Spring.StiffnessLow)
    val rotX by animateFloatAsState(if (tilting) -(py - 0.5f) * 2 * MAX_TILT else 0f, spec, label = "tiltX")
    val rotY by animateFloatAsState(if (tilting) (px - 0.5f) * 2 * MAX_TILT else 0f, spec, label = "tiltY")
    val density = LocalDensity.current
    val locals = currentCompositionLocalContext

    val copiedToast = stringResource(Res.string.receipt_copied_toast)
    val copyFailed = stringResource(Res.string.receipt_copy_failed)
    val savedToast = stringResource(Res.string.receipt_saved_toast)
    val saveFailed = stringResource(Res.string.receipt_save_failed)
    val saveTitle = stringResource(Res.string.receipt_save).removeSuffix("…")

    fun png(): ByteArray? {
        val heightDp = if (cardPx.height > 0) cardPx.height / density.density else 520f
        return runCatching { renderCardPng(locals, active, period, heightDp) }.getOrNull()
    }

    fun copyCard() {
        val bytes = png()
        val ok = bytes != null && runCatching {
            val image = ImageIO.read(ByteArrayInputStream(bytes))
            Toolkit.getDefaultToolkit().systemClipboard.setContents(ImageSelection(image), null)
        }.isSuccess
        if (ok) {
            DesktopToasts.show(copiedToast, LeashIcons.copy, ToastTint.Success)
            copied = true
        } else {
            DesktopToasts.show(copyFailed, LeashIcons.warning, ToastTint.Danger)
        }
    }

    fun savePng() {
        val bytes = png() ?: return DesktopToasts.show(saveFailed, LeashIcons.warning, ToastTint.Danger)
        val stamp = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(active?.generatedAtMs ?: Clock.now()))
        val name = "leash-orbit-debrief-" + (if (period == UsagePeriod.Days7) "7d" else "today") + "-" + stamp + ".png"
        val dialog = FileDialog(null as Frame?, saveTitle, FileDialog.SAVE).apply {
            file = name
            isVisible = true
        }
        val dir = dialog.directory ?: return
        val chosen = dialog.file ?: return
        val target = File(dir, if (chosen.endsWith(".png", ignoreCase = true)) chosen else "$chosen.png")
        runCatching { target.writeBytes(bytes) }
            .onSuccess { DesktopToasts.show(savedToast, LeashIcons.saveFile, ToastTint.Success) }
            .onFailure { DesktopToasts.show(it.message ?: saveFailed, LeashIcons.warning, ToastTint.Danger) }
    }

    val keys = Modifier.sheetKeys { e ->
        when {
            e.isCtrlPressed && e.key == Key.C -> { copyCard(); true }
            e.isCtrlPressed && e.key == Key.S -> { savePng(); true }
            !e.isCtrlPressed && (e.key == Key.Enter || e.key == Key.NumPadEnter) -> { onDismiss(); true }
            else -> false
        }
    }
    val subtitle = when {
        loading && active == null -> stringResource(Res.string.receipt_syncing)
        state.usageError != null && active == null -> problemText(state.usageError!!)
        else -> stringResource(Res.string.receipt_hint)
    }
    Column(keys) {
        SheetHeader(stringResource(Res.string.receipt_title), onDismiss, subtitle = subtitle) {
            Box(Modifier.width(148.dp)) {
                val periods = listOf(UsagePeriod.Today, UsagePeriod.Days7)
                TeamTabsPicker(
                    listOf(stringResource(Res.string.receipt_today), stringResource(Res.string.receipt_7d)),
                    periods.indexOf(period),
                ) { period = periods[it] }
            }
        }
        Box(Modifier.fillMaxWidth().background(c.hairline).padding(top = 1.dp))
        Box(Modifier.fillMaxWidth().background(c.bgSunken.copy(alpha = 0.55f)).padding(horizontal = 40.dp, vertical = 20.dp), contentAlignment = androidx.compose.ui.Alignment.Center) {
            val shape = ContinuousShape(24.dp)
            Box(
                Modifier.width(CARD_WIDTH)
                    .onSizeChanged { cardPx = it }
                    .onPointerEvent(PointerEventType.Move) { e ->
                        val p = e.changes.firstOrNull()?.position ?: return@onPointerEvent
                        if (cardPx.width > 0 && cardPx.height > 0) {
                            px = (p.x / cardPx.width).coerceIn(0f, 1f)
                            py = (p.y / cardPx.height).coerceIn(0f, 1f)
                        }
                        hovering = true
                    }
                    .onPointerEvent(PointerEventType.Exit) {
                        hovering = false
                        px = 0.5f
                        py = 0.5f
                    }
                    .graphicsLayer {
                        rotationX = rotX
                        rotationY = rotY
                        cameraDistance = 14f * density.density
                    }
                    .shadow(if (hovering) 22.dp else 16.dp, shape, ambientColor = Color.Black.copy(alpha = 0.3f), spotColor = Color.Black.copy(alpha = 0.3f)),
            ) {
                OrbitDebriefCard(active, period, pointerX = if (tilting) px else 0.22f, pointerY = if (tilting) py else 0.14f)
            }
        }
        SheetFooter(leading = {
            when {
                loading -> Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Spinner(size = 13.dp)
                    Text(stringResource(Res.string.receipt_refreshing), style = DeskType.of(12f), color = c.textSecondary)
                }
                active != null -> {
                    val now = rememberTicker(30_000L)
                    Text(stringResource(Res.string.usage_updated, agoText(active.generatedAtMs, now)), style = DeskType.of(12f), color = c.textSecondary)
                }
                else -> Text(stringResource(Res.string.receipt_export), style = DeskType.of(12f), color = c.textSecondary)
            }
        }) {
            LeashButton(
                stringResource(if (copied) Res.string.receipt_copied else Res.string.receipt_copy), ::copyCard,
                style = ButtonStyle.Tinted, size = ButtonSize.Small, icon = if (copied) LeashIcons.doneFilled else LeashIcons.copy,
            )
            LeashButton(stringResource(Res.string.receipt_save), ::savePng, style = ButtonStyle.Tinted, size = ButtonSize.Small, icon = LeashIcons.saveFile)
            LeashButton(stringResource(Res.string.usage_done), onDismiss, style = ButtonStyle.Prominent, size = ButtonSize.Small)
        }
        }
    }

    /** The card at rest, drawn off-screen at 2x with the screen's theme and resources, as PNG bytes. */
    private fun renderCardPng(locals: CompositionLocalContext, report: UsageReport?, period: UsagePeriod, heightDp: Float): ByteArray? {
        val scene = ImageComposeScene(
            width = ceil(CARD_WIDTH.value * EXPORT_SCALE).toInt(),
            height = ceil(heightDp * EXPORT_SCALE).toInt(),
            density = Density(EXPORT_SCALE),
        ) {
            CompositionLocalProvider(locals) {
                CompositionLocalProvider(LocalDensity provides Density(EXPORT_SCALE), LocalReduceMotion provides true) {
                    Column(Modifier.width(CARD_WIDTH)) { OrbitDebriefCard(report, period) }
                }
            }
        }
        try {
            return scene.render().encodeToData(EncodedImageFormat.PNG)?.bytes
        } finally {
            scene.close()
    }
}

/** An image on the AWT clipboard. */
internal class ImageSelection(private val image: Image) : Transferable {
    override fun getTransferDataFlavors(): Array<DataFlavor> = arrayOf(DataFlavor.imageFlavor)
    override fun isDataFlavorSupported(flavor: DataFlavor): Boolean = flavor == DataFlavor.imageFlavor
    override fun getTransferData(flavor: DataFlavor): Any = if (flavor == DataFlavor.imageFlavor) image else throw UnsupportedFlavorException(flavor)
}
