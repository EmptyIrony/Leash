package dev.leash.personal.desktop.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.fileSession
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.embed_failed
import dev.leash.personal.desktop.res.embed_open
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.embed.AgentEmbed
import dev.leash.personal.ui.embed.EmbedHost
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.stringResource

/**
 * An agent's widget in a transcript (`<agent-embed>`): there is no web view in the desktop app, so the widget's HTML is
 * fetched through the bridge from the computer that has it, wrapped in the same host page as on the phone, and opened in the
 * default browser.
 */
@Composable
fun DesktopEmbedLink(src: String, modifier: Modifier = Modifier) {
    val model = LocalAppModel.current
    val transcript = LocalTranscript.current
    val dark = Leash.colors.dark
    val scope = rememberCoroutineScope()
    Row(
        modifier.fillMaxWidth().sheetSunken().padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(LeashIcons.embed, null, Modifier.size(16.dp), tint = Leash.colors.accent)
        Text(AgentEmbed.title(src), style = DeskType.of(13f, FontWeight.Medium), color = Leash.colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        LeashButton(
            stringResource(Res.string.embed_open),
            onClick = {
                val m = model ?: return@LeashButton
                scope.launch {
                    val ok = try {
                        val path = AgentEmbed.localPath(src)
                        val (text, truncated, binary) = if (path != null) {
                            m.readFile(path, transcript.agent, m.state.value.fileSession(path, transcript.sessionId))
                        } else {
                            Triple(null, false, true)
                        }
                        if (text == null || truncated || binary) false else DesktopOpener.openUrl(writePage(src, EmbedHost.prepare(text, dark)).toURI().toString())
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        DesktopToasts.show(desktopErrorText(e), LeashIcons.warning, ToastTint.Danger)
                        return@launch
                    }
                    if (!ok) DesktopToasts.show(getString(Res.string.embed_failed), LeashIcons.warning, ToastTint.Danger)
                }
            },
            style = ButtonStyle.Tinted,
            size = ButtonSize.Small,
            icon = LeashIcons.openExternal,
        )
    }
}

/** The page in the temp folder, one file per widget (opening it again replaces it). */
private suspend fun writePage(src: String, html: String): File = withContext(Dispatchers.IO) {
    val dir = File(System.getProperty("java.io.tmpdir"), "leash-embeds").apply { mkdirs() }
    File(dir, "embed-" + Integer.toHexString(src.hashCode()) + ".html").apply { writeText(html) }
}
