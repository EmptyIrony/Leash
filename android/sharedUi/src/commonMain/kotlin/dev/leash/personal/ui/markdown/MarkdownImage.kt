package dev.leash.personal.ui.markdown

import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.Clock
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.Issue
import dev.leash.personal.core.fetchImageFile
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.fitInside
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalContentGrew
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LiveBand
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.files.LocalOpenImage
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.image
import dev.leash.personal.ui.res.image_failed_format
import dev.leash.personal.ui.res.image_failure_not_connected
import dev.leash.personal.ui.res.image_failure_timed_out
import dev.leash.personal.ui.res.image_load_failed
import dev.leash.personal.ui.res.image_loading
import dev.leash.personal.ui.res.image_loading_named
import dev.leash.personal.ui.res.open
import dev.leash.personal.ui.res.retry
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.jetbrains.compose.resources.stringResource

/** The entries put last, at most [limit] of them. */
internal class RecentMap<V>(private val limit: Int) {
    private val map = LinkedHashMap<String, V>()
    val size: Int get() = map.size

    operator fun get(key: String): V? = map[key]
    operator fun set(key: String, value: V) {
        map.remove(key)
        map[key] = value
        if (map.size > limit) map.remove(map.keys.first())
    }
    fun remove(key: String) { map.remove(key) }
}

/**
 * Loaded inline images per agent|conversation|src, so a lazy transcript doesn't refetch or jump while scrolling (ios
 * InlineImageCache). Agents rewrite the same file (screenshot.png), so a copy older than [FRESH_MS] is fetched again;
 * missing/non-image failures are remembered for the same time so scrolling doesn't re-probe them.
 */
object InlineImages {
    class Entry(val bitmap: ImageBitmap, val data: ByteArray?, val name: String, val fetchedAt: Long) {
        /** What it holds in memory: its ARGB_8888 pixels and the kept bytes. */
        internal val bytes: Int get() = bitmap.width * bitmap.height * 4 + (data?.size ?: 0)
    }

    class Failure(val reason: String, val kind: InlineImageFailureKind, val generation: Int, val at: Long)

    const val FRESH_MS = 30_000L
    private const val MAX_BYTES = 48 * 1024 * 1024
    internal const val MAX_REMEMBERED = 1_000

    // Used from the main thread only (composition and its effects). Least recently used first.
    private val images = LinkedHashMap<String, Entry>()
    private var size = 0
    private val knownSizes = RecentMap<ImageDimensions>(MAX_REMEMBERED)
    private val failures = RecentMap<Failure>(MAX_REMEMBERED)

    /** An image within the text itself (data:) is the whole file in base64: its key only tells it from others. */
    internal fun key(agent: String, sessionId: String?, src: String): String {
        val name = if (src.startsWith("data:", ignoreCase = true)) "data:${src.length}:${src.hashCode()}:${src.takeLast(64)}" else src
        return agent + "|" + (sessionId ?: "") + "|" + name
    }

    fun get(key: String): Entry? = images.remove(key)?.also { images[key] = it }
    fun put(key: String, e: Entry) {
        images.remove(key)?.let { size -= it.bytes }
        images[key] = e
        size += e.bytes
        knownSizes[key] = ImageDimensions(e.bitmap.width, e.bitmap.height)
        while (size > MAX_BYTES && images.isNotEmpty()) {
            val eldest = images.keys.first()
            size -= images.remove(eldest)!!.bytes
        }
        failures.remove(key)
    }
    fun knownSize(key: String): ImageDimensions? = knownSizes[key]
    fun putSize(key: String, dims: ImageDimensions) { knownSizes[key] = dims }
    fun failure(key: String): Failure? = failures[key]?.takeIf { Clock.now() - it.at < FRESH_MS }
    fun fail(key: String, reason: String, kind: InlineImageFailureKind, generation: Int) {
        failures[key] = Failure(reason, kind, generation, Clock.now())
    }
    fun forgetFailure(key: String) { failures.remove(key) }
}

/** A web image's bytes, at most [FileLimits.MAX_INLINE_IMAGE_BYTES] (a [BridgeError] past that or on an HTTP failure). */
internal expect suspend fun fetchRemoteImage(url: String): ByteArray

