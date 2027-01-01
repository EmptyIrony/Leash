package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.staticCompositionLocalOf
import com.sun.jna.Library
import com.sun.jna.Native
import com.sun.jna.Structure
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.desktop.chat.DesktopAttachmentLoader
import dev.leash.personal.ui.welcome.BatteryState
import dev.leash.personal.ui.welcome.CatalogStorage
import dev.leash.personal.ui.welcome.ModelCatalog
import java.awt.Toolkit
import java.awt.datatransfer.DataFlavor
import java.io.File
import java.time.LocalDateTime
import java.util.WeakHashMap

/**
 * What Welcome reads from Windows (the Mac's NSPasteboard, IOKit battery, NSFullUserName and clock): the clipboard for a
 * pasted pairing link, the battery and the user's name for the slogan, and the time. Screenshots provide a fixed one, so
 * they neither read the worker's clipboard nor show its user.
 */
class WelcomeEnvironment(
    val clipboardText: () -> String?,
    val battery: () -> BatteryState?,
    val userName: () -> String?,
    val now: () -> LocalDateTime,
    /** The system's Open dialog; blocks until it closes. */
    val pickFiles: (title: String) -> List<File> = DesktopAttachmentLoader::pickFiles,
) {
    companion object {
        val Windows = WelcomeEnvironment(
            clipboardText = ::readClipboard,
            battery = ::readBattery,
            userName = { System.getProperty("user.name")?.trim()?.substringBefore(' ')?.takeIf { it.isNotEmpty() } },
            now = LocalDateTime::now,
        )

        private fun readClipboard(): String? = runCatching {
            val clip = Toolkit.getDefaultToolkit().systemClipboard
            if (clip.isDataFlavorAvailable(DataFlavor.stringFlavor)) clip.getData(DataFlavor.stringFlavor) as? String else null
        }.getOrNull()

        /** GetSystemPowerStatus: null on a desktop PC without a battery (flag 128) or when Windows does not know (255). */
        private fun readBattery(): BatteryState? = runCatching {
            val s = PowerStatus()
            if (!PowerApi.instance.GetSystemPowerStatus(s)) return@runCatching null
            val flag = s.BatteryFlag.toInt() and 0xFF
            val percent = s.BatteryLifePercent.toInt() and 0xFF
            if (flag == 128 || flag == 255 || percent > 100) null else BatteryState(percent, (s.ACLineStatus.toInt() and 0xFF) == 1)
        }.getOrNull()
    }
}

/** SYSTEM_POWER_STATUS (winbase.h); JNA's platform library does not map it. */
@Suppress("PropertyName")
@Structure.FieldOrder("ACLineStatus", "BatteryFlag", "BatteryLifePercent", "SystemStatusFlag", "BatteryLifeTime", "BatteryFullLifeTime")
class PowerStatus : Structure() {
    @JvmField var ACLineStatus: Byte = 0
    @JvmField var BatteryFlag: Byte = 0
    @JvmField var BatteryLifePercent: Byte = 0
    @JvmField var SystemStatusFlag: Byte = 0
    @JvmField var BatteryLifeTime: Int = 0
    @JvmField var BatteryFullLifeTime: Int = 0
}

@Suppress("FunctionName")
internal interface PowerApi : Library {
    fun GetSystemPowerStatus(status: PowerStatus): Boolean

    companion object {
        val instance: PowerApi by lazy { Native.load("kernel32", PowerApi::class.java) }
    }
}

val LocalWelcomeEnvironment = staticCompositionLocalOf { WelcomeEnvironment.Windows }

/** desktop.json keeps the catalog's two JSON values (the Mac: UserDefaults). */
private class PrefsCatalogStorage(private val prefs: DesktopPrefs) : CatalogStorage {
    override fun read(key: String): String? = prefs.string(key)
    override fun write(key: String, value: String) = prefs.set(key, value)
}

private val catalogs = WeakHashMap<DesktopPrefs, ModelCatalog>()

/** The one model catalog of the window's preferences. */
fun modelCatalog(prefs: DesktopPrefs): ModelCatalog = synchronized(catalogs) { catalogs.getOrPut(prefs) { ModelCatalog(PrefsCatalogStorage(prefs)) } }
