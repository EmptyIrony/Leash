package dev.leash.personal.desktop.projects

import dev.leash.personal.core.platform.PlatformCalendar
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

// A report's times in the language of the app, which is the system's.

private fun at(ms: Long): ZonedDateTime = Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault())

private val chinese: Boolean get() = Locale.getDefault().language == "zh"

private fun text(ms: Long, pattern: String): String = DateTimeFormatter.ofPattern(pattern, Locale.getDefault()).format(at(ms))

/** "Nov 23, 2:05 PM", "11月23日 14:05": the year goes without saying. */
internal fun reportDayTime(ms: Long): String = text(ms, if (chinese) "M月d日 " else "MMM d, ") + PlatformCalendar.shortTime(ms)

/** "Nov 23, 2026", "2026年11月23日". */
internal fun reportDay(ms: Long): String = text(ms, if (chinese) "yyyy年M月d日" else "MMM d, yyyy")

/** A time on the lanes' axis: a clock, with the day before it once the axis [spansDays]. */
internal fun reportAxisTime(ms: Long, spansDays: Boolean): String = when {
    !spansDays -> PlatformCalendar.shortTime(ms)
    chinese -> text(ms, "M/d H时")
    else -> text(ms, "M/d, ") + PlatformCalendar.shortTime(ms)
}

/** The zone's offset from UTC at a time, for round times on the reader's clock. */
internal fun zoneOffsetMs(ms: Long): Long = at(ms).offset.totalSeconds * 1000L

/** "2026-11-23", for a file's name. */
internal fun reportFileStamp(ms: Long): String = DateTimeFormatter.ISO_LOCAL_DATE.format(at(ms))
