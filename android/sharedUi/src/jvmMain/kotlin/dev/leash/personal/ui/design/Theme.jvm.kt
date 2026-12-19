package dev.leash.personal.ui.design

import androidx.compose.runtime.Composable

private val desktopDisplay = SystemDisplay(reduceMotion = false, powerSave = false)

@Composable
internal actual fun systemDisplay(): SystemDisplay = desktopDisplay

@Composable
internal actual fun SystemBarsEffect(dark: Boolean) {}
