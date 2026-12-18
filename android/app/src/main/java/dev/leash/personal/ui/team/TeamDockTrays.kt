package dev.leash.personal.ui.team

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.TextArea
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
internal fun ActionErrorTray(message: String, onDismiss: () -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().teamDockedTray(border = c.danger.copy(alpha = 0.4f)).padding(horizontal = 14.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(LeashIcons.warning, null, Modifier.size(16.dp), tint = c.danger)
        Text(message, style = Leash.type.footnote, color = c.textPrimary, modifier = Modifier.weight(1f))
        Box(Modifier.size(32.dp).pressable(onClick = onDismiss), contentAlignment = Alignment.Center) {
            Icon(LeashIcons.close, TeamStrings.dismiss, Modifier.size(13.dp), tint = c.textSecondary)
        }
    }
}

@Composable
internal fun MergedBar(onReopen: () -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp).glass(LeashShapes.composer, blur = true).padding(start = 16.dp, end = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(LeashIcons.doneFilled, null, Modifier.size(18.dp), tint = c.success)
        Text(TeamStrings.markedAsDone, style = Leash.type.subheadline.medium(), color = c.textPrimary, modifier = Modifier.weight(1f))
        LeashButton(TeamStrings.reopen, onReopen, size = ButtonSize.Small)
    }
}

@Composable
internal fun HandOverTray(
    thread: TeamThread,
    board: TeamBoard,
    target: TeamMember,
    composer: TeamComposerState,
    isConnected: Boolean,
    isSample: Boolean,
    targetMenuOpen: Boolean,
    onTargetMenuChange: (Boolean) -> Unit,
    optionLabel: (TeamMember) -> String,
    onBrowseFolder: () -> Unit,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    Column(
        Modifier.fillMaxWidth().teamDockedTray(tint = c.accent.copy(alpha = 0.08f), border = c.accent.copy(alpha = 0.35f)).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            thread.holder?.let { holder ->
                AgentIcon(holder, size = 16.dp)
                Text(board.name(holder), style = Leash.type.subheadline.medium(), color = c.textPrimary, maxLines = 1)
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(13.dp), tint = c.accent)
            }
            Box {
                Row(
                    Modifier
                        .pressable { onTargetMenuChange(true) }
                        .clip(LeashShapes.capsule)
                        .background(c.accent.copy(alpha = 0.14f))
                        .heightIn(min = 32.dp)
                        .padding(horizontal = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    AgentIcon(target.id, size = 15.dp)
                    Text(target.name, style = Leash.type.subheadline.semibold(), color = c.textPrimary, maxLines = 1)
                    Icon(LeashIcons.chevronDown, null, Modifier.size(13.dp), tint = c.textPrimary)
                }
                LeashMenu(targetMenuOpen, { onTargetMenuChange(false) }) {
                    board.members.filter { it.id != thread.holder }.forEach { m ->
                        LeashMenuItem(optionLabel(m), { onTargetMenuChange(false); haptics.touch(Haptic.Selection); composer.switchTarget(m) })
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            Box(Modifier.size(32.dp).pressable { composer.cancelHandOver() }, contentAlignment = Alignment.Center) {
                Icon(LeashIcons.close, TeamStrings.cancelHandOver, Modifier.size(15.dp), tint = c.textSecondary)
            }
        }
        val explain = thread.holder?.let { TeamStrings.handOverExplain(board.name(it), target.name) } ?: TeamStrings.assignExplain(target.name)
        Text(explain, style = Leash.type.footnote, color = c.textSecondary)

        if (composer.handOverNeedsFolder) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextArea(
                        value = composer.handOverFolder,
                        onValueChange = { composer.handOverFolder = it },
                        placeholder = TeamStrings.folderOnComputer(target.name),
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                    )
                    LeashButton(TeamStrings.browse, onBrowseFolder, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = isConnected && !isSample)
                }
                Text(TeamStrings.remoteFolderHint(target.name), style = Leash.type.caption, color = c.textSecondary)
            }
        }
        composer.handOverError?.let { TeamFormError(it) }
    }
}

internal suspend fun jpegToPng(bytes: ByteArray): ByteArray? = withContext(Dispatchers.Default) {
    runCatching {
        val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return@runCatching null
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
        out.toByteArray()
    }.getOrNull()
}
