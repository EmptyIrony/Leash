package dev.leash.personal.ui.quota

import java.util.Calendar
import java.util.GregorianCalendar

// Gregorian on purpose: Calendar.getInstance() follows the locale (Buddhist years in a Thai locale, Japanese eras).
internal actual fun civilDate(ms: Long): CivilDate {
    val cal = GregorianCalendar()
    cal.timeInMillis = ms
    return CivilDate(cal.get(Calendar.YEAR), cal.get(Calendar.MONTH) + 1, cal.get(Calendar.DAY_OF_MONTH))
}
