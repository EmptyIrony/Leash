package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.welcome_badge_afternoon
import dev.leash.personal.desktop.res.welcome_badge_battery
import dev.leash.personal.desktop.res.welcome_badge_early_bird
import dev.leash.personal.desktop.res.welcome_badge_evening
import dev.leash.personal.desktop.res.welcome_badge_full
import dev.leash.personal.desktop.res.welcome_badge_late_night
import dev.leash.personal.desktop.res.welcome_badge_midday
import dev.leash.personal.desktop.res.welcome_badge_monday
import dev.leash.personal.desktop.res.welcome_badge_morning
import dev.leash.personal.desktop.res.welcome_badge_night
import dev.leash.personal.desktop.res.welcome_badge_online
import dev.leash.personal.desktop.res.welcome_badge_pending
import dev.leash.personal.desktop.res.welcome_badge_tgif
import dev.leash.personal.desktop.res.welcome_badge_weekend
import dev.leash.personal.desktop.res.welcome_badge_working
import dev.leash.personal.desktop.res.welcome_name_fallback
import dev.leash.personal.desktop.res.welcome_slogan_afternoon_1
import dev.leash.personal.desktop.res.welcome_slogan_afternoon_2
import dev.leash.personal.desktop.res.welcome_slogan_afternoon_3
import dev.leash.personal.desktop.res.welcome_slogan_all_online
import dev.leash.personal.desktop.res.welcome_slogan_battery_full
import dev.leash.personal.desktop.res.welcome_slogan_battery_low
import dev.leash.personal.desktop.res.welcome_slogan_dawn_1
import dev.leash.personal.desktop.res.welcome_slogan_dawn_2
import dev.leash.personal.desktop.res.welcome_slogan_evening_1
import dev.leash.personal.desktop.res.welcome_slogan_evening_2
import dev.leash.personal.desktop.res.welcome_slogan_friday
import dev.leash.personal.desktop.res.welcome_slogan_late_night_1
import dev.leash.personal.desktop.res.welcome_slogan_late_night_2
import dev.leash.personal.desktop.res.welcome_slogan_late_night_3
import dev.leash.personal.desktop.res.welcome_slogan_monday
import dev.leash.personal.desktop.res.welcome_slogan_morning_1
import dev.leash.personal.desktop.res.welcome_slogan_morning_2
import dev.leash.personal.desktop.res.welcome_slogan_morning_3
import dev.leash.personal.desktop.res.welcome_slogan_night_1
import dev.leash.personal.desktop.res.welcome_slogan_night_2
import dev.leash.personal.desktop.res.welcome_slogan_noon_1
import dev.leash.personal.desktop.res.welcome_slogan_noon_2
import dev.leash.personal.desktop.res.welcome_slogan_pending
import dev.leash.personal.desktop.res.welcome_slogan_recent_project
import dev.leash.personal.desktop.res.welcome_slogan_weekend
import dev.leash.personal.desktop.res.welcome_slogan_working
import dev.leash.personal.ui.welcome.Slogan
import dev.leash.personal.ui.welcome.SloganBadge
import dev.leash.personal.ui.welcome.SloganKind
import org.jetbrains.compose.resources.stringResource

// The words of the shared SloganEngine's kinds (ios MacSloganEngine's lines; the Mac's "Mac" in the battery line is the PC).

