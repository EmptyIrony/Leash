package dev.leash.personal.ui.quota

import dev.leash.personal.core.QuotaWindowForecast
import dev.leash.personal.core.platform.formatFixed
import kotlin.math.round
import kotlin.math.roundToInt

/** How the USD value of a quota window is calibrated (ios QuotaCapCalibrationView): the stepper's step, the slider's snap, the field. */
object QuotaCalibration {
    /** The − / + step: $1 under $20, $5 under $100, then $10. */
    fun step(value: Double): Double = when {
        value < 20.0 -> 1.0
        value < 100.0 -> 5.0
        else -> 10.0
    }

    /** A slider position snapped to whole dollars, or to $5 on a slider that reaches past $200. */
    fun snap(raw: Float, upper: Float): Double = if (upper <= 200f) round(raw.toDouble()) else round(raw / 5.0) * 5.0

    /** [value] kept inside the window's slider. */
    fun clamp(value: Double, window: QuotaWindowForecast): Double =
        value.coerceIn(window.sliderBounds.start.toDouble(), window.sliderBounds.endInclusive.toDouble())

    /** The editable figure: "35", "12.5"; whole from $100 up. */
    fun inputText(value: Double): String =
        if (value >= 100.0 || value % 1.0 == 0.0) value.roundToInt().toString() else formatFixed(value, 1)

    /** What was typed, as dollars: digits and one point, at most 8 characters; null while it is no amount yet. */
    fun parseInput(raw: String): Pair<String, Double?> {
        val clean = raw.filter { it.isDigit() || it == '.' }.take(8)
        return clean to clean.toDoubleOrNull()?.takeIf { it > 0.0 }
    }
}
