package dev.leash.personal.core.platform

/** Current wall clock in epoch milliseconds. */
expect fun currentTimeMillis(): Long

/** ISO 8601 timestamp ("2026-11-23T01:00:00Z", with or without fractional seconds or an offset) as epoch milliseconds. */
expect fun parseIsoMillis(s: String?): Long?

/** Lowercase ISO-639 language code of the current platform locale (e.g. `"zh"`, `"en"`, `"ja"`). */
expect fun platformLanguageCode(): String

/**
 * Explicit calendar and locale-aware time formatting primitives.
 * Callers may pass an explicit BCP-47 [localeTag] (e.g. `"en-US"`, `"zh-CN"`) and IANA [timeZoneId] (e.g. `"UTC"`)
 * for deterministic formatting and tests; omitting them uses the platform's current locale/zone.
 */
expect object PlatformCalendar {
    fun isSameDay(aMs: Long, bMs: Long, timeZoneId: String? = null): Boolean
    fun isTomorrow(targetMs: Long, nowMs: Long, timeZoneId: String? = null): Boolean
    fun shortTime(ms: Long, localeTag: String? = null, timeZoneId: String? = null): String
    fun shortDate(ms: Long, localeTag: String? = null, timeZoneId: String? = null): String
    fun abbreviatedDateTime(ms: Long, localeTag: String? = null, timeZoneId: String? = null): String
    fun weekdayTime(ms: Long, localeTag: String? = null, timeZoneId: String? = null): String
    fun shortTimeOfHourMinute(hour: Int, minute: Int, localeTag: String? = null): String
    fun resetDayLabel(resetAtMs: Long, nowMs: Long, localeTag: String? = null, timeZoneId: String? = null): String
    fun nextScheduleRunMs(hour: Int, minute: Int, days: List<Int>?, afterMs: Long, timeZoneId: String? = null): Long?
}
