package dev.leash.personal.core.platform

/** Reentrant mutual exclusion lock usable from `commonMain`. */
expect class PlatformLock()

expect inline fun <T> withPlatformLock(lock: PlatformLock, block: () -> T): T

/** Thread-safe atomic integer usable from `commonMain`. */
expect class PlatformAtomicInt(initial: Int) {
    fun get(): Int
    fun set(value: Int)
    fun getAndIncrement(): Int
}

/** Thread-safe atomic boolean usable from `commonMain`. */
expect class PlatformAtomicBoolean(initial: Boolean) {
    fun get(): Boolean
    fun set(value: Boolean)
    fun compareAndSet(expected: Boolean, newValue: Boolean): Boolean
}