/** Decodes [bytes] scaled down so no side is beyond [maxPx]; null when they are not an image the platform can decode. */
expect fun decodeImageBitmap(bytes: ByteArray, maxPx: Int): ImageBitmap?

private class Fetched(val data: ByteArray, val name: String)

private val idleAppState = MutableStateFlow(AppState())
private val noAttaches = MutableStateFlow(0)

/** Default skeleton tile width / height when pixel dimensions are not yet known. */
val ImagePlaceholderMaxWidth = 320.dp
val ImagePlaceholderHeight = 180.dp
private const val SETTLE_MS = 60L

private suspend fun fetchImage(
    src: String,
    agent: String,
    sessionId: String?,
    model: AppModel?,
    onDimensions: (ImageDimensions) -> Unit,
): Fetched = when (val s = ImageSource.of(src)) {
    is ImageSource.Remote -> Fetched(fetchRemoteImage(s.url), ImageSource.fallbackName(s.url))
    is ImageSource.Data -> Fetched(s.bytes, "image")
    is ImageSource.Local -> {
        val m = model ?: throw BridgeError.notConnected()
        val f = m.fetchImageFile(s.path, agent, sessionId, FileLimits.MAX_INLINE_IMAGE_BYTES, onDimensions = onDimensions)
        Fetched(f.data, f.name)
    }
    ImageSource.Unsupported -> throw BridgeError(-3, "Unsupported image source", issue = Issue.UnsupportedImage)
}

private enum class TilePhase { Loaded, Loading, FailureTile, FailureRow, Hidden }

/**
 * An image of an answer: `![alt](src)` (web, data: or a path on the agent's host), or a path the agent mentions
 * ([quiet]: shows a skeleton while loading, hides quietly if missing or not an image, and keeps a retryable tile
 * when the connection fails). Never upscaled (1 px = 1 dp, like iOS points), at most 480 x 320 dp; tap opens the viewer.
 */
