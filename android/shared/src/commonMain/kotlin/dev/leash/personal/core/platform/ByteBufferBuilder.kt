package dev.leash.personal.core.platform

/** Pure Kotlin growable byte buffer replacing `java.io.ByteArrayOutputStream` in `commonMain`. */
class ByteBufferBuilder(initialCapacity: Int = 64) {
    private var buf = ByteArray(initialCapacity.coerceAtLeast(16))
    private var count = 0

    val size: Int get() = count

    fun reset() {
        count = 0
    }

    fun writeByte(value: Int) {
        ensureCapacity(count + 1)
        buf[count++] = value.toByte()
    }

    fun writeBytes(bytes: ByteArray, offset: Int = 0, length: Int = bytes.size - offset) {
        if (length <= 0) return
        ensureCapacity(count + length)
        bytes.copyInto(buf, destinationOffset = count, startIndex = offset, endIndex = offset + length)
        count += length
    }

    fun toByteArray(): ByteArray = buf.copyOf(count)

    private fun ensureCapacity(needed: Int) {
        if (needed <= buf.size) return
        var next = buf.size * 2
        while (next < needed) next *= 2
        buf = buf.copyOf(next)
    }
}

/** Platform-neutral streaming sink for chunked file downloads in `commonMain`. */
interface ByteSink {
    fun write(bytes: ByteArray)
    fun flush() {}
    fun close() {}
}
