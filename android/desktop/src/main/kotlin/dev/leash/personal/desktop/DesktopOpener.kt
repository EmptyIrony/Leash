package dev.leash.personal.desktop

import dev.leash.personal.desktop.workspace.DesktopLocalProcess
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

    /** Starts Explorer; tests look at the command instead. */
    internal var start: (ProcessBuilder) -> Unit = { it.start() }

    /** Java offers this on the Mac and on some Linux desktops only, so on Windows Explorer itself is asked. */
    suspend fun showInExplorer(file: File): Boolean {
        if (!onWindows) return withDesktop(Desktop.Action.BROWSE_FILE_DIR) { browseFileDirectory(file) }
        return withContext(Dispatchers.IO) {
            try {
                start(DesktopLocalProcess.explorerAt(file))
                true
            } catch (e: IOException) {
                false
            }
        }
    }

    /** Whether Windows, asked to open a file of this name, may run it instead of showing it: a program, a script, a shortcut. */
    fun startsProgram(name: String): Boolean = name.trimEnd('.', ' ').substringAfterLast('.', "").lowercase() in PROGRAMS

    private val onWindows = System.getProperty("os.name").orEmpty().startsWith("Windows")

    private val PROGRAMS = setOf(
        "exe", "com", "scr", "pif", "cpl", "msi", "msp", "msix", "msixbundle", "appx", "appxbundle", "appinstaller", "application", "appref-ms", "gadget",
        "bat", "cmd", "ps1", "psm1", "psd1", "ps1xml", "psc1", "vbs", "vbe", "js", "jse", "wsf", "wsh", "wsc", "sct", "hta", "msc", "msh", "ahk",
        "py", "pyw", "pyz", "pyzw", "pyc", "rb", "rbw", "pl", "php", "lua", "tcl", "sh", "bash", "zsh", "jar", "jnlp",
        "lnk", "url", "scf", "library-ms", "search-ms", "settingcontent-ms", "reg", "inf", "chm", "hlp", "xll", "diagcab",
    )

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
