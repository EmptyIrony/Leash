package dev.leash.personal.ui.markdown

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withAnnotation
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.components.CodeBlock as CodeBlockView
import dev.leash.personal.ui.design.components.Hairline
import dev.leash.personal.ui.design.components.HorizontalScrollBox
import dev.leash.personal.ui.design.isDesktopPlatform
import dev.leash.personal.ui.design.plainTextClipEntry
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.code_label
import dev.leash.personal.ui.res.copied
import dev.leash.personal.ui.res.copy
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/** Draws an agent's embedded widget (a `Block.Embed`): a platform web view, so each app provides it at its root. */
val LocalMarkdownEmbed = staticCompositionLocalOf<@Composable (src: String, modifier: Modifier) -> Unit> {
    error("LocalMarkdownEmbed is not provided: the app root provides its embed view")
}

/** The annotation tag that marks inline code; [InlineText] paints its rounded background. */
internal const val CODE_TAG = "leash.code"

/** The annotation tag that carries a file link's path, so a [LinkMenu] can name the file under the pointer. */
internal const val FILE_TAG = "leash.file"

/** What a link in markdown text points at: a web link ([url]) or a file on the agent's host ([filePath]). */
data class LinkTarget(val url: String?, val filePath: String?)

/**
 * The menu a secondary click (right-click) on a link in markdown text opens, drawn at [offset] from the text's top left.
 * Null (the phone, where a long press is the message's own menu) keeps links to a plain tap.
 */
interface LinkMenu {
    @Composable
    fun Menu(target: LinkTarget, offset: DpOffset, onDismiss: () -> Unit)
}

val LocalLinkMenu = staticCompositionLocalOf<LinkMenu?> { null }

/**
 * Inline markdown as styled text; links open in the browser, file paths call [onOpenFile]. Inline code is tagged [CODE_TAG].
 */
@Composable
fun rememberInline(text: String, onOpenFile: (String) -> Unit, baseColor: Color = Color.Unspecified): AnnotatedString {
    val c = Leash.colors
    val spans = remember(text) { MarkdownInline.parse(text) }
    val linkStyle = TextLinkStyles(SpanStyle(color = c.accent))
    return remember(spans, c, baseColor) {
        buildAnnotatedString {
            for (s in spans) {
                val style = SpanStyle(
                    color = if (s.code) c.codeInk else baseColor,
                    fontWeight = if (s.bold) FontWeight.SemiBold else null,
                    textDecoration = if (s.strike) TextDecoration.LineThrough else null,
                    fontFamily = if (s.code) FontFamily.Monospace else null,
                    fontSize = if (s.code) 0.92.em else androidx.compose.ui.unit.TextUnit.Unspecified,
                )
                val emit: AnnotatedString.Builder.() -> Unit = {
                    if (s.code) withAnnotation(CODE_TAG, "") { withStyle(style) { append(s.text) } } else withStyle(style) { append(s.text) }
                }
                val path = s.filePath
                val href = s.href
                when {
                    path != null -> withAnnotation(FILE_TAG, path) { withLink(LinkAnnotation.Clickable("file", linkStyle) { onOpenFile(path) }) { emit() } }
                    href != null -> withLink(LinkAnnotation.Url(href, linkStyle)) { emit() }
                    else -> emit()
                }
            }
            addScriptAwareItalics(spans)
        }
    }
}

/**
 * Text whose inline code gets iOS's look: a codeBg fill with 4 dp continuous-looking corners, inset from the line box
 * so wrapped lines don't fuse into one block (a SpanStyle background can't do either). In a message it is its block [index].
 */
