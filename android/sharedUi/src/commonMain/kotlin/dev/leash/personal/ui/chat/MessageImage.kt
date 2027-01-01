package dev.leash.personal.ui.chat

import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.ChatImage
import dev.leash.personal.core.Clock
import dev.leash.personal.core.Issue
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalContentGrew
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.files.LocalOpenImage
import dev.leash.personal.ui.markdown.ImageFailureRow
import dev.leash.personal.ui.markdown.ImageFailureTile
import dev.leash.personal.ui.markdown.ImageLoadingBox
import dev.leash.personal.ui.markdown.ImagePlaceholderHeight
import dev.leash.personal.ui.markdown.ImagePlaceholderMaxWidth
import dev.leash.personal.ui.markdown.InlineImageFailureKind
import dev.leash.personal.ui.markdown.InlineImageRetryReason
import dev.leash.personal.ui.markdown.InlineImages
import dev.leash.personal.ui.markdown.RecentMap
import dev.leash.personal.ui.markdown.classifyInlineImageFailure
import dev.leash.personal.ui.markdown.decodeImageBitmap
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.image_failed_format
import dev.leash.personal.ui.res.image_numbered
import dev.leash.personal.ui.res.image_unavailable
import dev.leash.personal.ui.res.open
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.jetbrains.compose.resources.stringResource

/** A row that is only flung past asks the bridge for nothing. */
private const val SETTLE_MS = 100L

/** The bridge has no image for the ref (restarted and not attached again, or trimmed from its log). */
private const val IMAGE_NOT_AVAILABLE = -32004

private class ImageFailure(val reason: String, val retryReason: InlineImageRetryReason?, /** the attach count when the fetch began */ val generation: Int, val at: Long)

/** Images the bridge could not give, remembered briefly so a row scrolled back in keeps its height and doesn't ask again. */
private object ImageFailures {
    private val map = RecentMap<ImageFailure>(InlineImages.MAX_REMEMBERED)
    fun get(ref: String, generation: Int): ImageFailure? =
        map[ref]?.takeIf { it.generation == generation && Clock.now() - it.at < InlineImages.FRESH_MS }
    fun put(ref: String, f: ImageFailure) { map[ref] = f }
    fun forget(ref: String) { map.remove(ref) }
}

private val noAttaches = MutableStateFlow(0)

private enum class RemotePhase { Loaded, FailureTile, FailureRow, Loading }

/**
 * One image of a message or a tool result, within [maxWidth] x [maxHeight]: the bytes the phone holds, or a referenced one,
 * fetched only while this is composed. Tap opens it in the viewer.
 */
@Composable
fun MessageImage(image: ChatImage, number: Int, maxWidth: Dp, maxHeight: Dp = Dp.Unspecified) {
    val description = stringResource(Res.string.image_numbered, number)
    val bounds = Modifier.widthIn(max = maxWidth).heightIn(max = maxHeight)
    when (image) {
        is ChatImage.Local -> ImageTile(image.data, bounds, description, "image-$number.png")
        is ChatImage.Remote -> {
            val ext = when (image.mimeType) { "image/jpeg" -> "jpg"; "image/gif" -> "gif"; "image/webp" -> "webp"; else -> "png" }
            RemoteImage(image, bounds, maxWidth, maxHeight, description, "image-$number.$ext")
        }
    }
}

