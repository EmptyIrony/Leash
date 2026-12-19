package dev.leash.personal.core.platform

/**
 * Platform-neutral opaque UUID type.
 * Backed by `java.util.UUID` on Android and Desktop JVM via `actual typealias`, keeping zero wrapper overhead
 * while keeping `commonMain` free of `java.*`.
 */
expect class PlatformUuid

/** Generates a random v4 UUID. */
expect fun randomUuid(): PlatformUuid

/** Derives a second stable UUID from this one so generated rows never collide with source entries. */
expect fun PlatformUuid.derived(salt: Int): PlatformUuid