@Composable
fun InlineText(
    text: AnnotatedString, style: TextStyle, color: Color, modifier: Modifier = Modifier, textAlign: TextAlign? = null, index: Long = 0,
) {
    val codeBg = Leash.colors.codeBg
    val pathEnds = remember { PathEnds() }
    val broken = if (isDesktopPlatform) remember(text) { text.withPathBreaks(pathEnds) } else null
    val ranges = remember(text) { (broken?.text ?: text).let { t -> t.getStringAnnotations(CODE_TAG, 0, t.length) }.map { it.start to it.end } }
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val deco = if (ranges.isEmpty()) Modifier else Modifier.drawBehind {
        val l = layout ?: return@drawBehind
        val r = 4.dp.toPx()
        val vInset = 2.dp.toPx()
        val hPad = 2.dp.toPx()
        // a line with Chinese in it is a little higher: beside the baseline the fill is the same on every line
        val usual = (0 until l.lineCount).minBy { l.getLineBottom(it) - l.getLineTop(it) }
        val above = l.getLineBaseline(usual) - l.getLineTop(usual) - vInset
        val below = l.getLineBottom(usual) - l.getLineBaseline(usual) - vInset
        for ((start, end) in ranges) {
            if (start >= end || end > l.layoutInput.text.length) continue
            val first = l.getLineForOffset(start)
            val last = l.getLineForOffset(end - 1)
            for (line in first..last) {
                val s = maxOf(start, l.getLineStart(line))
                val e = minOf(end, l.getLineEnd(line, visibleEnd = true))
                if (s >= e) continue
                // the letters themselves: where a word is broken, the place behind its last letter is on the next line
                val a = l.getBoundingBox(s)
                val b = l.getBoundingBox((e - 1 downTo s).firstOrNull { !isUnseen(l.layoutInput.text[it]) } ?: continue)
                val left = minOf(a.left, b.left) - hPad
                val right = maxOf(a.right, b.right) + hPad
                val top = l.getLineBaseline(line) - above
                val bottom = l.getLineBaseline(line) + below
                drawRoundRect(codeBg, Offset(left, top), Size(right - left, bottom - top), CornerRadius(r, r))
            }
        }
    }
    if (!isDesktopPlatform) {
        Text(text, modifier.then(deco), style = style, color = color, textAlign = textAlign, onTextLayout = { layout = it })
        return
    }
    val linkMenu = LocalLinkMenu.current
    if (linkMenu == null) {
        PointerText(text, style, color, modifier.then(deco), textAlign, index = index, broken = broken, onTextLayout = { layout = it })
        return
    }
    // a secondary click on a link opens the link menu there; anywhere else it goes on to the row's own menu
    var menu by remember { mutableStateOf<Pair<LinkTarget, DpOffset>?>(null) }
    val density = LocalDensity.current
    Box(modifier) {
        PointerText(
            text, style, color, deco, textAlign, index = index, broken = broken, onTextLayout = { layout = it },
            onLinkMenu = { target, at -> menu = target to with(density) { DpOffset(at.x.toDp(), at.y.toDp()) } },
        )
        menu?.let { (target, at) -> linkMenu.Menu(target, at) { menu = null } }
    }
}

/** How far the mouse may move between press and release and still have clicked a link; further, it is a drag that selects. */
internal val LINK_CLICK_SLOP = 4.dp

/**
 * Text for a mouse. Compose's own link annotations take the press; here the links of [text] are only drawn, and a click (a press and
 * a release on the same link, not a drag) opens one. The pointer is a hand over them. In a message it is selectable as its block
 * [index]. [broken] is how it is drawn when its lines end at chosen places; only the layout knows of that.
 */
