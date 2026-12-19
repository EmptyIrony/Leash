package dev.leash.personal.core.platform

import kotlin.math.abs
import kotlin.math.roundToLong

/** Rounds [value] to the nearest [Long], returning `0L` for NaN/non-finite inputs instead of throwing. */
fun safeRoundToLong(value: Double): Long = when {
    !value.isFinite() -> 0L
    value >= Long.MAX_VALUE.toDouble() -> Long.MAX_VALUE
    value <= Long.MIN_VALUE.toDouble() -> Long.MIN_VALUE
    else -> value.roundToLong()
}

/**
 * Locale-independent fixed-point decimal formatting (equivalent to `String.format(Locale.US, "%.${decimals}f", value)`).
 */
fun formatFixed(value: Double, decimals: Int): String {
    if (!value.isFinite()) return value.toString()
    if (decimals <= 0) {
        val rounded = safeRoundToLong(value)
        return rounded.toString()
    }
    var scale = 1L
    repeat(decimals) { scale *= 10L }
    val negative = value < 0.0
    val scaled = safeRoundToLong(abs(value) * scale.toDouble())
    val whole = scaled / scale
    val frac = (scaled % scale).toString().padStart(decimals, '0')
    val sign = if (negative && scaled != 0L) "-" else ""
    return "$sign$whole.$frac"
}

/** Two-digit zero-padded integer (e.g. `8` -> `"08"`). */
fun padTwoDigits(value: Int): String = value.toString().padStart(2, '0')
