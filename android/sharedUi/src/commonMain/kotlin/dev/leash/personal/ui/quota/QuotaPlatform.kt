package dev.leash.personal.ui.quota

import androidx.compose.runtime.Composable

/** The BCP-47 tag of the language the UI is shown in (the app's own language on Android 13+), for dates in quota rows. */
@Composable
internal expect fun quotaLocaleTag(): String

/** The calendar day [ms] falls on in the device's time zone. */
internal expect fun civilDate(ms: Long): CivilDate
