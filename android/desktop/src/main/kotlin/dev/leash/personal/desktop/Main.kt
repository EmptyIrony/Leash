package dev.leash.personal.desktop

import androidx.compose.material3.Text
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import dev.leash.personal.ui.leashAppName

fun main() = application {
    Window(onCloseRequest = ::exitApplication, title = "Leash", state = rememberWindowState(size = DpSize(1100.dp, 860.dp))) {
        Text(leashAppName())
    }
}
