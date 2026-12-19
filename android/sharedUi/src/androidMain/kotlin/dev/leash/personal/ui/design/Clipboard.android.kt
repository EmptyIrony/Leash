package dev.leash.personal.ui.design

import android.content.ClipData
import androidx.compose.ui.platform.ClipEntry

actual fun plainTextClipEntry(label: String, text: String): ClipEntry = ClipEntry(ClipData.newPlainText(label, text))
