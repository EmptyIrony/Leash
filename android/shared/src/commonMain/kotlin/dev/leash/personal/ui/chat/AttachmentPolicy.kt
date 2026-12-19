package dev.leash.personal.ui.chat

import dev.leash.personal.core.FileLimits

/** Pure rules for what the composer takes in (shared across Android and Desktop). */
object AttachmentPolicy {
    /** At most this many photos go with one message (ios: 4). */
    const val MAX_PHOTOS = 4
    const val PHOTO_MAX_SIDE = 1600
    const val PHOTO_QUALITY = 80

    /** Photos are downscaled so no side passes [maxSide] (never enlarged), keeping the aspect ratio. */
    fun scaled(width: Int, height: Int, maxSide: Int = PHOTO_MAX_SIDE): Pair<Int, Int> {
        val longest = maxOf(width, height)
        if (longest <= maxSide) return width to height
        val f = maxSide.toDouble() / longest
        return maxOf(1, (width * f).toInt()) to maxOf(1, (height * f).toInt())
    }

    /** A file is refused by its size before its bytes are read (a missing size is read and checked after). */
    fun tooLarge(size: Long?): Boolean = size != null && size > FileLimits.MAX_UPLOAD_BYTES

    /** What picking [photos] adds to [have]: the first that fit under [MAX_PHOTOS]. */
    fun room(have: Int, picked: Int): Int = (MAX_PHOTOS - have).coerceIn(0, picked)
}
