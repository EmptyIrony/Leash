package dev.leash.personal.desktop.app

import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Test

/** `desktop.json` window preferences, including ignoring removed keys from older installs. */
class DesktopPrefsTest {
    @Test fun leftoverAmbientPillKeysAreIgnoredWithoutBreakingOtherPrefs() {
        val dir = Files.createTempDirectory("desktop-prefs")
        try {
            val file = dir.resolve("desktop.json")
            Files.writeString(
                file,
                """{"ambientPillEnabled":"true","ambientPillAlwaysShow":"true","sidebarWidth":"280.0"}""",
            )
            val prefs = DesktopPrefs(file)
            assertEquals(280.0, prefs.double(DesktopPrefs.SIDEBAR_WIDTH)!!, 0.001)
            prefs.set(DesktopPrefs.SIDEBAR_WIDTH, 250.0)
            assertEquals(250.0, DesktopPrefs(file).double(DesktopPrefs.SIDEBAR_WIDTH)!!, 0.001)
        } finally {
            dir.toFile().deleteRecursively()
        }
    }
}
