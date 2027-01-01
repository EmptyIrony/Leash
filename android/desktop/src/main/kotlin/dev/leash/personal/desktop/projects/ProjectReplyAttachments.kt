package dev.leash.personal.desktop.projects

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.DragData
import androidx.compose.ui.draganddrop.dragData
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.desktop.chat.BarIcon
import dev.leash.personal.desktop.chat.DeskAttachment
import dev.leash.personal.desktop.chat.DesktopAttachmentLoader
import dev.leash.personal.desktop.chat.LoadedAttachments
import dev.leash.personal.desktop.chat.localPlatform
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.chatd_add
import dev.leash.personal.desktop.res.chatd_choose_files_title
import dev.leash.personal.desktop.res.chatd_drop_files
import dev.leash.personal.desktop.res.chatd_files_too_large
import dev.leash.personal.desktop.res.chatd_files_unreadable
import dev.leash.personal.desktop.res.chatd_folder_upload
import dev.leash.personal.desktop.res.chatd_linked_in_place
import dev.leash.personal.desktop.res.chatd_remove_attachment
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.markdown.decodeImageBitmap
import dev.leash.personal.ui.res.choose_files
import dev.leash.personal.ui.res.photo_library
import dev.leash.personal.ui.res.remove_photo
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URI
import javax.imageio.ImageIO
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

// Pictures and files in the reply to a task (ios ProjectReplyField.swift, ProjectReplyState.swift).

/** A picture going with a reply (JPEG). */
internal class ReplyPicture(val jpeg: ByteArray) {
    val id: PlatformUuid = randomUuid()
}

/** What goes with the reply to one task. */
internal data class ReplyAttachments(val pictures: List<ReplyPicture> = emptyList(), val files: List<DeskAttachment> = emptyList()) {
    val count: Int get() = pictures.size + files.size
    val isEmpty: Boolean get() = count == 0
    val ids: Set<PlatformUuid> get() = pictures.map { it.id }.toSet() + files.map { it.id }

    operator fun plus(more: ReplyAttachments) = ReplyAttachments(pictures + more.pictures, files + more.files)

    operator fun minus(those: ReplyAttachments): ReplyAttachments {
        val gone = those.ids
        return ReplyAttachments(pictures.filter { it.id !in gone }, files.filter { it.id !in gone })
    }

    companion object {
        val None = ReplyAttachments()
    }
}

/** True when the board says that the task is gone for good. An archived project is not on it, but may come back. */
internal fun ProjectsBoard.lacks(projectId: String, taskId: String): Boolean {
    val project = projects.firstOrNull { it.id == projectId } ?: return archived.none { it.id == projectId }
    return project.tasks.none { it.id == taskId }
}

/** What of a drop, paste or pick could not be attached, in the composer's words; null when all of it could. */
internal suspend fun LoadedAttachments.problem(): String? = when {
    tooLarge.isNotEmpty() -> getString(Res.string.chatd_files_too_large, FileLimits.MAX_UPLOAD_TEXT, tooLarge.joinToString(", "))
    folders.isNotEmpty() -> getString(Res.string.chatd_folder_upload, folders.joinToString(", "))
    unreadable.isNotEmpty() -> getString(Res.string.chatd_files_unreadable, unreadable.joinToString(", "))
    else -> null
}

/** [jpeg] as PNG, for an agent that takes pictures only as files. */
internal suspend fun png(jpeg: ByteArray): ByteArray = withContext(Dispatchers.IO) {
    ByteArrayOutputStream().also { ImageIO.write(ImageIO.read(ByteArrayInputStream(jpeg)), "png", it) }.toByteArray()
}

/** Where attachments come from besides a drop: what Ctrl+V would paste, and the system's Open dialog. */
internal class AttachmentSources(
    val clipboard: () -> DesktopAttachmentLoader.ClipboardContent? = DesktopAttachmentLoader::clipboardContent,
    val pick: (title: String) -> List<File> = DesktopAttachmentLoader::pickFiles,
)

