package dev.leash.personal.ui.files

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.FileDownloadProgress
import dev.leash.personal.core.Problem
import dev.leash.personal.core.splitLineSuffix
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.file_cant_open
import dev.leash.personal.ui.res.file_copy_path
import dev.leash.personal.ui.res.file_is_directory
import dev.leash.personal.ui.res.file_loading
import dev.leash.personal.ui.res.file_too_large
import dev.leash.personal.ui.res.try_again
import java.io.File
import org.jetbrains.compose.resources.stringResource

/** The pages of a PDF, each rendered when it scrolls into view; only where [pdfPagesSupported] (see [loadTarget]). */
@Composable
expect fun PdfPages(file: File, top: Dp, modifier: Modifier = Modifier)

/**
 * What the viewer page shows under its top bar ([top]): the failure, the download, text with line numbers, an image that
 * zooms, PDF pages, or a card that hands the file to another app. The page around it owns the chrome and the platform's
 * Share / Open with / Save; [problemText] is the app's wording of a failure.
 */
@Composable
fun FileViewerBody(
    target: ViewTarget,
    loaded: Loaded?,
    error: Problem?,
    progress: FileDownloadProgress?,
    wrap: Boolean,
    top: Dp,
    problemText: (Problem) -> String,
    onRetry: () -> Unit,
    onCopyPath: (String) -> Unit,
    onShare: (Loaded.Other) -> Unit,
    onOpen: (Loaded.Other) -> Unit,
    onSave: (Loaded.Other) -> Unit,
) {
    val title = target.title()
    val l = loaded
    when {
        error != null -> EmptyState(
            LeashIcons.failed, stringResource(Res.string.file_cant_open), Modifier.fillMaxSize().padding(top = top + 80.dp),
            message = problemText(error), actionLabel = stringResource(Res.string.try_again), onAction = onRetry,
        )
        l == null -> {
            val p = progress
            if (p != null && p.totalBytes > 0L) FileDownloadProgressView(title, p, top)
            else LoadingState(stringResource(Res.string.file_loading), Modifier.fillMaxWidth().padding(top = top + 96.dp), delayMs = 150)
        }
        l is Loaded.TooLarge -> EmptyState(
            LeashIcons.file, stringResource(Res.string.file_too_large), Modifier.fillMaxSize().padding(top = top + 80.dp),
            message = problemText(l.problem),
            actionLabel = stringResource(Res.string.file_copy_path),
            onAction = { (target as? ViewTarget.Path)?.let { t -> onCopyPath(splitLineSuffix(t.path).first) } },
        )
        l is Loaded.Directory -> EmptyState(
            LeashIcons.folder, stringResource(Res.string.file_is_directory), Modifier.fillMaxSize().padding(top = top + 80.dp),
            message = l.path,
            actionLabel = stringResource(Res.string.file_copy_path),
            onAction = { onCopyPath(l.path) },
        )
        l is Loaded.Text -> FileTextLines(l.lines, wrap, l.startLine, top, l.previewOnly)
        l is Loaded.Image -> ZoomableImage(l.bitmap, title, Modifier.padding(top = top - 8.dp).navigationBarsPadding())
        l is Loaded.Pdf -> PdfPages(l.file, top)
        l is Loaded.Other -> OtherFileCard(title, l.size, l.mime, top, onShare = { onShare(l) }, onOpen = { onOpen(l) }, onSave = { onSave(l) })
    }
}
