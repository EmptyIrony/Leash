package dev.leash.personal.desktop

import java.awt.Desktop
import java.io.File
import java.io.IOException
import java.net.URI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Hands links and files to Windows (the default browser, the file's app, File Explorer). False when nothing took them. */
object DesktopOpener {
    suspend fun openUrl(url: String): Boolean = withDesktop(Desktop.Action.BROWSE) { browse(URI(url)) }

    suspend fun openFile(file: File): Boolean = withDesktop(Desktop.Action.OPEN) { open(file) }

    suspend fun showInExplorer(file: File): Boolean = withDesktop(Desktop.Action.BROWSE_FILE_DIR) { browseFileDirectory(file) }

    private suspend fun withDesktop(action: Desktop.Action, f: Desktop.() -> Unit): Boolean = withContext(Dispatchers.IO) {
        if (!Desktop.isDesktopSupported() || !Desktop.getDesktop().isSupported(action)) return@withContext false
        try {
            Desktop.getDesktop().f()
            true
        } catch (e: IOException) {
            false
        } catch (e: IllegalArgumentException) {
            false
        } catch (e: UnsupportedOperationException) {
            false
        }
    }
}