@Composable
fun MarkdownImage(src: String, alt: String = "", quiet: Boolean = false, modifier: Modifier = Modifier) {
    val transcript = LocalTranscript.current
    val model = LocalAppModel.current
    val grew = LocalContentGrew.current
    val key = remember(transcript.agent, transcript.sessionId, src) { InlineImages.key(transcript.agent, transcript.sessionId, src) }
    val source = remember(src) { ImageSource.of(src) }
    val appState by (model?.state ?: idleAppState).collectAsState()
    val generation by (model?.attachGeneration ?: noAttaches).collectAsState()

    // Read synchronously so a lazy row scrolled back in starts with its exact cached height on frame 0.
    var entry by remember(key) { mutableStateOf(InlineImages.get(key)) }
    var knownSize by remember(key) { mutableStateOf(InlineImages.knownSize(key)) }
    var failure by remember(key) { mutableStateOf(InlineImages.failure(key)) }
    var attempt by remember(key) { mutableIntStateOf(0) }
    var prevConnected by remember(key) { mutableStateOf(appState.isConnected) }

    val unsupported = stringResource(Res.string.image_failed_format)
    val errorText = LocalErrorText.current
    val displayName = remember(src, alt) { alt.ifEmpty { ImageSource.fallbackName(src) } }

    LaunchedEffect(key, attempt) {
        val cached = InlineImages.get(key)
        if (cached != null && entry?.bitmap !== cached.bitmap) entry = cached
        if (attempt == 0 && cached != null && Clock.now() - cached.fetchedAt < InlineImages.FRESH_MS) return@LaunchedEffect
        if (attempt == 0 && cached == null) {
            InlineImages.failure(key)?.let { f ->
                if (f.kind == InlineImageFailureKind.HideQuietly || !appState.isConnected) {
                    failure = f
                    return@LaunchedEffect
                }
            }
        }
        if (attempt == 0 && cached == null) delay(SETTLE_MS)
        val startedGen = model?.attachGeneration?.value ?: 0
        failure = null
        try {
            val f = fetchImage(src, transcript.agent, transcript.sessionId, model) { dims ->
                InlineImages.putSize(key, dims)
                if (knownSize != dims) {
                    knownSize = dims
                    grew()
                }
            }
            val bmp = withContext(Dispatchers.Default) { decodeImageBitmap(f.data, 1600) }
                ?: throw BridgeError(-3, unsupported, issue = Issue.UnsupportedImage)
            // web and data: images keep their bytes for the viewer; a host path is fetched again by path
            val e = InlineImages.Entry(bmp, f.data.takeIf { source !is ImageSource.Local }, f.name, Clock.now())
            InlineImages.put(key, e)
            val dims = ImageDimensions(bmp.width, bmp.height)
            val heightChanged = knownSize == null || knownSize != dims
            knownSize = dims
            entry = e
            if (heightChanged) grew()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val kind = classifyInlineImageFailure(e)
            val reason = errorText(e)
            InlineImages.fail(key, reason, kind, startedGen)
            if (entry == null) {
                failure = InlineImages.failure(key) ?: InlineImages.Failure(reason, kind, startedGen, Clock.now())
                grew()
            }
        }
    }

    LaunchedEffect(appState.isConnected, generation) {
        val reconnected = !prevConnected && appState.isConnected
        prevConnected = appState.isConnected
        val f = failure
        if (f != null && f.kind is InlineImageFailureKind.Retryable && (reconnected || f.generation != generation)) {
            InlineImages.forgetFailure(key)
            failure = null
            attempt++
        }
    }

    val shown = entry
    val failed = failure
    val retryReason = (failed?.kind as? InlineImageFailureKind.Retryable)?.reason
    val phase = when {
        shown != null -> TilePhase.Loaded
        retryReason != null -> TilePhase.FailureTile
        failed != null && quiet -> TilePhase.Hidden
        failed != null -> TilePhase.FailureRow
        else -> TilePhase.Loading
    }

    val retryAction: () -> Unit = {
        InlineImages.forgetFailure(key)
        failure = null
        attempt++
    }

    Box(modifier.animateContentSize(animationSpec = Motion.layout())) {
        Crossfade(targetState = phase, animationSpec = Motion.quick(), label = "markdownImage") { current ->
            when (current) {
                TilePhase.Loaded -> shown?.let { ImageTile(it, alt, source, Modifier) }
                TilePhase.FailureTile -> ImageFailureTile(
                    fileName = displayName,
                    reason = retryReason ?: InlineImageRetryReason.Failed,
                    retry = retryAction,
                    modifier = sizedTileModifier(knownSize),
                )
                TilePhase.FailureRow -> ImageFailureRow(
                    reason = failed?.reason.orEmpty(),
                    name = displayName,
                    local = source as? ImageSource.Local,
                    retry = retryAction,
                    modifier = Modifier,
                )
                TilePhase.Loading -> ImageLoadingBox(
                    fileName = displayName,
                    modifier = sizedTileModifier(knownSize),
                )
                TilePhase.Hidden -> Box(Modifier.size(0.dp))
            }
        }
    }
}

private fun sizedTileModifier(dims: ImageDimensions?, maxWidth: Dp = 480.dp, maxHeight: Dp = 320.dp): Modifier =
    if (dims != null) Modifier.imageFitDp(dims.width, dims.height, maxWidth, maxHeight)
    else Modifier.widthIn(max = minOf(maxWidth, ImagePlaceholderMaxWidth)).fillMaxWidth().height(minOf(maxHeight, ImagePlaceholderHeight))

/**
 * Lays out at the exact image size (1 px = 1 dp, never scaled up, capped to [maxWidth] x [maxHeight] and offered width),
 * matching Apple's `ImageFit` so the skeleton, failure tile and loaded image share identical geometry.
 */
