package dev.leash.personal.ui

import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.chat.AttachmentMapper.HostContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Mac's AttachmentMappingTests, plus the same rules on Windows paths. */
class AttachmentMapperTest {
    private fun ccMac(bridgeHostname: String? = "dev-mac.local", bridgePlatform: String? = "darwin", agentHome: String? = "/config") = HostContext(
        localHome = "/Users/tester", localHostname = "dev-mac", localPlatform = "darwin",
        bridgeHome = "/Users/tester", bridgeHostname = bridgeHostname, bridgePlatform = bridgePlatform,
        agentId = "claude", agentHome = agentHome,
    )

    private fun nativeMac(agentHome: String? = "/Users/tester", bridgeHostname: String? = "dev-mac") = HostContext(
        localHome = "/Users/tester", localHostname = "dev-mac", localPlatform = "darwin",
        bridgeHome = "/Users/tester", bridgeHostname = bridgeHostname, bridgePlatform = "darwin",
        agentId = "agy", agentHome = agentHome,
    )

    private fun nativeWin(agentHome: String? = "C:\\Users\\Tester", bridgeHostname: String? = "DESKTOP-1", bridgePlatform: String? = "win32") = HostContext(
        localHome = "C:\\Users\\tester", localHostname = "desktop-1", localPlatform = "win32",
        bridgeHome = "C:\\Users\\tester", bridgeHostname = bridgeHostname, bridgePlatform = bridgePlatform,
        agentId = "agy", agentHome = agentHome,
    )

    @Test fun downloadsAndWorkspaceMapForContainerizedClaude() {
        val ctx = ccMac()
        val folder = AttachmentMapper.mapToAgentPath("/Users/tester/Downloads/Village_man/", true, ctx)!!
        assertEquals("/config/Downloads/Village_man", folder.agentPath)
        assertEquals("Village_man", folder.name)
        assertTrue(folder.isDirectoryHint)
        assertEquals("/config/workspace/Leash/README.md", AttachmentMapper.mapToAgentPath("/Users/tester/workspace/Leash/README.md", false, ctx)!!.agentPath)
        val root = AttachmentMapper.mapToAgentPath("/Users/tester/Downloads", false, ctx)!!
        assertEquals("/config/Downloads", root.agentPath)
        assertTrue(root.isDirectoryHint)
    }

    @Test fun mountPrefixDoesNotMatchSiblings() {
        val ctx = ccMac()
        assertNull(AttachmentMapper.mapToAgentPath("/Users/tester/Downloads2/a.txt", false, ctx))
        assertNull(AttachmentMapper.mapToAgentPath("/Users/tester/workspace_old/b.txt", false, ctx))
        assertNull(AttachmentMapper.mapToAgentPath("/tmp/outside.txt", false, ctx))
    }

    @Test fun nativeAgentMapsAnyLocalPath() {
        assertEquals("/Users/tester/Desktop/notes.md", AttachmentMapper.mapToAgentPath("/Users/tester/Desktop/notes.md", false, nativeMac())!!.agentPath)
        // before ready nothing is known: still local
        val preReady = nativeMac().copy(bridgeHome = null, bridgeHostname = null, bridgePlatform = null, agentHome = null)
        assertEquals("/Users/tester/Downloads/x", AttachmentMapper.mapToAgentPath("/Users/tester/Downloads/x", true, preReady)!!.agentPath)
        // an SSH agent's home is another filesystem
        assertNull(AttachmentMapper.mapToAgentPath("/Users/tester/a.txt", false, nativeMac(agentHome = "/home/ubuntu")))
    }

    @Test fun remoteBridgeNeverMaps() {
        assertFalse(AttachmentMapper.isLocalBridge(ccMac(bridgeHostname = "build-box")))
        assertFalse(AttachmentMapper.isLocalBridge(ccMac(bridgePlatform = "linux")))
        assertNull(AttachmentMapper.mapToAgentPath("/Users/tester/Downloads/a", false, ccMac(bridgePlatform = "linux")))
        assertFalse(AttachmentMapper.isLocalBridge(nativeWin(bridgeHostname = "other-pc")))
        assertTrue(AttachmentMapper.isLocalBridge(nativeWin()))
    }

    @Test fun windowsPathsCompareWithoutCaseAndKeepTheirSeparators() {
        val m = AttachmentMapper.mapToAgentPath("C:\\Users\\tester\\Documents\\spec (1).pdf", false, nativeWin())!!
        assertEquals("C:\\Users\\tester\\Documents\\spec (1).pdf", m.agentPath)
        assertEquals("spec (1).pdf", m.name)
        assertEquals("file:///C:/Users/tester/Documents/spec%20%281%29.pdf", AttachmentMapper.fileUri(m.agentPath, "win32"))
        // a WSL or SSH agent on this PC has a POSIX home: upload
        assertNull(AttachmentMapper.mapToAgentPath("C:\\Users\\tester\\a.txt", false, nativeWin(agentHome = "/home/me")))
        assertNull(AttachmentMapper.mapToAgentPath("relative\\a.txt", false, nativeWin()))
    }

    @Test fun containerizedClaudeOnWindowsMapsItsMounts() {
        val ctx = nativeWin().copy(agentId = "claude", agentHome = "/config")
        assertEquals("/config/workspace/Leash/README.md", AttachmentMapper.mapToAgentPath("c:\\users\\tester\\workspace\\Leash\\README.md", false, ctx)!!.agentPath)
        assertNull(AttachmentMapper.mapToAgentPath("C:\\Users\\tester\\Desktop\\a.txt", false, ctx))
    }

    @Test fun fileUrisMatchTheBridge() {
        assertEquals("file:///config/Downloads/a%20b%23c%3F.txt", AttachmentMapper.fileUri("/config/Downloads/a b#c?.txt", "linux"))
        assertEquals("file:///Users/me/x%25y", AttachmentMapper.fileUri("/Users/me/x%y/", "darwin"))
    }

    @Test fun resourceLinksNameTheMappedPath() {
        val m = AttachmentMapper.mapToAgentPath("/Users/tester/Downloads/Village_man", true, ccMac())!!
        val link = AttachmentMapper.resourceLink(m, null, null, "darwin")
        assertEquals("resource_link", link["type"])
        assertEquals("file:///config/Downloads/Village_man", link["uri"])
        assertEquals("Village_man", link["name"])
    }

    @Test fun folderLabels() {
        assertEquals("~/Downloads", AttachmentMapper.compactFolderLabel("/Users/tester/Downloads/Village_man", "/Users/tester", "darwin"))
        assertEquals("/config/Downloads", AttachmentMapper.compactFolderLabel("/config/Downloads/Village_man", "/Users/tester", "darwin"))
        assertEquals("~\\Desktop", AttachmentMapper.compactFolderLabel("C:\\Users\\Tester\\Desktop\\a.txt", "C:\\Users\\tester", "win32"))
    }
}
