package dev.leash.personal.desktop.ambient

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** The floating status pill's mode (ios MacAmbientPillController): pinned on screen, or shown only while agents work. */
interface AmbientPill {
    val alwaysShow: Boolean

    /** Flips pinned / auto; true when it is now pinned. */
    fun togglePinned(): Boolean
}

/** Stand-in until the ambient pill window lands (S-voice-ambient): remembers the mode only. */
class DesktopAmbientPill : AmbientPill {
    override var alwaysShow by mutableStateOf(false)
        private set

    override fun togglePinned(): Boolean {
        alwaysShow = !alwaysShow
        return alwaysShow
    }
}
