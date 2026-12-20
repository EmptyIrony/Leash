package dev.leash.personal.desktop.welcome

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.browser_files
import dev.leash.personal.desktop.res.browser_filter
import dev.leash.personal.desktop.res.browser_git
import dev.leash.personal.desktop.res.browser_no_match
import dev.leash.personal.desktop.res.browser_no_subfolders
import dev.leash.personal.desktop.res.browser_parent
import dev.leash.personal.desktop.res.browser_retry
import dev.leash.personal.desktop.res.browser_title
import dev.leash.personal.desktop.res.browser_use
import dev.leash.personal.desktop.res.newsession_cancel
import dev.leash.personal.desktop.res.newsession_clear
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetErrorBanner
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.core.toProblem
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.welcome.FolderPaths
import dev.leash.personal.ui.welcome.PathCrumb
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/**
 * The folder picker for New Conversation, Welcome and Parallel Race (ios MacFolderBrowserSheet): one sheet that walks the
 * agent's computer in place, with the path as clickable breadcrumbs, a parent button (Ctrl+Up), a git badge and a filter.
 * [initialPath] null starts at the agent's default folder; one that can't be read starts there too.
 */
@Composable
fun DesktopFolderBrowserSheet(
    visible: Boolean,
    initialPath: String?,
    agent: String,
    onPick: (String) -> Unit,
    onDismiss: () -> Unit,
    actionTitle: String? = null,
) {
    DesktopSheet(visible, onDismiss, maxWidth = 520.dp) {
        FolderBrowserContent(initialPath, agent, actionTitle ?: stringResource(Res.string.browser_use), onPick = { onPick(it); onDismiss() }, onDismiss)
    }
}

@Composable
private fun FolderBrowserContent(initialPath: String?, agent: String, actionTitle: String, onPick: (String) -> Unit, onDismiss: () -> Unit) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val state by model.state.collectAsState()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    var result by remember { mutableStateOf<BrowseResult?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var loading by remember { mutableStateOf(false) }
    var filter by remember { mutableStateOf("") }
    var showFiles by remember { mutableStateOf(false) }
    var job by remember { mutableStateOf<Job?>(null) }

    // Lists a folder (null: the agent's default). One that can't be read keeps the last listing, with the error over it; when
    // the first one can't be read (a typed path that does not exist) it starts at home.
    fun navigate(path: String?) {
        job?.cancel()
        filter = ""
        showFiles = false
        loading = true
        job = scope.launch {
            try {
                result = model.browse(path, agent)
                error = null
                loading = false
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (result == null && path != null) { navigate(null); return@launch }
                error = problemText(e.toProblem())
                loading = false
            }
        }
    }
    LaunchedEffect(Unit) { navigate(initialPath) }

    Column(
        Modifier.height(500.dp).onPreviewKeyEvent { e ->
            if (e.type == KeyEventType.KeyDown && e.isCtrlPressed && e.key == Key.DirectionUp) {
                result?.parent?.let { navigate(it) }; true
            } else false
        },
    ) {
        SheetHeader(stringResource(Res.string.browser_title), close = onDismiss, accessory = {
            Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                AgentIcon(agent, 12.dp)
                Text(state.agentLabel(agent), style = DeskType.of(12f), color = c.textSecondary, maxLines = 1)
            }
        })
        Column(Modifier.weight(1f).padding(horizontal = 20.dp).padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            CrumbBar(result, FolderPaths.crumbs(result?.path.orEmpty(), state.home(agent)), onNavigate = ::navigate)
            FilterField(filter) { filter = it }
            val err = error
            if (err != null && result != null) SheetErrorBanner(err)
            Box(Modifier.weight(1f).fillMaxWidth().sheetSunken()) {
                val r = result
                when {
                    r != null -> {
                        val dirs = FolderPaths.filter(r.dirs, filter)
                        if (dirs.isEmpty()) {
                            Column(Modifier.fillMaxSize().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
                                Icon(if (filter.isEmpty()) LeashIcons.folder else LeashIcons.search, null, Modifier.size(24.dp), tint = c.textTertiary)
                                Text(stringResource(if (filter.isEmpty()) Res.string.browser_no_subfolders else Res.string.browser_no_match), style = DeskType.of(13f, FontWeight.Medium), color = c.textSecondary)
                                if (filter.isEmpty() && r.files.isNotEmpty()) Text(pluralStringResource(Res.plurals.browser_files, r.files.size, r.files.size), style = DeskType.of(11.5f), color = c.textTertiary)
                            }
                        } else {
                            // a new folder starts at its top
                            val list = remember(r.path) { androidx.compose.foundation.lazy.LazyListState() }
                            LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = androidx.compose.foundation.layout.PaddingValues(4.dp), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                items(dirs, key = { it }) { d -> FolderRow(d) { navigate(FolderPaths.join(r.path, d)) } }
                                if (filter.isEmpty() && r.files.isNotEmpty()) item("files") { FilesSummary(r.files, showFiles) { showFiles = !showFiles } }
                            }
                        }
                    }
                    err != null -> Column(Modifier.fillMaxSize().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically)) {
                        Icon(LeashIcons.warning, null, Modifier.size(24.dp), tint = c.attention)
                        Text(err, style = DeskType.of(12f), color = c.textSecondary, maxLines = 3, overflow = TextOverflow.Ellipsis)
                        AccentLinkButton(stringResource(Res.string.browser_retry), null) { navigate(initialPath) }
                    }
                    else -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Spinner(size = 16.dp) }
                }
                // another folder is on its way: the current one stays until it lands
                androidx.compose.animation.AnimatedVisibility(loading && result != null, Modifier.align(Alignment.TopEnd).padding(8.dp)) { Spinner(size = 12.dp) }
            }
        }
        SheetFooter(leading = {
            Text(
                result?.let { state.shortPath(it.path, agent) }.orEmpty(),
                style = DeskType.of(12f), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.StartEllipsis,
                modifier = Modifier.weight(1f, fill = false),
            )
        }) {
            LeashButton(stringResource(Res.string.newsession_cancel), onDismiss, style = ButtonStyle.Tinted, size = ButtonSize.Small)
            LeashButton(actionTitle, { result?.let { onPick(it.path) } }, size = ButtonSize.Small, enabled = result != null)
        }
    }
}

