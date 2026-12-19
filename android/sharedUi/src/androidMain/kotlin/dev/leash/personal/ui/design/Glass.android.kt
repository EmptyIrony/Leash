package dev.leash.personal.ui.design

import android.os.Build

actual val glassBlurSupported: Boolean get() = Build.VERSION.SDK_INT >= 32

actual val glassLensSupported: Boolean get() = Build.VERSION.SDK_INT >= 33
