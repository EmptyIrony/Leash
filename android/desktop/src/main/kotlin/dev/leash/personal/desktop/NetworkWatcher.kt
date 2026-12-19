package dev.leash.personal.desktop

import dev.leash.personal.core.NetworkChange
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.SocketException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The JVM has no network-change callback, so this polls the machine's IPv4 addresses (cheap, off the main thread) and feeds the
 * set to the shared [NetworkChange]: a different set (another Wi-Fi, a VPN or Tailscale coming up) means the bridge socket may
 * be dead, and [onChange] reconnects. No addresses at all counts as the network being lost. IPv6 is left out on purpose:
 * Windows rotates its temporary IPv6 addresses, which would reconnect for nothing.
 */
class NetworkWatcher(
    private val scope: CoroutineScope,
    private val onChange: () -> Unit,
    private val pollMs: Long = 5_000,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val addresses: () -> Set<String>? = ::ipv4Addresses,
) {
    fun start(): Job = scope.launch {
        val change = NetworkChange()
        var last: Set<String>? = null
        while (isActive) {
            val now = withContext(io) { addresses() }
            when {
                now == null -> {}
                now.isEmpty() -> last?.let { change.lost(it) }
                else -> { if (change.available(now)) onChange(); last = now }
            }
            delay(pollMs)
        }
    }

    companion object {
        /** "interface=address" of every up, non-loopback IPv4 address; null when the OS would not say. */
        fun ipv4Addresses(): Set<String>? = try {
            NetworkInterface.networkInterfaces().use { all ->
                all.filter { it.isUp && !it.isLoopback }
                    .flatMap { ni -> ni.inetAddresses().filter { it is Inet4Address && !it.isLinkLocalAddress }.map { ni.name + "=" + it.hostAddress } }
                    .toList().toSet()
            }
        } catch (e: SocketException) {
            null
        }
    }
}
