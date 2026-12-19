package dev.leash.personal.ui.quota

import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalConfiguration

@Composable
internal actual fun quotaLocaleTag(): String = LocalConfiguration.current.locales[0].toLanguageTag()
