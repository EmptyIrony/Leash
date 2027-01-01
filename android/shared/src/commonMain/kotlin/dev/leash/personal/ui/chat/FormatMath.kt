package dev.leash.personal.ui.chat

import dev.leash.personal.core.platform.formatFixed
import kotlin.math.roundToInt

/** 12400 -> "12.4k", 1_800_000 -> "1.8M" */
fun compactNumber(n: Int): String = compactNumber(n.toLong())

/** 12400 -> "12.4k", 1_800_000 -> "1.8M" */
fun compactNumber(n: Long): String {
    fun one(v: Double, unit: String): String {
        val s = formatFixed(v, 1)
        return (if (s.endsWith(".0")) s.dropLast(2) else s) + unit
    }
    return when {
        n >= 1_000_000L -> one(n / 1_000_000.0, "M")
        n >= 1_000L -> one(n / 1_000.0, "k")
        else -> n.toString()
    }
}

/** A transcript tile's bitmap has no side beyond this. */
const val TILE_DECODE_PX = 1024

/** The pixel size `decodeImage` gives an image of [width] x [height]. */
fun decodedSize(width: Int, height: Int, maxPx: Int = TILE_DECODE_PX): Pair<Int, Int> {
    val longest = maxOf(width, height)
    if (longest <= maxPx) return width to height
    val scale = maxPx.toFloat() / longest
    return (width * scale).toInt().coerceAtLeast(1) to (height * scale).toInt().coerceAtLeast(1)
}

/** [width] x [height] pixels scaled down, never up, to fit within [maxWidth] x [maxHeight] with its shape kept. */
fun fitInside(width: Int, height: Int, maxWidth: Int, maxHeight: Int): Pair<Int, Int> {
    val scale = minOf(1f, maxWidth.toFloat() / width, maxHeight.toFloat() / height)
    return (width * scale).roundToInt().coerceAtLeast(1) to (height * scale).roundToInt().coerceAtLeast(1)
}
