package dev.leash.personal.ui.team

import android.text.format.DateUtils
import androidx.compose.runtime.Composable
import dev.leash.personal.core.Clock
import dev.leash.personal.core.team.TeamRepeat
import dev.leash.personal.core.team.TeamSchedule
import java.text.DateFormatSymbols
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Android's wording of schedule times: relative spans from [DateUtils], weekday names from the device locale. */
internal object TeamScheduleText {
    @Composable
    fun repeatText(r: TeamRepeat): String = when (r) {
        TeamRepeat.EveryDay -> TeamStrings.everyDay
        TeamRepeat.Weekdays -> TeamStrings.weekdays
        TeamRepeat.Weekends -> TeamStrings.weekends
        is TeamRepeat.Custom -> {
            val names = DateFormatSymbols.getInstance(Locale.getDefault()).shortWeekdays // 1..7 (Sun..Sat)
            r.daysList.mapNotNull { idx -> names.getOrNull(idx + 1)?.takeIf { it.isNotEmpty() } }.joinToString(", ")
        }
    }

    @Composable
    fun whenText(s: TeamSchedule): String = "${repeatText(s.repeatRule)} ${s.timeText()}"

    fun relativeTime(atMs: Long): String =
        DateUtils.getRelativeTimeSpanString(atMs, Clock.now(), DateUtils.MINUTE_IN_MILLIS, DateUtils.FORMAT_ABBREV_RELATIVE).toString()

    fun weekdayTime(atMs: Long): String {
        val dt = Instant.ofEpochMilli(atMs).atZone(ZoneId.systemDefault())
        val zh = Locale.getDefault().language == "zh"
        val fmt = DateTimeFormatter.ofPattern(if (zh) "EEE HH:mm" else "EEE h:mm a", Locale.getDefault())
        return dt.format(fmt)
    }
}