@Composable
internal fun PointerText(
    text: AnnotatedString,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    textAlign: TextAlign? = null,
    maxLines: Int = Int.MAX_VALUE,
    overflow: TextOverflow = TextOverflow.Clip,
    index: Long = 0,
    broken: DrawnWords? = null,
    onTextLayout: (TextLayoutResult) -> Unit = {},
    onLinkMenu: ((LinkTarget, Offset) -> Unit)? = null,
) {
    val shown = broken?.text ?: text
    val drawn = remember(shown) { shown.withDrawnLinks() }
    val hasLinks = drawn !== shown
    val uriHandler = LocalUriHandler.current
    val message = LocalSelectableMessage.current
    val layout = remember { mutableStateOf<TextLayoutResult?>(null) }
    var overLink by remember { mutableStateOf(false) }
    val currentText by rememberUpdatedState(shown)
    val currentMenu by rememberUpdatedState(onLinkMenu)
    val links = if (!hasLinks) Modifier else Modifier
        .pointerInput(uriHandler) {
            val slop = LINK_CLICK_SLOP.toPx()
            awaitPointerEventScope {
                var pressed: Pair<LinkAnnotation, Offset>? = null
                while (true) {
                    val ev = awaitPointerEvent()
                    val change = ev.changes.firstOrNull() ?: continue
                    val at = layout.value?.charAt(change.position)?.takeIf { it < currentText.length }
                    val link = at?.let { currentText.getLinkAnnotations(it, it + 1).firstOrNull()?.item }
                    when (ev.type) {
                        PointerEventType.Press -> {
                            pressed = null
                            if (link == null || change.isConsumed) continue
                            if (!ev.buttons.isSecondaryPressed) pressed = link to change.position
                            else currentMenu?.let { open ->
                                change.consume()
                                open(linkTarget(currentText, at, link), change.position)
                            }
                        }
                        PointerEventType.Move, PointerEventType.Enter -> {
                            // a finger that scrolls the list moves with the text
                            if (change.isConsumed && change.type != PointerType.Mouse) pressed = null
                            if (!change.pressed) overLink = link != null
                        }
                        PointerEventType.Exit -> overLink = false
                        PointerEventType.Release -> {
                            val (down, from) = pressed ?: continue
                            pressed = null
                            // the release of a drag is taken by the selection
                            if (change.isConsumed || down != link || (change.position - from).getDistance() > slop) continue
                            change.consume()   // not a click on the row too
                            openLink(link, uriHandler)
                        }
                    }
                }
            }
        }
        .then(if (overLink) Modifier.pointerHoverIcon(PointerIcon.Hand, overrideDescendants = true) else Modifier)
    // a screen reader gets the words without what is not seen
    val spoken = if (broken == null) Modifier else Modifier.semantics { this.text = text }
    Text(
        drawn, modifier.then(links).then(message?.text(index, text.text, layout, broken) ?: Modifier).then(spoken),
        style = style, color = color, textAlign = textAlign, maxLines = maxLines, overflow = overflow,
        onTextLayout = { layout.value = it; onTextLayout(it) },
    )
}

/** The same text with its links in their colour but without what makes Compose handle them; itself when it has none. */
private fun AnnotatedString.withDrawnLinks(): AnnotatedString {
    val links = getLinkAnnotations(0, length)
    if (links.isEmpty()) return this
    return buildAnnotatedString {
        append(this@withDrawnLinks.flatMapAnnotations { if (it.item is LinkAnnotation) emptyList() else listOf(it) })
        for (l in links) l.item.styles?.style?.let { addStyle(it, l.start, l.end) }
    }
}

/** The character drawn at [position]; null beside the glyphs (the empty end of a line, below the last one). */
internal fun TextLayoutResult.charAt(position: Offset): Int? {
    val offset = getOffsetForPosition(position)
    val text = layoutInput.text
    val after = (offset until text.length).firstOrNull { !isUnseen(text[it]) }
    val before = (minOf(offset, text.length) - 1 downTo 0).firstOrNull { !isUnseen(text[it]) }
    return listOfNotNull(after, before).firstOrNull { getBoundingBox(it).contains(position) }
}

private fun linkTarget(text: AnnotatedString, at: Int, link: LinkAnnotation): LinkTarget {
    val path = text.getStringAnnotations(FILE_TAG, at, at + 1).firstOrNull()?.item
    return if (path != null) LinkTarget(null, path) else LinkTarget((link as? LinkAnnotation.Url)?.url, null)
}

private fun openLink(link: LinkAnnotation, uriHandler: UriHandler) {
    val listener = link.linkInteractionListener
    when {
        listener != null -> listener.onClick(link)
        // as Compose does: an address nothing can open is left alone
        link is LinkAnnotation.Url -> try { uriHandler.openUri(link.url) } catch (_: IllegalArgumentException) {}
    }
}

