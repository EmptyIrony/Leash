package dev.leash.personal.desktop.chat

import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.chat.AttachmentPolicy
import dev.leash.personal.ui.files.FileKinds
import java.awt.FileDialog
import java.awt.Frame
import java.awt.Image
import java.awt.Toolkit
import java.awt.datatransfer.DataFlavor
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.io.File
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageWriteParam
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A file going with the next message: uploaded to the agent's host, or linked where it already is (ios PendingFile). */
sealed interface DeskAttachment {
    val id: PlatformUuid
    val name: String

    /** Bytes read here, uploaded when the message is sent. */
    class Upload(val file: PendingFile) : DeskAttachment {
        override val id get() = file.id
        override val name get() = file.name
    }

    /** A file or folder the agent opens where it is (AttachmentMapper): nothing is read or copied. */
    class Linked(val mapped: AttachmentMapper.MappedPath, val size: Long?, val mime: String?, override val id: PlatformUuid = randomUuid()) : DeskAttachment {
        override val name get() = mapped.name
    }
}

/** What dropping, pasting or picking files gave: photos (JPEG), attachments, and the names that could not go. */
class LoadedAttachments(
    val images: List<ByteArray>,
    val files: List<DeskAttachment>,
    val tooLarge: List<String>,
    val unreadable: List<String>,
    val folders: List<String>,
)

/**
 * Reads what File Explorer hands the composer (drag and drop, Ctrl+V, the file dialog), with the Mac's rules: an image
 * becomes a photo when the agent takes images (scaled to 1600 px, JPEG 80), a file the agent can reach is linked in place,
 * any other file is read whole up to the upload cap, and a folder can only be linked.
 */
object DesktopAttachmentLoader {
    private val imageExtensions = setOf("png", "jpg", "jpeg", "webp", "gif", "bmp", "tif", "tiff")

    suspend fun load(paths: List<File>, ctx: AttachmentMapper.HostContext, imageInput: Boolean, photoRoom: Int): LoadedAttachments = withContext(Dispatchers.IO) {
        val images = mutableListOf<ByteArray>()
        val files = mutableListOf<DeskAttachment>()
        val tooLarge = mutableListOf<String>()
        val unreadable = mutableListOf<String>()
        val folders = mutableListOf<String>()
        for (f in paths) {
            val isDir = f.isDirectory
            if (!isDir && imageInput && images.size < photoRoom && f.extension.lowercase() in imageExtensions) {
                val jpeg = runCatching { jpeg(ImageIO.read(f)) }.getOrNull()
                if (jpeg != null) { images += jpeg; continue }
            }
            val mapped = AttachmentMapper.mapToAgentPath(f.absolutePath, isDir, ctx)
            when {
                mapped != null -> files += DeskAttachment.Linked(mapped, if (isDir) null else f.length(), if (isDir) null else FileKinds.mimeFor(f.name, null))
                isDir -> folders += f.name
                AttachmentPolicy.tooLarge(f.length()) -> tooLarge += f.name
                else -> {
                    val bytes = runCatching { f.readBytes() }.getOrNull()
                    when {
                        bytes == null -> unreadable += f.name
                        bytes.size > FileLimits.MAX_UPLOAD_BYTES -> tooLarge += f.name
                        else -> files += DeskAttachment.Upload(PendingFile(f.name, bytes))
                    }
                }
            }
        }
        LoadedAttachments(images, files, tooLarge, unreadable, folders)
    }

    /** What Ctrl+V would paste besides text: copied files, or an image (a screenshot). Null when the clipboard holds neither. */
    fun clipboardContent(): ClipboardContent? = runCatching {
        val cb = Toolkit.getDefaultToolkit().systemClipboard
        when {
            cb.isDataFlavorAvailable(DataFlavor.javaFileListFlavor) ->
                (cb.getData(DataFlavor.javaFileListFlavor) as? List<*>)?.filterIsInstance<File>()?.takeIf { it.isNotEmpty() }?.let { ClipboardContent.Files(it) }
            cb.isDataFlavorAvailable(DataFlavor.imageFlavor) -> (cb.getData(DataFlavor.imageFlavor) as? Image)?.let { ClipboardContent.Picture(it) }
            else -> null
        }
    }.getOrNull()

    sealed interface ClipboardContent {
        class Files(val files: List<File>) : ClipboardContent
        class Picture(val image: Image) : ClipboardContent
    }

    /** The system's Open dialog, several files at once; empty when cancelled. Blocks until it closes (call from a click). */
    fun pickFiles(title: String): List<File> {
        val dialog = FileDialog(null as Frame?, title, FileDialog.LOAD).apply { isMultipleMode = true }
        dialog.isVisible = true
        return dialog.files?.toList().orEmpty()
    }

    /** [image] scaled so no side passes 1600 px, as JPEG 80 (ios ImageTools.jpeg); null when it can't be drawn. */
    suspend fun jpeg(image: Image?): ByteArray? = withContext(Dispatchers.IO) {
        if (image == null) return@withContext null
        val w0 = image.getWidth(null)
        val h0 = image.getHeight(null)
        if (w0 <= 0 || h0 <= 0) return@withContext null
        val (w, h) = AttachmentPolicy.scaled(w0, h0)
        val rgb = BufferedImage(w, h, BufferedImage.TYPE_INT_RGB)
        val g = rgb.createGraphics()
        try {
            g.setRenderingHint(java.awt.RenderingHints.KEY_INTERPOLATION, java.awt.RenderingHints.VALUE_INTERPOLATION_BILINEAR)
            g.color = java.awt.Color.WHITE
            g.fillRect(0, 0, w, h)
            g.drawImage(image, 0, 0, w, h, null)
        } finally {
            g.dispose()
        }
        val writer = ImageIO.getImageWritersByFormatName("jpg").next()
        val out = ByteArrayOutputStream()
        try {
            ImageIO.createImageOutputStream(out).use { ios ->
                writer.output = ios
                val param = writer.defaultWriteParam.apply {
                    compressionMode = ImageWriteParam.MODE_EXPLICIT
                    compressionQuality = AttachmentPolicy.PHOTO_QUALITY / 100f
                }
                writer.write(null, IIOImage(rgb, null, null), param)
            }
        } finally {
            writer.dispose()
        }
        out.toByteArray()
    }
}
