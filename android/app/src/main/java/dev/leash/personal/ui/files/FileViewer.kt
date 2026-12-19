package dev.leash.personal.ui.files

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import dev.leash.personal.core.Problem
import dev.leash.personal.core.toProblem
import dev.leash.personal.text.problemText
import dev.leash.personal.text.res
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.FileDownloadProgress
import dev.leash.personal.core.splitLineSuffix
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.components.LeashFullScreen
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.GlassCircleButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.TitleAlign
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.file_copy_path
import dev.leash.personal.ui.res.file_more
import dev.leash.personal.ui.res.file_no_app
import dev.leash.personal.ui.res.file_no_wrap
import dev.leash.personal.ui.res.file_open_with
import dev.leash.personal.ui.res.file_save
import dev.leash.personal.ui.res.file_save_failed
import dev.leash.personal.ui.res.file_saved
import dev.leash.personal.ui.res.file_share
import dev.leash.personal.ui.res.file_wrap
import dev.leash.personal.ui.design.plainTextClipEntry

/**
 * Gives a screen's transcript views a way to open files: tool paths, links in markdown, attachment chips, the project
 * browser. [LocalOpenFile] shows the viewer above the screen; [LocalTranscript] says whose host relative paths come from.
 */
@Composable
fun ProvideFiles(model: AppModel, agent: String, sessionId: String?, content: @Composable () -> Unit) {
    var target by remember { mutableStateOf<ViewTarget?>(null) }
    CompositionLocalProvider(
        LocalAppModel provides model,
        LocalTranscript provides Transcript(agent, sessionId),
        LocalOpenFile provides { target = ViewTarget.Path(it) },
        LocalOpenImage provides { name, data -> target = ViewTarget.Bytes(name, data) },
        content = content,
    )
    target?.let { FileViewerPage(it, model, agent, sessionId) { target = null } }
}

/** The viewer page: text with line numbers, images that zoom, PDF pages, or a card that hands the file to another app. */
@Composable
fun FileViewerPage(target: ViewTarget, model: AppModel, agent: String, sessionId: String?, onClose: () -> Unit) {
    val context = LocalContext.current
    val store = remember(context) { FileCache.store(context) }
    val res = res()
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboard.current
    var attempt by remember { mutableIntStateOf(0) }
    var loaded by remember(target) { mutableStateOf<Loaded?>(null) }
    var error by remember(target) { mutableStateOf<Problem?>(null) }
    var progress by remember(target) { mutableStateOf<FileDownloadProgress?>(null) }
    var wrap by remember { mutableStateOf(false) }
    var toast by remember { mutableStateOf<String?>(null) }
    var menu by remember { mutableStateOf(false) }
    LaunchedEffect(target, attempt) {
        loaded = null; error = null; progress = null
        try { loaded = loadTarget(store, model, target, agent, sessionId) { progress = it } }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = e.toProblem() }
    }
    LaunchedEffect(toast) { if (toast != null) { delay(2_500); toast = null } }

    val title = target.title()
    // a file on the phone for Share / Open with / Save: the viewer's own copy, or one written on demand (a photo from a message)
    suspend fun fileOf(l: Loaded): File? = when (l) {
        is Loaded.Text -> l.file ?: withContext(Dispatchers.IO) { FileCache.write(context, title, l.raw.toByteArray()) }
        is Loaded.Image -> l.file ?: withContext(Dispatchers.IO) { l.data?.let { FileCache.write(context, l.name, it) } }
        is Loaded.Pdf -> l.file
        is Loaded.Other -> l.file
        is Loaded.TooLarge, is Loaded.Directory -> null
    }
    fun mimeOf(l: Loaded) = when (l) {
        is Loaded.Other -> l.mime
        is Loaded.Pdf -> "application/pdf"
        is Loaded.Image -> FileKinds.mimeFor(l.name, null)
        else -> FileKinds.mimeFor(title, null)
    }
    val savedText = stringResource(Res.string.file_saved)
    val saveFailedText = stringResource(Res.string.file_save_failed)
    val noAppText = stringResource(Res.string.file_no_app)
    val shareTitle = stringResource(Res.string.file_share)
    val openTitle = stringResource(Res.string.file_open_with)
    var pendingSave by remember { mutableStateOf<File?>(null) }
    val saver = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("*/*")) { uri ->
        val f = pendingSave
        if (uri != null && f != null) scope.launch { toast = if (withContext(Dispatchers.IO) { FileCache.copyTo(context, f, uri) }) savedText else saveFailedText }
    }
    val l = loaded
    val hasFile = l != null && l !is Loaded.TooLarge && l !is Loaded.Directory
    val isText = l is Loaded.Text

    LeashFullScreen(
        title = title, onDismiss = onClose, toast = toast, titleAlign = TitleAlign.Start,
        edgeVisible = l is Loaded.Text || l is Loaded.Other,
        actions = {
            if (isText) GlassCircleButton(LeashIcons.wrapText, stringResource(if (wrap) Res.string.file_no_wrap else Res.string.file_wrap), { wrap = !wrap }, tint = if (wrap) Leash.colors.accentControl else Leash.colors.textPrimary)
            if (hasFile) GlassCircleButton(LeashIcons.share, shareTitle, { scope.launch { l?.let { fileOf(it) }?.let { FileCache.share(context, it, mimeOf(l), shareTitle) } } })
            Box {
                GlassCircleButton(LeashIcons.more, stringResource(Res.string.file_more), { menu = true })
                LeashMenu(menu, { menu = false }) {
                    if (hasFile) LeashMenuItem(stringResource(Res.string.file_save), { menu = false; scope.launch { l?.let { fileOf(it) }?.let { pendingSave = it; saver.launch(it.name) } } }, icon = LeashIcons.saveFile)
                    if (hasFile) LeashMenuItem(openTitle, {
                        menu = false
                        scope.launch { val f = l?.let { fileOf(it) } ?: return@launch; if (!FileCache.openWith(context, f, mimeOf(l), openTitle)) toast = noAppText }
                    }, icon = LeashIcons.openExternal)
                    if (target is ViewTarget.Path) LeashMenuItem(stringResource(Res.string.file_copy_path), {
                        menu = false
                        scope.launch { clipboard.setClipEntry(plainTextClipEntry("path", splitLineSuffix(target.path).first)) }
                    }, icon = LeashIcons.copy)
                }
            }
        },
    ) { top ->
        FileViewerBody(
            target, l, error, progress, wrap, top,
            problemText = { res.problemText(it) },
            onRetry = { attempt++ },
            onCopyPath = { path -> scope.launch { clipboard.setClipEntry(plainTextClipEntry("path", path)) } },
            onShare = { o -> FileCache.share(context, o.file, o.mime, shareTitle) },
            onOpen = { o -> if (!FileCache.openWith(context, o.file, o.mime, openTitle)) toast = noAppText },
            onSave = { o -> pendingSave = o.file; saver.launch(o.file.name) },
        )
    }
}