/** An agent's markdown: headings, lists, quotes, code, tables, rules, images and widgets (ios MarkdownView + StreamPacer). */
@Composable
fun MarkdownView(
    text: String,
    onOpenFile: (String) -> Unit,
    modifier: Modifier = Modifier,
    textColor: Color = Leash.colors.textPrimary,
    live: Boolean = false,
    animateEntrance: Boolean = false,
) {
    val reduced = dev.leash.personal.ui.design.LocalReduceMotion.current
    val cache = remember { StreamingMarkdownCache() }
    val pacer = remember { StreamPacer() }
    var active by remember { mutableStateOf(false) }
    var frameTick by remember { mutableLongStateOf(0L) }
    var initialized by remember { mutableStateOf(false) }
    var wasLive by remember { mutableStateOf(false) }

    LaunchedEffect(live, animateEntrance, text.length, reduced) {
        if (!initialized) {
            initialized = true
            wasLive = live
            when {
                reduced -> { pacer.seedSettled(text.length, live); active = false }
                live && text.length <= 48 -> { pacer.updateTarget(text.length, live = true, reducedMotion = false); active = !pacer.isSettled }
                live -> { pacer.seedSettled(text.length, live = true); active = false }
                animateEntrance && text.isNotEmpty() -> { pacer.startEntrance(text.length); active = !pacer.isSettled }
                else -> { pacer.seedSettled(text.length, live = false); active = false }
            }
            frameTick++
        } else if (reduced) {
            wasLive = live
            pacer.seedSettled(text.length, live)
            active = false
            frameTick++
        } else if (live) {
            if (!wasLive) {
                wasLive = true
                if (text.length <= 48) pacer.updateTarget(text.length, live = true, reducedMotion = false)
                else pacer.seedSettled(text.length, live = true)
            } else {
                pacer.updateTarget(text.length, live = true, reducedMotion = false)
            }
            active = !pacer.isSettled
            frameTick++
        } else if (wasLive || active) {
            wasLive = false
            pacer.updateTarget(text.length, live = false, reducedMotion = false)
            active = !pacer.isSettled
            frameTick++
        } else {
            pacer.seedSettled(text.length, live = false)
        }
    }

    LaunchedEffect(active, reduced) {
        if (!active || reduced) return@LaunchedEffect
        while (active) {
            withFrameNanos { nanos ->
                val keepGoing = pacer.tick(nanos / 1_000_000_000.0, reducedMotion = false)
                if (!keepGoing) active = false
                frameTick++
            }
        }
    }

    // Read frameTick so Compose recomposes while the soft edge is settling even after front reaches text.length.
    @Suppress("UNUSED_VARIABLE")
    val tick = frameTick
    // The effects above run after this frame is drawn: words that have just arrived wait for them, or they would all show for one
    // frame and be taken back, and the message would jump.
    val paced = !reduced && when {
        !initialized -> if (live) text.length <= 48 else animateEntrance
        live -> wasLive || text.length <= 48
        else -> wasLive || active
    }
    val shownCount = if (paced) pacer.shownCount.coerceIn(0, text.length) else text.length
    val animating = shownCount < text.length || active && !reduced && !pacer.isSettled
    val shownText = if (shownCount < text.length) text.substring(0, shownCount) else text
    val sanitized = remember(shownText, live || animating) {
        if (live || animating) MarkdownStreamSanitizer.sanitizeDocument(shownText) else shownText
    }
    val blocks = remember(sanitized, live || animating) { cache.parse(sanitized, live = live || animating) }
    val edgePacer = if (animating && pacer.activeEdgeCount > 0) pacer else null
    // table lines held back are not on screen yet: the soft edge stays with the text above them
    val edgeEnd = if (edgePacer != null && blocks.lastOrNull() !is Block.Table) MarkdownParser.endBeforeHeldTable(shownText) else shownCount

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        blocks.forEachIndexed { idx, b ->
            val isEdgeBlock = edgePacer != null && idx == blocks.lastIndex
            MarkdownBlock(b, idx, onOpenFile, textColor, softEdgePacer = if (isEdgeBlock) edgePacer else null, shownCount = edgeEnd)
        }
    }
}

