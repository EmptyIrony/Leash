package dev.leash.personal.core

import dev.leash.personal.core.platform.currentTimeMillis
import dev.leash.personal.core.platform.parseIsoMillis as platformParseIsoMillis
import kotlin.concurrent.Volatile

/** ISO 8601 timestamp ("2026-11-23T01:00:00Z", with or without fractional seconds or an offset) as epoch milliseconds. */
fun parseIsoMillis(s: String?): Long? = platformParseIsoMillis(s)

/** Wall clock in epoch milliseconds; the models read it through this so tests can pin it. */
object Clock {
    @Volatile var now: () -> Long = ::currentTimeMillis
}
