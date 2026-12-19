package dev.leash.personal.core.platform

import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

actual class PlatformLock

actual inline fun <T> withPlatformLock(lock: PlatformLock, block: () -> T): T = synchronized(lock) { block() }

actual class PlatformAtomicInt actual constructor(initial: Int) {
    private val delegate = AtomicInteger(initial)
    actual fun get(): Int = delegate.get()
    actual fun set(value: Int) = delegate.set(value)
    actual fun getAndIncrement(): Int = delegate.getAndIncrement()
}

actual class PlatformAtomicBoolean actual constructor(initial: Boolean) {
    private val delegate = AtomicBoolean(initial)
    actual fun get(): Boolean = delegate.get()
    actual fun set(value: Boolean) = delegate.set(value)
    actual fun compareAndSet(expected: Boolean, newValue: Boolean): Boolean = delegate.compareAndSet(expected, newValue)
}
