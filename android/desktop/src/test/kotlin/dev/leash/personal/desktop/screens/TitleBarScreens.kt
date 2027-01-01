package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.app.TitleBar
import dev.leash.personal.desktop.app.WindowButton
import dev.leash.personal.desktop.app.WindowButtons
import dev.leash.personal.desktop.ui.Desk

/**
 * The window's buttons at 100, 125, 150 and 200 %, a row each: at rest, then each under the pointer and held down, maximized
 * from the third on.
 */
@Composable
fun WindowButtonStates() {
    val states = listOf<Pair<WindowButton?, Boolean>>(null to false) + WindowButton.entries.flatMap { listOf(it to false, it to true) }
    Column(Modifier.fillMaxSize().background(Desk.colors.canvas).padding(20.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
        for (scale in listOf(1f, 1.25f, 1.5f, 2f)) CompositionLocalProvider(LocalDensity provides Density(scale)) {
            for (row in states.chunked((1060 / (scale * 150)).toInt())) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEach { (button, held) ->
                    WindowButtons(
                        remember {
                            TitleBar().apply {
                                fused = true
                                maximized = button == WindowButton.Maximize || button == WindowButton.Close
                                hovered = button
                                pressed = button.takeIf { held }
                            }
                        },
                    )
                }
            }
        }
    }
}
