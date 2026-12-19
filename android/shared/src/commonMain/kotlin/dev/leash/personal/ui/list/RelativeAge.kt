package dev.leash.personal.ui.list

/**
 * How long ago a time was, in the units a list row says it ("now", "5 min ago", "yesterday", "3 weeks ago"; ios
 * `.relative(presentation: .named)`). The app words it. A time a little ahead of this clock (the bridge's runs ahead) is now.
 */
sealed interface RelativeAge {
    data object Now : RelativeAge
    data class Minutes(val n: Int) : RelativeAge
    data class Hours(val n: Int) : RelativeAge
    data object Yesterday : RelativeAge
    data class Days(val n: Int) : RelativeAge
    data class Weeks(val n: Int) : RelativeAge
    data class Months(val n: Int) : RelativeAge
    data class Years(val n: Int) : RelativeAge

    companion object {
        fun of(atMs: Long, nowMs: Long): RelativeAge {
            val secs = maxOf(0L, (nowMs - atMs) / 1000L)
            val mins = secs / 60
            val hours = mins / 60
            val days = hours / 24
            return when {
                mins < 1 -> Now
                hours < 1 -> Minutes(mins.toInt())
                days < 1 -> Hours(hours.toInt())
                days < 2 -> Yesterday
                days < 7 -> Days(days.toInt())
                days < 30 -> Weeks((days / 7).toInt())
                days < 365 -> Months(maxOf(1L, days / 30).toInt())
                else -> Years((days / 365).toInt())
            }
        }
    }
}
