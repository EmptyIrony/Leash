package dev.leash.personal.ui.design

import androidx.compose.ui.platform.ClipEntry

/** A clipboard entry holding plain [text] ([label] names it to the system where it asks, as Android's clip label). */
expect fun plainTextClipEntry(label: String, text: String): ClipEntry
