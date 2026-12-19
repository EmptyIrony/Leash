package dev.leash.personal.core.platform

import java.util.UUID

actual typealias PlatformUuid = UUID

actual fun randomUuid(): PlatformUuid = UUID.randomUUID()

actual fun PlatformUuid.derived(salt: Int): PlatformUuid =
    UUID(mostSignificantBits, leastSignificantBits xor salt.toLong())
