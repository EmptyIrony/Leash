package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.TurnChanges
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.changes_title
import dev.leash.personal.ui.res.done
import org.jetbrains.compose.resources.stringResource

/**
 * A turn's changes (ios ChangesSheet): a sheet over the conversation, so an approval arriving meanwhile still has its tray
 * under it.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChangesSheet(changes: TurnChanges, cwd: String?, onDismiss: () -> Unit, onCommit: (() -> Unit)?, commitEnabled: Boolean) {
    LeashSheet(
        onDismiss = onDismiss, title = stringResource(Res.string.changes_title),
        doneLabel = stringResource(Res.string.done), onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        ChangesList(
            changes, cwd, onCommit, commitEnabled,
            Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp),
        )
    }
}
