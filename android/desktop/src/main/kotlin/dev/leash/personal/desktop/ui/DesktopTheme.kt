package dev.leash.personal.desktop.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.design.LeashDesignTheme
import dev.leash.personal.ui.markdown.LocalMarkdownEmbed

/**
 * The window's theme: the shared Leash design system (colours, type, press feedback, reduced motion), the Mac's own surfaces
 * ([LocalDeskColors]), and the desktop's answers to the shared screens' seams (error wording, agent widgets). [dark] is passed
 * in (the window reads the system setting, the screenshot renderer sets it), so every screen renders in both.
 */
@Composable
fun DesktopTheme(dark: Boolean, content: @Composable () -> Unit) {
    LeashDesignTheme(dark = dark, systemBars = false) {
        val desk = remember(dark) { DeskColors.of(dark) }
        CompositionLocalProvider(
            LocalDeskColors provides desk,
            LocalErrorText provides ::desktopErrorText,
            LocalMarkdownEmbed provides { src, modifier -> DesktopEmbedLink(src, modifier) },
            content = content,
        )
    }
}
