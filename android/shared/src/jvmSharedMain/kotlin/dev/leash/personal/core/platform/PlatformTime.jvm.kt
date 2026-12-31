package dev.leash.personal.core.platform

import java.text.DateFormat
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone

actual fun currentTimeMillis(): Long = System.currentTimeMillis()

actual fun parseIsoMillis(s: String?): Long? {
    if (s.isNullOrBlank()) return null
    return runCatching { Instant.parse(s).toEpochMilli() }.getOrNull()
        ?: runCatching { OffsetDateTime.parse(s).toInstant().toEpochMilli() }.getOrNull()
}

actual fun platformLanguageCode(): String = Locale.getDefault().language.lowercase(Locale.ROOT)

actual object PlatformCalendar {
    private fun resolveLocale(localeTag: String?): Locale =
        if (localeTag.isNullOrBlank()) Locale.getDefault() else Locale.forLanguageTag(localeTag)

    private fun resolveZone(timeZoneId: String?): ZoneId =
        if (timeZoneId.isNullOrBlank()) ZoneId.systemDefault() else ZoneId.of(timeZoneId)

    private fun resolveCalendar(timeZoneId: String?): Calendar =
        if (timeZoneId.isNullOrBlank()) Calendar.getInstance()
        else Calendar.getInstance(TimeZone.getTimeZone(resolveZone(timeZoneId)))

    actual fun isSameDay(aMs: Long, bMs: Long, timeZoneId: String?): Boolean {
        val cal = resolveCalendar(timeZoneId)
        cal.timeInMillis = aMs
        val y1 = cal.get(Calendar.YEAR)
        val d1 = cal.get(Calendar.DAY_OF_YEAR)
        cal.timeInMillis = bMs
        return y1 == cal.get(Calendar.YEAR) && d1 == cal.get(Calendar.DAY_OF_YEAR)
    }

    actual fun isTomorrow(targetMs: Long, nowMs: Long, timeZoneId: String?): Boolean {
        val cal = resolveCalendar(timeZoneId)
        cal.timeInMillis = nowMs
        cal.add(Calendar.DAY_OF_YEAR, 1)
        val ty = cal.get(Calendar.YEAR)
        val td = cal.get(Calendar.DAY_OF_YEAR)
        cal.timeInMillis = targetMs
        return ty == cal.get(Calendar.YEAR) && td == cal.get(Calendar.DAY_OF_YEAR)
    }

    actual fun shortTime(ms: Long, localeTag: String?, timeZoneId: String?): String {
        val locale = resolveLocale(localeTag)
        val zone = resolveZone(timeZoneId)
        return Instant.ofEpochMilli(ms).atZone(zone)
            .format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale))
    }

    actual fun shortDate(ms: Long, localeTag: String?, timeZoneId: String?): String {
        val locale = resolveLocale(localeTag)
        val fmt = DateFormat.getDateInstance(DateFormat.SHORT, locale)
        if (!timeZoneId.isNullOrBlank()) fmt.timeZone = TimeZone.getTimeZone(resolveZone(timeZoneId))
        return fmt.format(Date(ms))
    }

    actual fun abbreviatedDateTime(ms: Long, localeTag: String?, timeZoneId: String?): String {
        val locale = resolveLocale(localeTag)
        val zone = resolveZone(timeZoneId)
        return Instant.ofEpochMilli(ms).atZone(zone)
            .format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withLocale(locale))
    }

    actual fun weekdayTime(ms: Long, localeTag: String?, timeZoneId: String?): String {
        val locale = resolveLocale(localeTag)
        val fmt = SimpleDateFormat("EEE HH:mm", locale)
        if (!timeZoneId.isNullOrBlank()) fmt.timeZone = TimeZone.getTimeZone(resolveZone(timeZoneId))
        return fmt.format(Date(ms))
    }

    actual fun shortTimeOfHourMinute(hour: Int, minute: Int, localeTag: String?): String {
        val locale = resolveLocale(localeTag)
        val dt = LocalDateTime.now().withHour(hour.coerceIn(0, 23)).withMinute(minute.coerceIn(0, 59)).withSecond(0)
        return dt.format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale))
    }

    actual fun resetDayLabel(resetAtMs: Long, nowMs: Long, localeTag: String?, timeZoneId: String?): String {
        val locale = resolveLocale(localeTag)
        val zone = resolveZone(timeZoneId)
        val at = Instant.ofEpochMilli(resetAtMs).atZone(zone)
        val today = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
        val time = DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale).format(at)
        return if (at.toLocalDate() == today) time else DateTimeFormatter.ofPattern("EEE", locale).format(at) + " " + time
    }

    actual fun nextScheduleRunMs(hour: Int, minute: Int, days: List<Int>?, afterMs: Long, timeZoneId: String?): Long? {
        val cal = resolveCalendar(timeZoneId)
        for (offset in 0..7) {
            cal.timeInMillis = afterMs
            cal.add(Calendar.DAY_OF_YEAR, offset)
            cal.set(Calendar.HOUR_OF_DAY, hour.coerceIn(0, 23))
            cal.set(Calendar.MINUTE, minute.coerceIn(0, 59))
            cal.set(Calendar.SECOND, 0)
            cal.set(Calendar.MILLISECOND, 0)
            val slot = cal.timeInMillis
            if (slot <= afterMs) continue
            val bridgeWeekday = cal.get(Calendar.DAY_OF_WEEK) - 1 // Sunday = 0
            if (days != null && bridgeWeekday !in days) continue
            return slot
        }
        return null
    }
}
