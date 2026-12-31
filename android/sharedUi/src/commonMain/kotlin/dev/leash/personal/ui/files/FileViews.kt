package dev.leash.personal.ui.files

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.FileDownloadProgress
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.hostFileName
import dev.leash.personal.core.splitLineSuffix
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.file_no_preview
import dev.leash.personal.ui.res.file_no_preview_detail
import dev.leash.personal.ui.res.file_open_with
import dev.leash.personal.ui.res.file_save
import dev.leash.personal.ui.res.file_share
import dev.leash.personal.ui.res.file_too_large_note

/** What the file viewer was asked to show: a file on the agent's host, or an image the transcript already holds. */
sealed interface ViewTarget {
    data class Path(val path: String) : ViewTarget
    class Bytes(val name: String, val data: ByteArray) : ViewTarget
}

/** The viewer's title: the file's name. */
fun ViewTarget.title(): String = when (this) {
    is ViewTarget.Path -> hostFileName(splitLineSuffix(path).first)
    is ViewTarget.Bytes -> name
}

/** A longer line is cut when drawn (a minified bundle on one line would cost more than it shows). */
private const val MAX_LINE_CHARS = 2_000

fun textLines(raw: String): List<String> = raw.split('\n').map { if (it.length > MAX_LINE_CHARS) it.take(MAX_LINE_CHARS) + "…" else it }

/** A file on its way from the agent's host: its glyph and name, a bar and "1.2 MB / 3.4 MB · 35%". */
@Composable
fun FileDownloadProgressView(title: String, p: FileDownloadProgress, top: Dp) {
    val c = Leash.colors
    val pct = (p.fraction * 100f).toInt()
    Column(
        Modifier.fillMaxSize().padding(top = top + 96.dp, start = 32.dp, end = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(FileKinds.glyph(title).icon(), null, Modifier.size(40.dp), tint = c.textSecondary)
        Text(title, style = Leash.type.headline, color = c.textPrimary, textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.MiddleEllipsis)
        LinearProgressIndicator(
            progress = { p.fraction },
            modifier = Modifier.width(240.dp),
            color = c.accent,
            trackColor = c.hairline,
        )
        Text(
            "${FileLimits.sizeText(p.receivedBytes)} / ${FileLimits.sizeText(p.totalBytes)} · $pct%",
            style = Leash.type.caption,
            color = c.textSecondary,
        )
    }
}

/** Source and text files: a number gutter, a hairline of highlight on the line a path pointed at ("File.kt:42"), sideways scroll or wrapped lines. */
@Composable
fun FileTextLines(lines: List<String>, wrap: Boolean, highlight: Int?, top: Dp, previewOnly: Boolean) {
    val c = Leash.colors
    val style = Leash.type.monoSmall
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val digits = lines.size.toString().length.coerceAtLeast(2)
    val gutter = with(density) { measurer.measure("0".repeat(digits), style).size.width.toDp() }
    val longest = remember(lines) { lines.maxByOrNull { it.length } ?: "" }
    val contentW = remember(longest, style) { measurer.measure(longest.replace("\t", "    "), style).size.width }
    val list = rememberLazyListState()
    LaunchedEffect(highlight, lines) { if (highlight != null && highlight in 1..lines.size) list.scrollToItem((highlight - 1 - 3).coerceAtLeast(0)) }
    val hl = c.selectedFill
    val rows: @Composable (Modifier) -> Unit = { m ->
        androidx.compose.foundation.text.selection.SelectionContainer {
            LazyColumn(m, state = list, contentPadding = PaddingValues(top = top, bottom = 24.dp)) {
                itemsIndexed(lines) { i, line ->
                    Row(Modifier.fillMaxWidth().background(if (highlight == i + 1) hl else androidx.compose.ui.graphics.Color.Transparent).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        androidx.compose.foundation.text.selection.DisableSelection {
                            Text((i + 1).toString(), Modifier.width(gutter), style = style, color = c.textTertiary, textAlign = TextAlign.End, softWrap = false)
                        }
                        Text(line.replace("\t", "    ").ifEmpty { " " }, if (wrap) Modifier.weight(1f) else Modifier, style = style, color = c.textPrimary, softWrap = wrap)
                    }
                }
                if (previewOnly) item("note") {
                    Text(stringResource(Res.string.file_too_large_note), Modifier.fillMaxWidth().padding(16.dp), style = Leash.type.caption, color = c.textSecondary, textAlign = TextAlign.Center)
                }
            }
        }
    }
    Box(Modifier.fillMaxSize().navigationBarsPadding()) {
        if (wrap) rows(Modifier.fillMaxSize())
        else Box(Modifier.fillMaxSize().horizontalScroll(rememberScrollState())) {
            rows(Modifier.fillMaxHeight().width(gutter + with(density) { contentW.toDp() } + 12.dp + 12.dp + 10.dp + 24.dp))
        }
    }
}

/** A file with no preview here: what it is and how to hand it over. */
@Composable
fun OtherFileCard(name: String, size: Long, mime: String, top: Dp, onShare: () -> Unit, onOpen: () -> Unit, onSave: () -> Unit) {
    val c = Leash.colors
    Column(
        Modifier.fillMaxSize().padding(top = top + 56.dp, start = 24.dp, end = 24.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(FileKinds.glyph(name).icon(), null, Modifier.size(48.dp), tint = c.accent)
        Text(name, style = Leash.type.title3, color = c.textPrimary, textAlign = TextAlign.Center, maxLines = 3, overflow = TextOverflow.MiddleEllipsis)
        Text(FileLimits.sizeText(size) + " · " + mime, style = Leash.type.footnote, color = c.textSecondary)
        Text(stringResource(Res.string.file_no_preview) + "\n" + stringResource(Res.string.file_no_preview_detail), style = Leash.type.subheadline, color = c.textSecondary, textAlign = TextAlign.Center)
        Column(Modifier.padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            LeashButton(stringResource(Res.string.file_open_with), onOpen, icon = LeashIcons.openExternal)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LeashButton(stringResource(Res.string.file_share), onShare, style = ButtonStyle.Tinted, size = ButtonSize.Regular, icon = LeashIcons.share)
                LeashButton(stringResource(Res.string.file_save), onSave, style = ButtonStyle.Tinted, size = ButtonSize.Regular, icon = LeashIcons.saveFile)
            }
        }
    }
}

/** The glyph for a file kind. */
fun FileGlyph.icon(): ImageVector = when (this) {
    FileGlyph.Pdf -> LeashIcons.pdf
    FileGlyph.Image -> LeashIcons.photo
    FileGlyph.Video -> LeashIcons.video
    FileGlyph.Audio -> LeashIcons.audio
    FileGlyph.Archive -> LeashIcons.archive
    FileGlyph.Table -> LeashIcons.table
    FileGlyph.Slides -> LeashIcons.slides
    FileGlyph.Text -> LeashIcons.read
    FileGlyph.Doc -> LeashIcons.file
}