@Composable
private fun applySoftEdge(annotated: AnnotatedString, baseColor: Color, pacer: StreamPacer?, shownCount: Int): AnnotatedString {
    if (pacer == null) return annotated
    return applySoftEdge(annotated, baseColor, Leash.colors.accent, Leash.colors.codeInk, pacer, shownCount)
}

internal fun applySoftEdge(
    annotated: AnnotatedString,
    baseColor: Color,
    accent: Color,
    codeInk: Color,
    pacer: StreamPacer,
    shownCount: Int,
): AnnotatedString {
    val edgeCount = pacer.activeEdgeCount
    if (edgeCount <= 0 || annotated.isEmpty()) return annotated
    val len = annotated.length
    val start = (len - edgeCount).coerceAtLeast(0)
    return buildAnnotatedString {
        append(annotated)
        for (i in start until len) {
            val globalIndex = shownCount - (len - i)
            val alpha = pacer.alphaForChar(globalIndex)
            val tintWeight = pacer.tintWeightForChar(globalIndex)
            if (alpha >= 1f && tintWeight <= 0f) continue
            val charBase = when {
                annotated.getLinkAnnotations(i, i + 1).isNotEmpty() -> accent
                annotated.getStringAnnotations(CODE_TAG, i, i + 1).isNotEmpty() -> codeInk
                else -> baseColor
            }
            val tinted = if (tintWeight > 0f) lerp(charBase, accent, tintWeight) else charBase
            addStyle(SpanStyle(color = tinted.copy(alpha = alpha)), i, i + 1)
        }
    }
}

@Composable
private fun MarkdownBlock(b: Block, number: Int, onOpenFile: (String) -> Unit, color: Color, softEdgePacer: StreamPacer? = null, shownCount: Int = 0) {
    val c = Leash.colors
    val body = Leash.type.reading
    val index = blockIndex(number)
    when (b) {
        is Block.Heading -> {
            val style = when (b.level) {
                1 -> Leash.type.title3
                2 -> Leash.type.headline.copy(fontSize = Leash.type.headline.fontSize * 1.0625f, lineHeight = Leash.type.title3.lineHeight)
                else -> Leash.type.headline
            }
            val inline = applySoftEdge(rememberInline(b.text, onOpenFile, color), color, softEdgePacer, shownCount)
            InlineText(inline, style.semibold(), color, Modifier.padding(top = 6.dp), index = index)
        }
        is Block.Paragraph -> {
            val inline = applySoftEdge(rememberInline(b.text, onOpenFile, color), color, softEdgePacer, shownCount)
            InlineText(inline, body, color, index = index)
        }
        is Block.Bullet -> Row(Modifier.padding(start = (b.indent * 16).dp)) {
            // a 4 dp tertiary dot centred on the first line
            Box(Modifier.width(20.dp).height(with(androidx.compose.ui.platform.LocalDensity.current) { body.lineHeight.toDp() }), contentAlignment = Alignment.CenterStart) {
                Box(Modifier.padding(start = 4.dp).size(4.dp).clip(LeashShapes.capsule).background(c.textTertiary))
            }
            val inline = applySoftEdge(rememberInline(b.text, onOpenFile, color), color, softEdgePacer, shownCount)
            InlineText(inline, body, color, Modifier.weight(1f), index = index)
        }
        is Block.Numbered -> Row(Modifier.padding(start = (b.indent * 16).dp)) {
            Text(b.number + ".", Modifier.width(26.dp), style = body.copy(fontFeatureSettings = "tnum"), color = c.textSecondary)
            val inline = applySoftEdge(rememberInline(b.text, onOpenFile, color), color, softEdgePacer, shownCount)
            InlineText(inline, body, color, Modifier.weight(1f), index = index)
        }
        is Block.Quote -> Row(Modifier.height(IntrinsicSize.Min)) {
            Box(Modifier.padding(vertical = 2.dp).width(2.dp).fillMaxHeight().clip(LeashShapes.capsule).background(c.accent.copy(alpha = 0.35f)))
            val inline = applySoftEdge(rememberInline(b.text, onOpenFile, c.textSecondary), c.textSecondary, softEdgePacer, shownCount)
            InlineText(inline, body, c.textSecondary, Modifier.padding(start = 12.dp), index = index)
        }
        is Block.Code -> CodeBlock(b.code, b.lang, index = index)
        is Block.Table -> MarkdownTable(b, number, onOpenFile, color)
        Block.Rule -> Hairline(Modifier.padding(vertical = 8.dp))
        is Block.Embed -> LocalMarkdownEmbed.current(b.src, Modifier.padding(vertical = 2.dp))
        is Block.Image -> MarkdownImage(b.src, b.alt, modifier = Modifier.padding(vertical = 2.dp))
        is Block.MentionedImages -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            b.srcs.forEach { MarkdownImage(it, quiet = true) }
        }
    }
}