@Composable
private fun RemoteImage(image: ChatImage.Remote, bounds: Modifier, maxWidth: Dp, maxHeight: Dp, description: String, name: String) {
    val model = LocalAppModel.current
    val transcript = LocalTranscript.current
    val grew = LocalContentGrew.current
    val key = "ref|" + image.ref
    val generation by (model?.attachGeneration ?: noAttaches).collectAsState()
    // read synchronously: a cached image has its size and picture in the first layout
    var shown by remember(image.ref) { mutableStateOf(InlineImages.get(key)) }
    var failure by remember(image.ref) { mutableStateOf(ImageFailures.get(image.ref, generation)) }
    var attempt by remember(image.ref) { mutableIntStateOf(0) }
    // with the size known, the placeholder and the picture are laid out from the same numbers: nothing moves
    val imgW = image.width
    val imgH = image.height
    val pixels = if (imgW != null && imgH != null) decodedSize(imgW, imgH) else null
    val errorText = LocalErrorText.current
    val unreadable = stringResource(Res.string.image_failed_format)
    val unavailable = stringResource(Res.string.image_unavailable)

    LaunchedEffect(image.ref, attempt) {
        if (shown != null || failure != null) return@LaunchedEffect
        InlineImages.get(key)?.let { shown = it; return@LaunchedEffect }
        delay(SETTLE_MS)
        val started = model?.attachGeneration?.value ?: 0
        try {
            val m = model ?: throw BridgeError.notConnected()
            val entry = InlineImages.get(key) ?: run {
                val data = m.images.load(image.ref, transcript.sessionId ?: throw BridgeError.notConnected(), transcript.agent)
                val bitmap = withContext(Dispatchers.Default) { decodeImageBitmap(data, TILE_DECODE_PX) } ?: throw BridgeError(-3, unreadable, issue = Issue.UnsupportedImage)
                InlineImages.Entry(bitmap, data, name, Clock.now()).also { InlineImages.put(key, it) }
            }
            shown = entry
            if (pixels == null) grew()
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            val retryReason = (classifyInlineImageFailure(e) as? InlineImageFailureKind.Retryable)?.reason
            val reason = if (e is BridgeError && e.code == IMAGE_NOT_AVAILABLE) unavailable else errorText(e)
            val f = ImageFailure(reason, retryReason, started, Clock.now())
            if (retryReason == null) ImageFailures.put(image.ref, f)
            failure = f
            grew()
        }
    }
    // it failed while the link was down, or before the conversation was attached again: after the next attach, try once more
    LaunchedEffect(generation, failure) {
        val f = failure
        if (f != null && f.generation != generation) { ImageFailures.forget(image.ref); failure = null; attempt++ }
    }

    val entry = shown
    val failed = failure
    val c = Leash.colors
    val phase = when {
        entry != null -> RemotePhase.Loaded
        failed?.retryReason != null -> RemotePhase.FailureTile
        failed != null -> RemotePhase.FailureRow
        else -> RemotePhase.Loading
    }
    val placeholderModifier = if (pixels != null) {
        bounds.pixelSize(pixels)
    } else {
        val h = if (maxHeight != Dp.Unspecified) minOf(maxHeight, ImagePlaceholderHeight) else ImagePlaceholderHeight
        Modifier.widthIn(max = minOf(maxWidth, ImagePlaceholderMaxWidth)).fillMaxWidth().height(h)
    }
    val retryAction: () -> Unit = { ImageFailures.forget(image.ref); failure = null; attempt++ }

    Box(Modifier.animateContentSize(animationSpec = Motion.layout())) {
        Crossfade(targetState = phase, animationSpec = Motion.quick(), label = "remoteImage") { current ->
            when (current) {
                RemotePhase.Loaded -> entry?.let { loaded ->
                    val open = LocalOpenImage.current
                    val label = stringResource(Res.string.open)
                    Image(
                        loaded.bitmap, description,
                        bounds.pixelSize(pixels ?: (loaded.bitmap.width to loaded.bitmap.height)).clip(LeashShapes.card).border(1.dp, c.hairline, LeashShapes.card)
                            .pressable(scale = PressScale.Row, onClickLabel = label) { loaded.data?.let { open(name, it) } },
                        contentScale = ContentScale.Fit,
                    )
                }
                RemotePhase.FailureTile -> ImageFailureTile(
                    fileName = name,
                    reason = failed?.retryReason ?: InlineImageRetryReason.Failed,
                    retry = retryAction,
                    modifier = placeholderModifier,
                    shape = LeashShapes.card,
                )
                RemotePhase.FailureRow -> ImageFailureRow(
                    failed?.reason.orEmpty(),
                    description,
                    null,
                    retryAction,
                    Modifier.widthIn(max = maxWidth),
                )
                RemotePhase.Loading -> ImageLoadingBox(
                    modifier = placeholderModifier,
                    fileName = name,
                    shape = LeashShapes.card,
                )
            }
        }
    }
}

/** Lays out as an image of these pixels does: never scaled up, scaled down to fit the bounds. */
private fun Modifier.pixelSize(pixels: Pair<Int, Int>): Modifier = layout { measurable, constraints ->
    val (w, h) = fitInside(pixels.first, pixels.second, constraints.maxWidth, constraints.maxHeight)
    val placeable = measurable.measure(Constraints.fixed(w, h))
    layout(placeable.width, placeable.height) { placeable.place(0, 0) }
}