fun Modifier.imageFitDp(pixelWidth: Int, pixelHeight: Int, maxWidth: Dp = 480.dp, maxHeight: Dp = 320.dp): Modifier = layout { measurable, constraints ->
    if (pixelWidth <= 0 || pixelHeight <= 0) {
        val placeable = measurable.measure(Constraints.fixed(0, 0))
        return@layout layout(0, 0) { placeable.place(0, 0) }
    }
    val wPx = pixelWidth.dp.roundToPx().coerceAtLeast(1)
    val hPx = pixelHeight.dp.roundToPx().coerceAtLeast(1)
    val capW = minOf(constraints.maxWidth, maxWidth.roundToPx())
    val capH = if (constraints.hasBoundedHeight) minOf(constraints.maxHeight, maxHeight.roundToPx()) else maxHeight.roundToPx()
    val (fitW, fitH) = fitInside(wPx, hPx, capW.coerceAtLeast(1), capH.coerceAtLeast(1))
    val placeable = measurable.measure(Constraints.fixed(fitW, fitH))
    layout(placeable.width, placeable.height) { placeable.place(0, 0) }
}

/**
 * A skeleton tile for an image on its way: same rounded corners and hairline border as the loaded picture, soft fill,
 * calm shimmer synced to [LiveBand] while on screen (still under Reduce Motion), and a quiet photo symbol + file name.
 */
@Composable
fun ImageLoadingBox(
    modifier: Modifier = Modifier,
    fileName: String? = null,
    shape: Shape = LeashShapes.row,
    fixedPhase: Float? = null,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val phase = rememberLivePhase(active = !reduced, fixed = fixedPhase)
    val fill = c.textPrimary.copy(alpha = if (c.dark) 0.065f else 0.048f)
    val cleanName = fileName?.trim()?.takeIf { it.isNotEmpty() }
    val desc = if (cleanName != null) stringResource(Res.string.image_loading_named, cleanName)
    else stringResource(Res.string.image_loading)
    val sweepStops = remember(c.dark, c.accent, c.running) {
        if (c.dark) {
            arrayOf(
                0.00f to Color.Transparent,
                0.24f to c.accent.copy(alpha = 0.09f),
                0.50f to Color(0xFFF0FBFF).copy(alpha = 0.14f),
                0.76f to c.running.copy(alpha = 0.08f),
                1.00f to Color.Transparent,
            )
        } else {
            // Keep RGB near-white across every stop (never transparent black or saturated low-alpha hues) so
            // straight-RGBA gradient interpolation never bleeds tinted stripes, with raised-cosine falloff.
            arrayOf(
                0.00f to Color(0xFFF8FAFF).copy(alpha = 0.000f),
                0.12f to Color(0xFFF7F9FF).copy(alpha = 0.045f),
                0.25f to Color(0xFFF9FAFF).copy(alpha = 0.160f),
                0.37f to Color(0xFFFDFEFF).copy(alpha = 0.330f),
                0.50f to Color.White.copy(alpha = 0.420f),
                0.63f to Color(0xFFFBFEFF).copy(alpha = 0.330f),
                0.75f to Color(0xFFF6FCFE).copy(alpha = 0.160f),
                0.88f to Color(0xFFF6FCFE).copy(alpha = 0.045f),
                1.00f to Color(0xFFF6FCFE).copy(alpha = 0.000f),
            )
        }
    }

    BoxWithConstraints(
        modifier
            .clip(shape)
            .background(fill)
            .border(1.dp, c.hairline, shape)
            .semantics { contentDescription = desc },
        contentAlignment = Alignment.Center,
    ) {
        if (!reduced) {
            Canvas(Modifier.fillMaxSize()) {
                val t = phase.value
                val progress = LiveBand.sweepProgress(t)
                if (progress <= 0f || progress >= 1f || size.width <= 0f || size.height <= 0f) return@Canvas
                val (lead, w) = if (c.dark) {
                    LiveBand.band(size.width, t, 76.dp.toPx())
                } else {
                    val width = maxOf(size.width * 1.15f, 200.dp.toPx())
                    (-width + (size.width + width) * progress) to width
                }
                val left = if (rtl) size.width - lead - w else lead
                drawRect(
                    brush = Brush.linearGradient(
                        colorStops = sweepStops,
                        start = Offset(left, 0f),
                        end = Offset(left + w, w * 0.18f),
                    ),
                )
            }
        }
        val shownName = if (maxHeight >= 76.dp) cleanName else null
        Column(
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(
                LeashIcons.photo,
                contentDescription = null,
                modifier = Modifier.size(if (shownName != null) 26.dp else 20.dp),
                tint = c.textTertiary,
            )
            if (shownName != null) {
                Text(
                    shownName,
                    style = Leash.type.caption,
                    color = c.textTertiary,
                    maxLines = 1,
                    overflow = TextOverflow.MiddleEllipsis,
                )
            }
        }
    }
}

