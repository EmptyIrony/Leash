package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.Settings
import dev.leash.personal.core.protocol.AgentState
import dev.leash.personal.core.protocol.AgentSummary
import dev.leash.personal.core.protocol.BridgeHost
import dev.leash.personal.core.protocol.BridgeInfo
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import dev.leash.personal.core.protocol.WorkspacePeerSummary
import dev.leash.personal.core.protocol.WorkspaceSkillInfo
import dev.leash.personal.core.protocol.WorkspacesPush
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.PointerScene
import dev.leash.personal.desktop.projects.DesktopNewProjectSheet
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.desktop.workspace.DesktopLocalWorkspaceConfig
import java.io.File
import java.net.InetAddress
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * Draws [DesktopNewSessionSheet] and [DesktopNewProjectSheet] across local vs remote bridge configurations:
 * same computer alone (case 2), same computer with other peers (case 3), containerized Claude Code (case 4),
 * remote bridge (case 5), and dynamic bridge recognition / switching without row flicker (case 6).
 */
class DesktopNewSessionWorkspaceLocationTest {
    @get:Rule val temp = TemporaryFolder()

    private val localPeerId = "win-this-pc"
    private val otherPeerId = "mac-studio"

    private val hostPlatform: String = System.getProperty("os.name").orEmpty().lowercase().let {
        when {
            it.startsWith("windows") -> "win32"
            it.startsWith("mac") -> "darwin"
            else -> "linux"
        }
    }

    private val hostName: String =
        System.getenv("COMPUTERNAME")?.takeIf { it.isNotBlank() }
            ?: runCatching { InetAddress.getLocalHost().hostName }.getOrNull()?.takeIf { it.isNotBlank() }
            ?: "test-host"

    private val hostHome: String = System.getProperty("user.home").orEmpty()

    private fun thisPcPeer(online: Boolean = true) = WorkspacePeerSummary(
        peerId = localPeerId,
        name = hostName,
        platform = DesktopLocalWorkspaceConfig.detectPlatform(),
        home = hostHome,
        roots = listOf(File(hostHome, "local-repo").path),
        mcpServers = listOf(WorkspaceMcpServerInfo("git", "git", "stdio", 3)),
        skills = listOf(WorkspaceSkillInfo("build", "build", "", "claude")),
        online = online,
    )

    private fun otherPcPeer(online: Boolean = true) = WorkspacePeerSummary(
        peerId = otherPeerId,
        name = "Studio Mac",
        platform = WorkspacePeerPlatform.Macos,
        home = "/Users/studio",
        roots = listOf("/Users/studio/app"),
        mcpServers = listOf(WorkspaceMcpServerInfo("xcode", "xcode", "stdio", 2)),
        skills = listOf(WorkspaceSkillInfo("ios", "ios", "", "claude")),
        online = online,
    )

    private fun agent(id: String, label: String, home: String = hostHome) = AgentSummary(
        id = id,
        label = label,
        state = AgentState.Ready,
        name = label,
        imageInput = true,
        home = home,
        steering = true,
        turbo = false,
        btw = false,
        phoneUse = false,
        fork = false,
        canUpdate = false,
        quota = null,
    )