/** A fenced code block: the design system's sunken block with the language and a copy button. */
@Composable
fun CodeBlock(code: String, lang: String, modifier: Modifier = Modifier, index: Long = 0) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    val copiedLabel = stringResource(Res.string.copied)
    CodeBlockView(
        code, modifier, language = lang.ifEmpty { stringResource(Res.string.code_label) },
        copyLabel = stringResource(Res.string.copy),
        copiedLabel = copiedLabel,
        index = index,
        onCopy = {
            scope.launch {
                clipboard.setClipEntry(plainTextClipEntry("code", code))
                dev.leash.personal.ui.design.ToastCenter.show(copiedLabel)
            }
        },
    )
}

/** GFM table as a raised card: expands to fill width when columns fit, scrolls sideways when wide, header tinted. */
@Composable
private fun MarkdownTable(t: Block.Table, number: Int, onOpenFile: (String) -> Unit, color: Color) {
    val c = Leash.colors
    val n = t.header.size
    if (n == 0) return
    val plan = remember { TableColumnPlan() }
    val headerTint = c.textPrimary.copy(alpha = 0.045f)
    BoxWithConstraints(Modifier.fillMaxWidth().clip(LeashShapes.card).background(c.bgRaised).border(1.dp, c.hairline, LeashShapes.card)) {
        val columns = remember(t, maxWidth) { plan.columns(t, maxWidth.value) }
        val widths = remember(columns, maxWidth) { columns.fit(maxWidth.value).map { it.dp } }
        val numeric = columns.numeric
        val tableWidth = widths.fold(0.dp) { acc, w -> acc + w }
        val scroll = rememberScrollState()
        HorizontalScrollBox(scroll, barPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 2.dp, bottom = 4.dp)) { scrollModifier ->
            Column(scrollModifier) {
                (listOf(t.header) + t.rows).forEachIndexed { ri, row ->
                    Row(Modifier.background(if (ri == 0) headerTint else Color.Transparent)) {
                        for (col in 0 until n) {
                            val a = t.align.getOrElse(col) { 0 }
                            val align = when { a == 1 -> TextAlign.Center; a == 2 || numeric[col] -> TextAlign.End; else -> TextAlign.Start }
                            InlineText(
                                rememberInline(row.getOrNull(col) ?: "", onOpenFile),
                                if (ri == 0) Leash.type.subheadline.semibold() else Leash.type.subheadline.copy(fontFeatureSettings = if (numeric[col]) "tnum" else null),
                                if (ri == 0) c.textSecondary else color,
                                Modifier.width(widths[col]).padding(horizontal = 12.dp, vertical = 9.dp),
                                textAlign = align, index = blockIndex(number, ri * n + col),
                            )
                        }
                    }
                    if (ri < t.rows.size) Box(Modifier.width(tableWidth).height(with(androidx.compose.ui.platform.LocalDensity.current) { 1f.toDp() }).background(c.hairline))
                }
            }
        }
    }
}
