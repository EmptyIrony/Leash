package dev.leash.personal.ui.list

/**
 * How far ahead a time is, in the units a schedule says it ("in 5 min", "in 2 hours", "tomorrow", "in 3 days"; ios
 * `.relative(presentation: .named)` for a future date). The app words it. A time already past (or under a minute away) is now.
 */
sealed interface RelativeAhead {
    data object Now : RelativeAhead
    data class Minutes(val n: Int) : RelativeAhead
    data class Hours(val n: Int) : RelativeAhead
    data object Tomorrow : RelativeAhead
    data class Days(val n: Int) : RelativeAhead
    data class Weeks(val n: Int) : RelativeAhead

    companion object {
        fun of(atMs: Long, nowMs: Long): RelativeAhead {
            val secs = maxOf(0L, (atMs - nowMs) / 1000L)
            val mins = secs / 60
            val hours = mins / 60
            val days = hours / 24
            return when {
                mins < 1 -> Now
                hours < 1 -> Minutes(mins.toInt())
                days < 1 -> Hours(hours.toInt())
                days < 2 -> Tomorrow
                days < 7 -> Days(days.toInt())
                else -> Weeks((days / 7).toInt())
            }
        }
    }
}