@Composable
private fun CrumbBar(result: BrowseResult?, crumbs: List<PathCrumb>, onNavigate: (String) -> Unit) {
    val c = Leash.colors
    val parent = result?.parent
    val scroll = rememberScrollState()
    LaunchedEffect(result?.path) { scroll.scrollTo(scroll.maxValue) }
    Row(Modifier.fillMaxWidth().height(28.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        val label = stringResource(Res.string.browser_parent)
        DeskTooltip(label) {
            Box(
                Modifier.size(26.dp).pressable(parent != null, onClickLabel = label) { parent?.let(onNavigate) }.sheetSunken(7.dp),
                contentAlignment = Alignment.Center,
            ) {
                Icon(LeashIcons.chevronRight, label, Modifier.size(13.dp).rotate(-90f), tint = if (parent == null) c.textTertiary else c.textSecondary)
            }
        }
        Row(Modifier.weight(1f).horizontalScroll(scroll), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(1.dp)) {
            crumbs.forEachIndexed { i, crumb ->
                if (i > 0) Icon(LeashIcons.chevronRight, null, Modifier.size(10.dp), tint = c.textTertiary)
                val last = i == crumbs.lastIndex
                Text(
                    crumb.title,
                    style = DeskType.of(12.5f, if (last) FontWeight.SemiBold else FontWeight.Normal),
                    color = if (last) c.textPrimary else c.textSecondary,
                    maxLines = 1,
                    modifier = Modifier.pressable(!last, PressScale.Text, onClickLabel = crumb.title) { onNavigate(crumb.path) }
                        .deskHover(cornerRadius = 5.dp).padding(horizontal = 5.dp, vertical = 3.dp),
                )
            }
        }
        if (result?.isGit == true) {
            Row(
                Modifier.background(c.success.copy(alpha = 0.11f), CircleShape).padding(horizontal = 7.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(LeashIcons.diff, null, Modifier.size(11.dp), tint = c.success)
                Text(stringResource(Res.string.browser_git), style = DeskType.of(11f, FontWeight.Medium), color = c.success)
            }
        }
    }
}

@Composable
private fun FilterField(value: String, onChange: (String) -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().height(32.dp).sheetSunken().padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Icon(LeashIcons.search, null, Modifier.size(13.dp), tint = c.textTertiary)
        DeskTextField(value, onChange, stringResource(Res.string.browser_filter))
        if (value.isNotEmpty()) FieldClearButton(stringResource(Res.string.newsession_clear), 12.dp) { onChange("") }
    }
}

/** A subfolder: click to go into it. */
@Composable
private fun FolderRow(name: String, onClick: () -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().pressable(scale = PressScale.Row, onClickLabel = name, onClick = onClick).deskHover().padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Icon(LeashIcons.folder, null, Modifier.size(14.dp), tint = c.accent.copy(alpha = 0.85f))
        Text(name, style = DeskType.of(13f), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, modifier = Modifier.weight(1f))
        Icon(LeashIcons.chevronRight, null, Modifier.size(12.dp), tint = c.textTertiary)
    }
}

/** The folder's files, folded under one quiet line (the first 20 when open). */
@Composable
private fun FilesSummary(files: List<String>, open: Boolean, onToggle: () -> Unit) {
    val c = Leash.colors
    val turn by animateFloatAsState(if (open) 90f else 0f)
    Column {
        Box(Modifier.padding(vertical = 4.dp).fillMaxWidth().height(1.dp).background(c.hairline))
        Row(
            Modifier.fillMaxWidth().pressable(scale = PressScale.Text, onClick = onToggle).padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(LeashIcons.chevronRight, null, Modifier.size(10.dp).rotate(turn), tint = c.textTertiary)
            Text(pluralStringResource(Res.plurals.browser_files, files.size, files.size), style = DeskType.of(11.5f), color = c.textTertiary)
            Spacer(Modifier.width(0.dp).weight(1f))
        }
        if (open) files.take(20).forEach { f ->
            Row(Modifier.padding(horizontal = 10.dp, vertical = 3.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(LeashIcons.file, null, Modifier.size(12.dp), tint = c.textTertiary)
                Text(f, style = DeskType.of(12f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            }
        }
    }
}