@Composable
fun InlineImageRetryReason.localizedText(): String = when (this) {
    InlineImageRetryReason.NotConnected -> stringResource(Res.string.image_failure_not_connected)
    InlineImageRetryReason.TimedOut -> stringResource(Res.string.image_failure_timed_out)
    InlineImageRetryReason.Failed -> stringResource(Res.string.image_load_failed)
}

/** A connection-failed image tile keeping the skeleton's silhouette and footprint; tapping anywhere retries. */
@Composable
fun ImageFailureTile(
    fileName: String?,
    reason: InlineImageRetryReason,
    retry: () -> Unit,
    modifier: Modifier = Modifier,
    shape: Shape = LeashShapes.row,
) {
    val c = Leash.colors
    val fill = c.textPrimary.copy(alpha = if (c.dark) 0.065f else 0.048f)
    val cleanName = fileName?.trim()?.takeIf { it.isNotEmpty() }
    val retryLabel = stringResource(Res.string.retry)
    val shownReason = reason.localizedText()

    Box(
        modifier
            .clip(shape)
            .background(fill)
            .border(1.dp, c.hairline, shape)
            .pressable(scale = PressScale.Row, onClickLabel = retryLabel, onClick = retry),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(LeashIcons.brokenImage, contentDescription = null, modifier = Modifier.size(22.dp), tint = c.attention)
            if (cleanName != null) {
                Text(
                    cleanName,
                    style = Leash.type.footnote.medium(),
                    color = c.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.MiddleEllipsis,
                )
            }
            Text(
                shownReason,
                style = Leash.type.caption,
                color = c.textSecondary,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Row(
                modifier = Modifier
                    .padding(top = 2.dp)
                    .clip(LeashShapes.capsule)
                    .background(c.accent.copy(alpha = if (c.dark) 0.14f else 0.10f))
                    .padding(horizontal = 10.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(LeashIcons.refresh, contentDescription = null, modifier = Modifier.size(13.dp), tint = c.accent)
                Text(retryLabel, style = Leash.type.caption.medium(), color = c.accent)
            }
        }
    }
}

@Composable
private fun ImageTile(e: InlineImages.Entry, alt: String, source: ImageSource, modifier: Modifier) {
    val c = Leash.colors
    val openFile = LocalOpenFile.current
    val openImage = LocalOpenImage.current
    val bmp = e.bitmap
    val desc = alt.ifEmpty { stringResource(Res.string.image) }
    val label = stringResource(Res.string.open)
    Image(
        bmp, desc,
        modifier
            .imageFitDp(bmp.width, bmp.height)
            .clip(LeashShapes.row)
            .border(1.dp, c.hairline, LeashShapes.row)
            .pressable(scale = PressScale.Row, onClickLabel = label) {
                if (source is ImageSource.Local) openFile(source.path) else openImage(e.name, e.data ?: return@pressable)
            },
        contentScale = ContentScale.Fit,
    )
}

@Composable
fun ImageFailureRow(reason: String, name: String, local: ImageSource.Local?, retry: () -> Unit, modifier: Modifier) {
    val c = Leash.colors
    val openFile = LocalOpenFile.current
    Row(
        modifier.widthIn(max = 480.dp).fillMaxWidth().clip(LeashShapes.inset).background(c.bgSunken).padding(12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(LeashIcons.warning, null, Modifier.size(18.dp), tint = c.attention)
        Column(Modifier.weight(1f)) {
            Text(name, style = Leash.type.footnote.medium(), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            Text(reason, style = Leash.type.caption, color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        if (local != null) LeashButton(stringResource(Res.string.open), { openFile(local.path) }, style = ButtonStyle.Plain, size = ButtonSize.Small)
        LeashButton(stringResource(Res.string.retry), retry, style = ButtonStyle.Plain, size = ButtonSize.Small)
    }
}
