package dev.leash.personal.desktop.app

import java.io.IOException
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json

/**
 * The desktop's own window preferences (ios UserDefaults keys of the Mac app): inspector placement, split ratio, text zoom,
 * sidebar width, window bounds. Not in the shared Settings: no other app has them. One small JSON file of strings beside
 * settings.json, or nothing on disk ([file] null: `--demo`, screenshots, tests).
 */
class DesktopPrefs(private val file: Path?) {
    private val values: MutableMap<String, String> = load()

    fun string(key: String): String? = values[key]
    fun int(key: String): Int? = values[key]?.toIntOrNull()
    fun double(key: String): Double? = values[key]?.toDoubleOrNull()

    fun set(key: String, value: Any?) {
        val v = value?.toString()
        if (values[key] == v) return
        if (v == null) values.remove(key) else values[key] = v
        save()
    }

    private fun load(): MutableMap<String, String> {
        val f = file ?: return mutableMapOf()
        return try {
            json.decodeFromString(serializer, Files.readString(f)).toMutableMap()
        } catch (e: NoSuchFileException) {
            mutableMapOf()
        } catch (e: IOException) {
            System.err.println("Leash: cannot read $f: ${e.message}")
            mutableMapOf()
        } catch (e: IllegalArgumentException) {
            System.err.println("Leash: $f is not valid, starting fresh: ${e.message}")
            mutableMapOf()
        }
    }

    private fun save() {
        val f = file ?: return
        try {
            f.parent?.let { Files.createDirectories(it) }
            val tmp = f.resolveSibling(f.fileName.toString() + ".tmp")
            Files.writeString(tmp, json.encodeToString(serializer, values.toSortedMap()))
            Files.move(tmp, f, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } catch (e: IOException) {
            System.err.println("Leash: cannot write $f: ${e.message}")
        }
    }

    companion object {
        private val json = Json { prettyPrint = true }
        private val serializer = MapSerializer(String.serializer(), String.serializer())

        /** desktop.json beside [settingsFile]. */
        fun beside(settingsFile: Path): Path = settingsFile.resolveSibling("desktop.json")

        const val INSPECTOR_PLACEMENT = "inspectorPlacement"
        const val BOTTOM_SPLIT_RATIO = "bottomSplitRatio"
        const val TEXT_ZOOM = "textZoomStep"
        const val SIDEBAR_WIDTH = "sidebarWidth"
        const val SIDEBAR_HIDDEN = "sidebarHidden"
        const val PROJECT_PANE_WIDTH = "projectsPaneWidth"
        const val WINDOW_X = "windowX"
        const val WINDOW_Y = "windowY"
        const val WINDOW_W = "windowWidth"
        const val WINDOW_H = "windowHeight"
    }
}
