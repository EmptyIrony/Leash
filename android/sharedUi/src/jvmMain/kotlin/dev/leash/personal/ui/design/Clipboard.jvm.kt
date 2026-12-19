package dev.leash.personal.ui.design

import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.platform.ClipEntry
import java.awt.datatransfer.StringSelection

// the desktop's clipboard is AWT's (Toolkit.getSystemClipboard), which takes a Transferable; it has no clip labels
@OptIn(ExperimentalComposeUiApi::class)
actual fun plainTextClipEntry(label: String, text: String): ClipEntry = ClipEntry(StringSelection(text))
