package dev.leash.personal.ui.quota

import androidx.compose.runtime.Composable
import java.util.Locale

@Composable
internal actual fun quotaLocaleTag(): String = Locale.getDefault().toLanguageTag()