    private class ScriptedBridge(
        scope: CoroutineScope,
        var readyInfo: BridgeInfo?,
        private val demo: DemoBridge = DemoBridge(scope),
    ) : BridgeLink by demo {
        data class Call(val method: String, val params: JsonObject)

        val calls = mutableListOf<Call>()
        private var deliver: ((JsonElement) -> Unit)? = null

        override var onMessage: ((JsonElement) -> Unit)?
            get() = demo.onMessage
            set(value) {
                deliver = value
                demo.onMessage = value?.let { to ->
                    { msg ->
                        if (msg.jsonObject["op"]?.jsonPrimitive?.content == "ready") {
                            readyInfo?.let { info ->
                                to(JsonObject(info.toProtocolJson().jsonObject + ("op" to JsonPrimitive("ready"))))
                            }
                        } else {
                            to(msg)
                        }
                    }
                }
            }

        fun pushReady(info: BridgeInfo) {
            readyInfo = info
            deliver?.invoke(JsonObject(info.toProtocolJson().jsonObject + ("op" to JsonPrimitive("ready"))))
        }

        fun pushWorkspaces(peers: List<WorkspacePeerSummary>) {
            deliver?.invoke(JsonObject(WorkspacesPush(peers).toProtocolJson().jsonObject + ("op" to JsonPrimitive("workspaces"))))
        }

        override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
            val obj = params.jsonObject
            calls += Call(method, obj)
            return when (method) {
                "session/list" -> JsonObject(mapOf("sessions" to kotlinx.serialization.json.JsonArray(emptyList<JsonElement>())))
                "session/new" -> JsonObject(mapOf("sessionId" to JsonPrimitive("created-session-${calls.size}")))
                "projects/create" -> {
                    val created = Project(
                        id = "proj-${calls.size}",
                        name = obj["name"]?.jsonPrimitive?.content ?: "P",
                        tint = ProjectTint.Indigo,
                        agent = obj["agent"]?.jsonPrimitive?.content ?: "agy",
                        cwd = obj["cwd"]?.jsonPrimitive?.content ?: "",
                        coordinator = ProjectCoordinator("coord-1", 1L, false, 0L, "", 0L, 0L, false, emptyList(), null),
                        tasks = emptyList(),
                        counts = ProjectCounts(0, 0, 0, 0),
                        stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
                        context = ProjectContextInfo(0, 0, "", 0L, null),
                        reports = emptyList(),
                        wakes = ProjectWakes(true, 0, 10, false),
                        createdAt = 1L,
                        updatedAt = 1L,
                    )
                    JsonObject(mapOf("project" to created.toProtocolJson()))
                }
                else -> demo.call(method, params, timeoutMs)
            }
        }
    }

    private fun bridgeInfo(
        hostname: String,
        platform: String,
        home: String,
        agents: List<AgentSummary>,
        peers: List<WorkspacePeerSummary>,
    ) = BridgeInfo(
        bridge = BridgeHost(
            version = "1.0.0",
            protocolVersion = 1,
            hostname = hostname,
            home = home,
            platform = platform,
            multiAgent = true,
            team = false,
            usage = false,
            boot = "boot-1",
        ),
        agents = agents,
        running = emptyList(),
        workspaces = peers,
        desk = false,
    )

    @OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
    private class SheetHarness(
        val bridge: ScriptedBridge,
        val shell: DesktopShell,
        content: @androidx.compose.runtime.Composable () -> Unit,
    ) : PointerScene() {
        override val scene = ImageComposeScene(900, 820, Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(dark = false) {
                CompositionLocalProvider(LocalDesktopShell provides shell) {
                    content()
                }
            }
        }

        fun nodes(): List<SemanticsNode> {
            fun walk(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::walk)
            return scene.semanticsOwners.flatMap { walk(it.unmergedRootSemanticsNode) }
        }

        fun allTexts(): List<String> = nodes().flatMap { n ->
            n.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } +
                n.config.getOrNull(SemanticsProperties.EditableText)?.text.let(::listOfNotNull)
        }

        fun showsText(exact: String): Boolean = exact in allTexts()

        suspend fun clickText(exact: String) {
            val target = nodes()
                .filter { n -> n.config.getOrNull(SemanticsProperties.Text)?.any { it.text == exact } == true }
                .map { it.boundsInWindow.center }
                .last()
            click(target)
            frames(20)
        }

        suspend fun setFirstEditableText(text: String) {
            val field = nodes().first { SemanticsActions.SetText in it.config }
            field.config[SemanticsActions.SetText].action!!.invoke(AnnotatedString(text))
            frames(12)
        }

        suspend fun until(what: String, done: () -> Boolean) {
            repeat(300) {
                if (done()) return
                frames(2)
                delay(10)
            }
            throw AssertionError("timed out waiting for $what; texts=${allTexts()}")
        }
    }

    private fun runSheet(
        info: BridgeInfo?,
        content: @androidx.compose.runtime.Composable () -> Unit,
        block: suspend SheetHarness.() -> Unit,
    ) = runBlocking(Dispatchers.Swing) {
        val prevLocale = Locale.getDefault()
        Locale.setDefault(Locale.US)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val configFile = File(temp.newFolder(), "desktop-workspace.json")
        DesktopLocalWorkspaceConfig.save(
            DesktopLocalWorkspaceConfig(
                enabled = true,
                peerId = localPeerId,
                name = hostName,
                allowedRoots = listOf(File(hostHome, "local-repo").path),
            ),
            configFile,
        )
        val bridge = ScriptedBridge(scope, info)
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), realLink = bridge, demoLink = { bridge })
        val shell = DesktopShell(model, scope, coldIgnition = false, workspaceConfig = configFile)
        model.start()
        if (info != null) {
            withTimeout(10_000) { model.state.first { it.isConnected && it.agents.isNotEmpty() } }
        } else {
            withTimeout(10_000) { model.state.first { it.connection == LinkState.Connected } }
        }
        val harness = SheetHarness(bridge, shell, content)
        try {
            harness.frames(30)
            harness.block()
        } finally {
            harness.scene.close()
            scope.cancel()
            Locale.setDefault(prevLocale)
        }
    }

    // ---- Condition 2: same computer, no other computer ----

    @Test fun newSessionHidesLocationRowWhenBridgeIsThisComputerAlone() {
        val info = bridgeInfo(
            hostname = hostName,
            platform = hostPlatform,
            home = hostHome,
            agents = listOf(agent("agy", "Antigravity", hostHome)),
            peers = listOf(thisPcPeer()),
        )
        runSheet(info, content = { DesktopNewSessionSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertFalse("Location label must be hidden", showsText("Location"))
            assertFalse("This Computer pill must be hidden", showsText("This Computer"))
            assertFalse("Cloud pill must be hidden", showsText("Cloud"))
            assertFalse("Local MCP Configure link must be hidden", showsText("Configure…"))
            clickText("Start Conversation")
            until("session/new call") { bridge.calls.any { it.method == "session/new" } }
            val call = bridge.calls.last { it.method == "session/new" }
            assertTrue("workspace must be absent/null", call.params["workspace"] == null || call.params["workspace"] == JsonNull)
        }
    }

    @Test fun newProjectHidesLocationRowWhenBridgeIsThisComputerAlone() {
        val info = bridgeInfo(
            hostname = hostName,
            platform = hostPlatform,
            home = hostHome,
            agents = listOf(agent("agy", "Antigravity", hostHome)),
            peers = listOf(thisPcPeer()),
        )
        runSheet(info, content = { DesktopNewProjectSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertFalse("Location label must be hidden", showsText("Location"))
            assertFalse("This Computer pill must be hidden", showsText("This Computer"))
            assertFalse("Cloud pill must be hidden", showsText("Cloud"))
            assertFalse("Local Choose Folder button must be hidden", showsText("Choose Folder"))
            setFirstEditableText("NativeProject")
            clickText("Create")
            until("projects/create call") { bridge.calls.any { it.method == "projects/create" } }
            val call = bridge.calls.last { it.method == "projects/create" }
            assertTrue("workspace must be absent/null", call.params["workspace"] == null || call.params["workspace"] == JsonNull)
        }
    }

    // ---- Condition 3: same computer, other computer connected ----

    @Test fun newSessionShowsOtherPeerAndThisComputerBridgePillWhenOtherPeerConnected() {
        val info = bridgeInfo(
            hostname = hostName,
            platform = hostPlatform,
            home = hostHome,
            agents = listOf(agent("agy", "Antigravity", hostHome)),
            peers = listOf(thisPcPeer(), otherPcPeer()),
        )
        runSheet(info, content = { DesktopNewSessionSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertTrue("Location label stays", showsText("Location"))
            assertTrue("Other computer pill stays", showsText("Studio Mac"))
            assertTrue("Bridge pill is titled This Computer", showsText("This Computer"))
            assertFalse("Cloud title is replaced by This Computer", showsText("Cloud"))
            assertFalse("Local peer is not selected (no Configure…)", showsText("Configure…"))
            clickText("Start Conversation")
            until("session/new call") { bridge.calls.any { it.method == "session/new" } }
            val call = bridge.calls.last { it.method == "session/new" }
            assertTrue("default choice runs natively on bridge", call.params["workspace"] == null || call.params["workspace"] == JsonNull)
        }
    }

    @Test fun newProjectShowsOtherPeerAndThisComputerBridgePillWhenOtherPeerConnected() {
        val info = bridgeInfo(
            hostname = hostName,
            platform = hostPlatform,
            home = hostHome,
            agents = listOf(agent("agy", "Antigravity", hostHome)),
            peers = listOf(thisPcPeer(), otherPcPeer()),
        )
        runSheet(info, content = { DesktopNewProjectSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertTrue("Location label stays", showsText("Location"))
            assertTrue("Other computer pill stays", showsText("Studio Mac"))
            assertTrue("Bridge pill is titled This Computer", showsText("This Computer"))
            assertFalse("Cloud title is replaced by This Computer", showsText("Cloud"))
            assertFalse("Local Choose Folder button hidden when bridge is selected", showsText("Choose Folder"))
            setFirstEditableText("BridgeProj")
            clickText("Create")
            until("projects/create call") { bridge.calls.any { it.method == "projects/create" } }
            val call = bridge.calls.last { it.method == "projects/create" }
            assertTrue("default choice runs natively on bridge", call.params["workspace"] == null || call.params["workspace"] == JsonNull)
        }
    }

    // ---- Condition 4: containerized Claude Code keeps the choice; unknown-home Claude does not ----

    @Test fun newSessionKeepsLocationChoiceForContainerizedClaudeCodeOnSameComputer() {
        val info = bridgeInfo(
            hostname = hostName,
            platform = hostPlatform,
            home = hostHome,
            agents = listOf(
                agent("claude", "Claude Code", "/config"),
                agent("agy", "Antigravity", hostHome),
            ),
            peers = listOf(thisPcPeer()),
        )
        runSheet(info, content = { DesktopNewSessionSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            // default lastNewAgent is "agy" -> native on same computer -> hidden
            assertFalse("native agy hides Location", showsText("Location"))
            // switch to containerized Claude Code -> choice appears
            clickText("Claude Code")
            assertTrue("containerized Claude shows Location", showsText("Location"))
            assertTrue("containerized Claude shows This Computer", showsText("This Computer"))
            assertTrue("containerized Claude shows Cloud", showsText("Cloud"))
            // pick This Computer, then switch back to native agy -> drops back to null and hides row
            clickText("This Computer")
            assertTrue("local peer selected shows Configure…", showsText("Configure…"))
            clickText("Antigravity")
            assertFalse("switching back to native hides Location", showsText("Location"))
            clickText("Start Conversation")
            until("session/new call") { bridge.calls.any { it.method == "session/new" } }
            val call = bridge.calls.last { it.method == "session/new" }
            assertTrue("dropped local peer falls to null", call.params["workspace"] == null || call.params["workspace"] == JsonNull)
        }
    }

    @Test fun newProjectKeepsLocationChoiceForContainerizedClaudeCodeOnSameComputer() {
        val info = bridgeInfo(
            hostname = hostName,
            platform = hostPlatform,
            home = hostHome,
            agents = listOf(agent("claude", "Claude Code", "/config")),
            peers = listOf(thisPcPeer()),
        )
        runSheet(info, content = { DesktopNewProjectSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertTrue("containerized Claude shows Location", showsText("Location"))
            assertTrue("containerized Claude shows This Computer", showsText("This Computer"))
            assertTrue("containerized Claude shows Cloud", showsText("Cloud"))
            assertTrue("local peer preselected shows Choose Folder", showsText("Choose Folder"))
        }
    }

    @Test fun newSessionDoesNotTreatUnknownHomeClaudeAsContainerized() {
        val info = bridgeInfo(
            hostname = hostName,
            platform = hostPlatform,
            home = hostHome,
            agents = listOf(agent("claude", "Claude Code", "")),
            peers = listOf(thisPcPeer()),
        )
        runSheet(info, content = { DesktopNewSessionSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertFalse("unknown-home Claude must not use fallback to show Location", showsText("Location"))
            assertFalse(showsText("Cloud"))
        }
    }

    // ---- Condition 5: remote bridge keeps existing UI unchanged ----

    @Test fun newSessionKeepsLocationRowUnchangedForRemoteBridge() {
        val info = bridgeInfo(
            hostname = "mac-mini.local",
            platform = "darwin",
            home = "/Users/mac",
            agents = listOf(agent("agy", "Antigravity", "/Users/mac")),
            peers = listOf(thisPcPeer()),
        )
        runSheet(info, content = { DesktopNewSessionSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertTrue("remote bridge shows Location", showsText("Location"))
            assertTrue("remote bridge shows This Computer", showsText("This Computer"))
            assertTrue("remote bridge shows Cloud", showsText("Cloud"))
            assertTrue("remote bridge preselects local peer", showsText("Configure…"))
            clickText("Start Conversation")
            until("session/new call") { bridge.calls.any { it.method == "session/new" } }
            val call = bridge.calls.last { it.method == "session/new" }
            assertEquals(localPeerId, call.params["workspace"]?.jsonObject?.get("peerId")?.jsonPrimitive?.content)
        }
    }

    @Test fun newProjectKeepsLocationRowUnchangedForRemoteBridge() {
        val info = bridgeInfo(
            hostname = "mac-mini.local",
            platform = "darwin",
            home = "/Users/mac",
            agents = listOf(agent("agy", "Antigravity", "/Users/mac")),
            peers = listOf(thisPcPeer()),
        )
        runSheet(info, content = { DesktopNewProjectSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertTrue("remote bridge shows Location", showsText("Location"))
            assertTrue("remote bridge shows This Computer", showsText("This Computer"))
            assertTrue("remote bridge shows Cloud", showsText("Cloud"))
            assertTrue("remote bridge preselects local peer", showsText("Choose Folder"))
            setFirstEditableText("RemoteProj")
            clickText("Create")
            until("projects/create call") { bridge.calls.any { it.method == "projects/create" } }
            val call = bridge.calls.last { it.method == "projects/create" }
            assertEquals(localPeerId, call.params["workspace"]?.jsonObject?.get("peerId")?.jsonPrimitive?.content)
        }
    }

    // ---- Condition 6: late recognition, bridge switch, no flicker ----

    @Test fun newSessionDropsPreselectedLocalPeerWhenBridgeRecognisedAsThisComputerAfterOpen() {
        val remote = bridgeInfo(
            hostname = "mac-mini.local",
            platform = "darwin",
            home = "/Users/mac",
            agents = listOf(agent("agy", "Antigravity", "/Users/mac")),
            peers = listOf(thisPcPeer()),
        )
        runSheet(remote, content = { DesktopNewSessionSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertTrue("starts on remote bridge with local peer preselected", showsText("Configure…"))
            // Bridge now reports it is this computer
            bridge.pushReady(
                bridgeInfo(
                    hostname = hostName,
                    platform = hostPlatform,
                    home = hostHome,
                    agents = listOf(agent("agy", "Antigravity", hostHome)),
                    peers = listOf(thisPcPeer()),
                ),
            )
            frames(20)
            assertFalse("Location disappears once recognised as this computer", showsText("Location"))
            assertFalse("Local peer selection cleared", showsText("Configure…"))
            clickText("Start Conversation")
            until("session/new call") { bridge.calls.any { it.method == "session/new" } }
            val call = bridge.calls.last { it.method == "session/new" }
            assertNull(call.params["workspace"]?.takeIf { it != JsonNull })
        }
    }

    @Test fun newSessionHasNoRowFlickerFromUnknownToKnownSameComputerBridge() {
        // Start connected without ready yet (bridge identity unknown)
        runSheet(info = null, content = { DesktopNewSessionSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertFalse("unknown bridge does not show Location", showsText("Location"))
            bridge.pushReady(
                bridgeInfo(
                    hostname = hostName,
                    platform = hostPlatform,
                    home = hostHome,
                    agents = listOf(agent("agy", "Antigravity", hostHome)),
                    peers = listOf(thisPcPeer()),
                ),
            )
            // Check every frame after ready arrives: Location must never appear
            repeat(15) {
                frames(1)
                assertFalse("Location must never flicker on frame $it", showsText("Location"))
            }
            bridge.pushWorkspaces(listOf(thisPcPeer()))
            repeat(10) {
                frames(1)
                assertFalse("Location must stay hidden after workspaces push on frame $it", showsText("Location"))
            }
        }
    }

    @Test fun newProjectDropsLocalPeerOnBridgeSwitchWithoutFlicker() {
        val remote = bridgeInfo(
            hostname = "mac-mini.local",
            platform = "darwin",
            home = "/Users/mac",
            agents = listOf(agent("agy", "Antigravity", "/Users/mac")),
            peers = listOf(thisPcPeer()),
        )
        runSheet(remote, content = { DesktopNewProjectSheet(visible = true, onCreated = {}, onDismiss = {}) }) {
            assertTrue("starts on remote bridge with Location and Choose Folder", showsText("Location") && showsText("Choose Folder"))
            // Switch to another bridge: resetLive() clears bridge identity and workspacePeers before new ready arrives
            bridge.readyInfo = null
            shell.model.setConnection("127.0.0.1", 8765, "tok", "Local")
            frames(1)
            until("reconnected before ready") {
                assertFalse("Location must not linger during bridge switch", showsText("Location"))
                shell.model.state.value.isConnected
            }
            bridge.pushReady(
                bridgeInfo(
                    hostname = hostName,
                    platform = hostPlatform,
                    home = hostHome,
                    agents = listOf(agent("agy", "Antigravity", hostHome)),
                    peers = listOf(thisPcPeer()),
                ),
            )
            repeat(10) {
                frames(1)
                assertFalse("Location must stay hidden once local bridge is ready (frame $it)", showsText("Location"))
            }
            assertFalse("Choose Folder stays hidden", showsText("Choose Folder"))
            setFirstEditableText("SwitchedProj")
            clickText("Create")
            until("projects/create call") { bridge.calls.any { it.method == "projects/create" } }
            val call = bridge.calls.last { it.method == "projects/create" }
            assertNull(call.params["workspace"]?.takeIf { it != JsonNull })
        }
    }
}
