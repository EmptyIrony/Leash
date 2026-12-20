package dev.leash.personal.desktop.ambient

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.leash.personal.core.AppState
import dev.leash.personal.desktop.app.DesktopPrefs

/** The floating status pill's mode (ios MacAmbientPillController): pinned on screen, or shown only while agents work. */
interface AmbientPill {
    val alwaysShow: Boolean

    /** Flips pinned / auto; true when it is now pinned. */
    fun togglePinned(): Boolean
}

/**
 * The floating status pill's state (ios MacAmbientPillController): whether it is on, pinned, expanded by the pointer, and
 * whether a Leash window is in front (then an auto pill hides). The window itself is [DesktopAmbientPillWindow]; the two
 * switches are remembered in desktop.json.
 */
class DesktopAmbientPill(private val prefs: DesktopPrefs) : AmbientPill {
    private var _enabled by mutableStateOf(prefs.string(ENABLED_KEY) != "false")
    private var _alwaysShow by mutableStateOf(prefs.string(ALWAYS_SHOW_KEY) == "true")

    /** The pill is allowed at all (on by default). */
    var isEnabled: Boolean
        get() = _enabled
        set(value) {
            _enabled = value
            prefs.set(ENABLED_KEY, value)
        }

    override var alwaysShow: Boolean
        get() = _alwaysShow
        set(value) {
            _alwaysShow = value
            prefs.set(ALWAYS_SHOW_KEY, value)
        }

    /** A Leash window (main or Settings, not the pill) has the keyboard: the Mac's isMainWindowActive (fed by the window host). */
    var isAppActive by mutableStateOf(true)

    /** The pointer is over the pill: the hover card shows. */
    var isExpanded by mutableStateOf(false)
        internal set

    /** Brings the main window forward and opens a conversation (set by the window host). */
    var openSession: (String?) -> Unit = {}

    /** Pins it (⌘⇧P on the Mac, Ctrl+Shift+P here); a disabled pill is turned on and pinned. */
    override fun togglePinned(): Boolean {
        if (!isEnabled) {
            isEnabled = true
            alwaysShow = true
        } else {
            alwaysShow = !alwaysShow
        }
        return alwaysShow
    }

    /** Whether the pill should be on screen for [state] now. */
    fun shouldShow(state: AppState): Boolean =
        shouldShow(isEnabled, alwaysShow, state.pending.isNotEmpty() || state.running.isNotEmpty(), isAppActive)

    companion object {
        const val ENABLED_KEY = "ambientPillEnabled"
        const val ALWAYS_SHOW_KEY = "ambientPillAlwaysShow"

        /** Card width and the compact pill's height (ios MacAmbientPillController). */
        const val EXPANDED_CARD_WIDTH = 336
        const val COMPACT_PILL_HEIGHT = 32
        const val TOP_SHADOW_INSET = 4
        const val BOTTOM_SHADOW_INSET = 18
        const val HORIZONTAL_SHADOW_INSET = 14
        const val TOP_SCREEN_MARGIN = 6
        const val COMPACT_PANEL_WIDTH = 264

        /** Hover leaves: the card stays this long before it folds, so moving to its buttons never flickers. */
        const val COLLAPSE_GRACE_MS = 210L
        /** After folding, the window shrinks back to the compact size this much later (140 ms with reduced motion). */
        const val SHRINK_DELAY_MS = 480L
        const val SHRINK_DELAY_REDUCED_MS = 140L

        /** On, and pinned or (agents need you or work) with no Leash window in front. */
        fun shouldShow(enabled: Boolean, alwaysShow: Boolean, activity: Boolean, appActive: Boolean): Boolean =
            enabled && (alwaysShow || (activity && !appActive))

        /** The window's size in dp: the compact pill, or the card (taller with the request's buttons) with room for its shadow. */
        fun panelSize(expanded: Boolean, pending: Boolean): Pair<Int, Int> =
            if (!expanded) COMPACT_PANEL_WIDTH to COMPACT_PILL_HEIGHT + TOP_SHADOW_INSET + BOTTOM_SHADOW_INSET
            else EXPANDED_CARD_WIDTH + HORIZONTAL_SHADOW_INSET * 2 to (if (pending) 156 else 116) + TOP_SHADOW_INSET + BOTTOM_SHADOW_INSET
    }
}
