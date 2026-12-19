package dev.leash.personal.desktop.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.stub_not_built
import dev.leash.personal.ui.design.Leash
import org.jetbrains.compose.resources.stringResource

/** A workspace area another screen agent fills in: its title in the toolbar and a quiet note in the middle. */
@Composable
fun StubPane(title: String, subtitle: String? = null) {
    DesktopToolbarItems(title = title, subtitle = subtitle)
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = DeskType.title3, color = Leash.colors.textSecondary)
            Text(stringResource(Res.string.stub_not_built), style = DeskType.meta, color = Leash.colors.textTertiary)
        }
    }
}

/** A sheet another screen agent fills in: the chrome with its title and the same note. */
@Composable
fun StubSheet(visible: Boolean, title: String, onDismiss: () -> Unit) {
    DesktopSheet(visible, onDismiss, maxWidth = 520.dp) {
        SheetHeader(title, close = onDismiss)
        Text(stringResource(Res.string.stub_not_built), style = DeskType.meta, color = Leash.colors.textTertiary, modifier = Modifier.padding(20.dp))
    }
}
