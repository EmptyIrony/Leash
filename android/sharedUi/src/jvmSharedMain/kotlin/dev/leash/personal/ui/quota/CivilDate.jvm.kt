package dev.leash.personal.ui.quota

import java.util.Calendar

internal actual fun civilDate(ms: Long): CivilDate {
    val cal = Calendar.getInstance()
    cal.timeInMillis = ms
    return CivilDate(cal.get(Calendar.YEAR), cal.get(Calendar.MONTH) + 1, cal.get(Calendar.DAY_OF_MONTH))
}