internal val LocalAttachmentSources = staticCompositionLocalOf { AttachmentSources() }

/** "+": pictures or files, both from the Open dialog, as in a conversation's composer. */
@Composable
internal fun ReplyAddMenu(enabled: Boolean, photos: Boolean, onPick: (List<File>) -> Unit) {
    val sources = LocalAttachmentSources.current
    val title = stringResource(Res.string.chatd_choose_files_title)
    var open by remember { mutableStateOf(false) }
    val pick = { open = false; onPick(sources.pick(title)) }
    Box {
        BarIcon(LeashIcons.plus, Leash.colors.textSecondary, stringResource(Res.string.chatd_add), enabled = enabled) { open = true }
        LeashMenu(open, { open = false }) {
            if (photos) LeashMenuItem(stringResource(SharedRes.string.photo_library), pick, icon = LeashIcons.photo)
            LeashMenuItem(stringResource(SharedRes.string.choose_files), pick, icon = LeashIcons.folder)
        }
    }
}

/** The pictures and files, each with its button to take it out again; faded while they are on their way ([uploading]). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ReplyAttachmentStrip(attachments: ReplyAttachments, uploading: Boolean, onRemove: (ReplyAttachments) -> Unit, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().heightIn(max = 156.dp).verticalScroll(rememberScrollState()).animateContentSize(Motion.layout())) {
        // wrapped, not in a line to scroll sideways as on the Mac: a mouse wheel does not reach what is beyond the edge
        FlowRow(
            Modifier.padding(top = 6.dp, end = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp), itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            for (p in attachments.pictures) key(p.id) { Thumbnail(p, uploading) { onRemove(ReplyAttachments(pictures = listOf(p))) } }
            for (f in attachments.files) key(f.id) { FileChip(f, uploading) { onRemove(ReplyAttachments(files = listOf(f))) } }
        }
    }
}

@Composable
private fun Thumbnail(picture: ReplyPicture, uploading: Boolean, onRemove: () -> Unit) {
    val image = remember(picture) { decodeImageBitmap(picture.jpeg, 160) } ?: return
    val shape = ContinuousShape(DeskRadius.row)
    Box(Modifier.fadesIn().size(52.dp)) {
        Image(image, null, Modifier.size(52.dp).alpha(if (uploading) 0.5f else 1f).clip(shape).border(1.dp, Desk.colors.sunkenBorder, shape), contentScale = ContentScale.Crop)
        if (!uploading) RemoveBadge(stringResource(SharedRes.string.remove_photo), Modifier.align(Alignment.TopEnd), onRemove)
    }
}

@Composable
private fun FileChip(file: DeskAttachment, uploading: Boolean, onRemove: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(DeskRadius.row)
    val linked = file as? DeskAttachment.Linked
    val folder = linked?.let { AttachmentMapper.compactFolderLabel(it.mapped.agentPath, System.getProperty("user.home").orEmpty(), localPlatform) }
    val detail = folder ?: FileLimits.sizeText((file as DeskAttachment.Upload).file.size.toLong())
    Box(Modifier.fadesIn(), contentAlignment = Alignment.Center) {
        val chip = @Composable {
            Row(
                Modifier.size(168.dp, 44.dp).alpha(if (uploading) 0.5f else 1f).background(Desk.colors.sunkenBg, shape).border(1.dp, Desk.colors.sunkenBorder, shape).padding(start = 10.dp, end = 14.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(Modifier.width(22.dp), contentAlignment = Alignment.Center) {
                    Icon(if (linked?.mapped?.isDirectoryHint == true) LeashIcons.folder else LeashIcons.file, null, Modifier.size(17.dp), tint = c.accent)
                }
                Column(Modifier.weight(1f)) {
                    Text(file.name, style = DeskType.of(12.5f, FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                    Text(detail, style = DeskType.meta, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                }
            }
        }
        if (folder != null) DeskTooltip(stringResource(Res.string.chatd_linked_in_place, folder)) { chip() } else chip()
        if (uploading) Spinner(size = 16.dp) else RemoveBadge(stringResource(Res.string.chatd_remove_attachment) + " " + file.name, Modifier.align(Alignment.TopEnd), onRemove)
    }
}

/** The round × over an attachment's corner. */
@Composable
private fun RemoveBadge(label: String, modifier: Modifier, onClick: () -> Unit) {
    Box(
        modifier.offset(x = 4.dp, y = (-4).dp).size(18.dp).pressable(scale = PressScale.Compact, onClickLabel = label, onClick = onClick).background(Color.Black.copy(alpha = 0.6f), CircleShape),
        contentAlignment = Alignment.Center,
    ) { Icon(LeashIcons.close, label, Modifier.size(11.dp), tint = Color.White) }
}

