package dev.leash.personal.desktop.screens

import androidx.compose.runtime.Composable
import dev.leash.personal.core.AppModel
import dev.leash.personal.desktop.ui.PlaceholderScreen

/**
 * A screen `:desktop:renderScreens` draws, on an [AppModel] connected to the demo bridge. [name] names the PNGs
 * (`<name>-<en|zh>-<light|dark>.png`); [prepare] drives the model first (attach a conversation, open a sheet…).
 */
class ScreenSpec(
    val name: String,
    val prepare: suspend (AppModel) -> Unit = {},
    val content: @Composable (AppModel) -> Unit,
)

/** Every rendered screen: add yours with one line. */
val screens: List<ScreenSpec> = listOf(
    ScreenSpec("placeholder") { PlaceholderScreen(it) },
)
