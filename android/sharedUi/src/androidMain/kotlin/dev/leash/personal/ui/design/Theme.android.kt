package dev.leash.personal.ui.design

import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.os.PowerManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.LifecycleResumeEffect

/** True when the system has animations turned off (Developer options or Accessibility > Remove animations). */
private fun systemReducesMotion(): Boolean = !ValueAnimator.areAnimatorsEnabled()

private fun Context.powerSave(): Boolean = getSystemService(PowerManager::class.java)?.isPowerSaveMode == true

@Composable
internal actual fun systemDisplay(): SystemDisplay {
    val context = LocalContext.current
    var reduced by remember { mutableStateOf(systemReducesMotion()) }
    var ecoPower by remember { mutableStateOf(context.powerSave()) }
    LifecycleResumeEffect(Unit) {
        reduced = systemReducesMotion()
        ecoPower = context.powerSave()
        onPauseOrDispose { }
    }
    return SystemDisplay(reduced, ecoPower)
}

@Composable
internal actual fun SystemBarsEffect(dark: Boolean) {
    val view = LocalView.current
    if (view.isInEditMode) return
    SideEffect {
        val window = (view.context as? Activity)?.window ?: return@SideEffect
        WindowCompat.getInsetsController(window, view).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
    }
}