/** [value], and after it is gone the one before: what a part shows while it closes. */
@Composable
internal fun <T : Any> lastShown(value: T?): T? {
    var last by remember { mutableStateOf(value) }
    if (value != null) last = value
    return last
}

/** What is added fades in as its place opens. */
@Composable
private fun Modifier.fadesIn(): Modifier {
    val shown = remember { Animatable(0f) }
    val spec = Motion.layout<Float>()
    LaunchedEffect(Unit) { shown.animateTo(1f, spec) }
    return graphicsLayer { alpha = shown.value }
}

/** What went wrong with a reply, until the user has read it. */
@Composable
internal fun ReplyErrorLine(message: String, dismissLabel: String, onDismiss: () -> Unit) {
    val c = Leash.colors
    Row(Modifier.fillMaxWidth().padding(start = 2.dp, top = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(LeashIcons.warning, null, Modifier.padding(top = 2.dp).size(13.dp), tint = c.danger)
        Text(message, style = DeskType.trayDetail, color = c.textPrimary, modifier = Modifier.weight(1f))
        Box(Modifier.size(20.dp).pressable(scale = PressScale.Compact, onClickLabel = dismissLabel, onClick = onDismiss), contentAlignment = Alignment.Center) {
            Icon(LeashIcons.close, dismissLabel, Modifier.size(11.dp), tint = c.textSecondary)
        }
    }
}

/** Says over the field that the files would be attached if they were let go here. */
@Composable
internal fun ReplyDropHint(modifier: Modifier) {
    val c = Leash.colors
    Row(
        modifier.background(c.bgBase.copy(alpha = 0.92f), CircleShape).padding(horizontal = 12.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(LeashIcons.plus, null, Modifier.size(13.dp), tint = c.accent)
        Text(stringResource(Res.string.chatd_drop_files), style = DeskType.composerControl, color = c.textPrimary)
    }
}

/**
 * Takes files from File Explorer. [takes] is asked anew when they are let go: a page that is fading out, or that shows another
 * task by then, must not take them for the task before.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
internal fun Modifier.replyDropTarget(takes: () -> Boolean, onOver: (Boolean) -> Unit, onDrop: (List<File>) -> Unit): Modifier {
    val currentTakes by rememberUpdatedState(takes)
    val currentOnOver by rememberUpdatedState(onOver)
    val currentOnDrop by rememberUpdatedState(onDrop)
    val target = remember {
        object : DragAndDropTarget {
            override fun onEntered(event: DragAndDropEvent) = currentOnOver(true)
            override fun onExited(event: DragAndDropEvent) = currentOnOver(false)
            override fun onEnded(event: DragAndDropEvent) = currentOnOver(false)
            override fun onDrop(event: DragAndDropEvent): Boolean {
                currentOnOver(false)
                val data = event.dragData() as? DragData.FilesList ?: return false
                val files = data.readFiles().mapNotNull { runCatching { File(URI(it)) }.getOrNull() }
                if (files.isEmpty() || !currentTakes()) return false
                currentOnDrop(files)
                return true
            }
        }
    }
    return dragAndDropTarget(shouldStartDragAndDrop = { currentTakes() && it.dragData() is DragData.FilesList }, target = target)
}