/** The slogan's line; [userName] is the user's first name, or the friendly fallback. */
@Composable
fun sloganText(s: Slogan, userName: String?): String {
    val name = userName ?: stringResource(Res.string.welcome_name_fallback)
    return when (s.kind) {
        SloganKind.BatteryLow -> stringResource(Res.string.welcome_slogan_battery_low, s.count)
        SloganKind.BatteryFull -> stringResource(Res.string.welcome_slogan_battery_full, name)
        SloganKind.Pending -> stringResource(Res.string.welcome_slogan_pending, s.count)
        SloganKind.Working -> stringResource(Res.string.welcome_slogan_working, s.count)
        SloganKind.RecentProject -> stringResource(Res.string.welcome_slogan_recent_project, s.project.orEmpty())
        SloganKind.AllOnline -> stringResource(Res.string.welcome_slogan_all_online, name)
        SloganKind.LateNight1 -> stringResource(Res.string.welcome_slogan_late_night_1, s.hour)
        SloganKind.LateNight2 -> stringResource(Res.string.welcome_slogan_late_night_2, name)
        SloganKind.LateNight3 -> stringResource(Res.string.welcome_slogan_late_night_3)
        SloganKind.Dawn1 -> stringResource(Res.string.welcome_slogan_dawn_1, name)
        SloganKind.Dawn2 -> stringResource(Res.string.welcome_slogan_dawn_2, "%d:%02d".format(s.hour, s.minute))
        SloganKind.Morning1 -> stringResource(Res.string.welcome_slogan_morning_1, name)
        SloganKind.Morning2 -> stringResource(Res.string.welcome_slogan_morning_2)
        SloganKind.Morning3 -> stringResource(Res.string.welcome_slogan_morning_3, name)
        SloganKind.Noon1 -> stringResource(Res.string.welcome_slogan_noon_1)
        SloganKind.Noon2 -> stringResource(Res.string.welcome_slogan_noon_2)
        SloganKind.Afternoon1 -> stringResource(Res.string.welcome_slogan_afternoon_1)
        SloganKind.Afternoon2 -> stringResource(Res.string.welcome_slogan_afternoon_2, s.count)
        SloganKind.Afternoon3 -> stringResource(Res.string.welcome_slogan_afternoon_3, name)
        SloganKind.Evening1 -> stringResource(Res.string.welcome_slogan_evening_1, name)
        SloganKind.Evening2 -> stringResource(Res.string.welcome_slogan_evening_2)
        SloganKind.Night1 -> stringResource(Res.string.welcome_slogan_night_1)
        SloganKind.Night2 -> stringResource(Res.string.welcome_slogan_night_2, name)
        SloganKind.Friday -> stringResource(Res.string.welcome_slogan_friday)
        SloganKind.Weekend -> stringResource(Res.string.welcome_slogan_weekend)
        SloganKind.Monday -> stringResource(Res.string.welcome_slogan_monday)
    }
}

/** The tag beside the slogan. */
@Composable
fun sloganBadgeText(s: Slogan): String = when (s.kind.badge) {
        SloganBadge.Battery -> stringResource(Res.string.welcome_badge_battery, s.count)
        SloganBadge.FullCharge -> stringResource(Res.string.welcome_badge_full)
        SloganBadge.Pending -> stringResource(Res.string.welcome_badge_pending, s.count)
        SloganBadge.Working -> stringResource(Res.string.welcome_badge_working, s.count)
        SloganBadge.Project -> s.project.orEmpty()
        SloganBadge.Online -> stringResource(Res.string.welcome_badge_online, s.count)
        SloganBadge.LateNight -> stringResource(Res.string.welcome_badge_late_night)
        SloganBadge.EarlyBird -> stringResource(Res.string.welcome_badge_early_bird)
        SloganBadge.MorningFlow -> stringResource(Res.string.welcome_badge_morning)
        SloganBadge.Midday -> stringResource(Res.string.welcome_badge_midday)
        SloganBadge.Afternoon -> stringResource(Res.string.welcome_badge_afternoon)
        SloganBadge.Evening -> stringResource(Res.string.welcome_badge_evening)
        SloganBadge.Night -> stringResource(Res.string.welcome_badge_night)
        SloganBadge.Tgif -> stringResource(Res.string.welcome_badge_tgif)
        SloganBadge.Weekend -> stringResource(Res.string.welcome_badge_weekend)
        SloganBadge.Monday -> stringResource(Res.string.welcome_badge_monday)
}
