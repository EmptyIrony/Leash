package dev.leash.personal.desktop.workspace

import dev.leash.personal.desktop.DesktopProxySelector
import dev.leash.personal.desktop.RegistryWindowsProxySettingsSource
import dev.leash.personal.desktop.WindowsProxySettingsSource
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.Socket
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Populates proxy environment variables (`http_proxy`, `https_proxy`, `all_proxy`, `no_proxy`) and
 * `GRADLE_OPTS` for child processes started on behalf of agents (shell commands and stdio MCP servers)
 * from Windows' current manual system proxy settings.
 *
 * - Reads Windows `Internet Settings` on every process start so toggles take effect on the next command.
 * - Uses lowercase `http_proxy` / `https_proxy` / `all_proxy` / `no_proxy`, which works for both native
 *   Windows tools (case-insensitive Win32 env lookup) and MSYS2/POSIX tools in Git Bash (where `curl`
 *   ignores uppercase `HTTP_PROXY`).
 * - Leaves the environment untouched when any `*_proxy` variable (either case) is already set, when the
 *   system proxy is off, when only a PAC script (`AutoConfigURL`) is configured, or when the configured
 *   proxy endpoint is unreachable (checked via [DesktopProxySelector]'s dead-proxy cache or a short
 *   TCP connect probe cached for a few seconds).
 * - Never includes credentials and never prints anything to child output.
 */
internal class DesktopProxyEnv(
    private val windows: WindowsProxySettingsSource = RegistryWindowsProxySettingsSource,
    private val isKnownDead: (host: String, port: Int) -> Boolean = ::selectorKnowsDead,
    private val tcpProbe: (host: String, port: Int) -> Boolean = { host, port -> tcpConnectReachable(host, port, DEFAULT_PROBE_TIMEOUT_MS) },
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000L },
    private val probeCacheTtlMs: Long = DEFAULT_PROBE_CACHE_TTL_MS,
) {
    private data class ProbeEntry(val reachable: Boolean, val expiresAtMs: Long)

    private val probeCache = ConcurrentHashMap<String, ProbeEntry>()

    /** Adds proxy environment variables to [env] in place if applicable. */
    fun applyTo(env: MutableMap<String, String>) {
        // User-configured *_proxy environment variables (any case) always win.
        if (hasAnyProxyVar(env)) return

        val settings = runCatching { windows.read() }.getOrNull() ?: return
        // System proxy off or PAC-only (AutoConfigURL without manual ProxyEnable+ProxyServer): leave untouched.
        if (!settings.enabled || settings.proxyServer.isNullOrBlank()) return

        val httpRaw = DesktopProxySelector.parseWindowsProxyServer(settings.proxyServer, "http")
        val httpsRaw = DesktopProxySelector.parseWindowsProxyServer(settings.proxyServer, "https")
        val socksRaw = DesktopProxySelector.parseWindowsProxyServer(settings.proxyServer, "socks")
            ?.takeIf { it.type() == Proxy.Type.SOCKS }

        if (httpRaw == null && httpsRaw == null && socksRaw == null) return

        val checked = HashMap<String, Boolean>(4)
        fun alive(proxy: Proxy?): Proxy? {
            if (proxy == null) return null
            val addr = proxy.address() as? InetSocketAddress ?: return null
            val key = endpointKey(addr.hostString, addr.port)
            val ok = checked.getOrPut(key) { isReachable(addr.hostString, addr.port) }
            return if (ok) proxy else null
        }

        val liveHttp = alive(httpRaw)
        val liveHttps = alive(httpsRaw)
        val liveSocks = alive(socksRaw)

        if (liveHttp == null && liveHttps == null && liveSocks == null) return

        liveHttp?.let(::formatProxyUrl)?.let { env["http_proxy"] = it }
        liveHttps?.let(::formatProxyUrl)?.let { env["https_proxy"] = it }
        liveSocks?.let(::formatProxyUrl)?.let { env["all_proxy"] = it }
        env["no_proxy"] = buildNoProxy(settings.proxyOverride)

        val existingGradleEntry = env.entries.firstOrNull { it.key.equals("GRADLE_OPTS", ignoreCase = true) }
        val gradleKey = existingGradleEntry?.key ?: "GRADLE_OPTS"
        val existingGradleOpts = existingGradleEntry?.value.orEmpty().trim()
        if (!hasGradleProxyOpt(existingGradleOpts)) {
            val proxyOpts = buildGradleProxyOpts(liveHttp, liveHttps, liveSocks, settings.proxyOverride)
            if (proxyOpts != null) {
                env[gradleKey] = if (existingGradleOpts.isEmpty()) proxyOpts else "$existingGradleOpts $proxyOpts"
            }
        }
    }

    private fun isReachable(host: String, port: Int): Boolean {
        if (isKnownDead(host, port)) return false
        val key = endpointKey(host, port)
        val now = nowMs()
        val cached = probeCache[key]
        if (cached != null && now < cached.expiresAtMs) return cached.reachable
        val reachable = runCatching { tcpProbe(host, port) }.getOrDefault(false)
        probeCache[key] = ProbeEntry(reachable = reachable, expiresAtMs = now + probeCacheTtlMs)
        return reachable
    }

    companion object {
        const val DEFAULT_PROBE_TIMEOUT_MS = 200
        const val DEFAULT_PROBE_CACHE_TTL_MS = 5_000L

        private val DEFAULT_NO_PROXY = listOf(
            "localhost",
            "127.0.0.1",
            "::1",
            ".local",
            ".ts.net",
            "10.0.0.0/8",
            "172.16.0.0/12",
            "192.168.0.0/16",
            "169.254.0.0/16",
            "100.64.0.0/10",
            "fe80::/10",
            "fc00::/7",
        )

        private val DEFAULT_IPV4_CIDRS = listOf(
            Triple(10 shl 24, 8, -1 shl 24),
            Triple((172 shl 24) or (16 shl 16), 12, -1 shl 20),
            Triple((192 shl 24) or (168 shl 16), 16, -1 shl 16),
            Triple((169 shl 24) or (254 shl 16), 16, -1 shl 16),
            Triple((100 shl 24) or (64 shl 16), 10, -1 shl 22),
        )

        private val DEFAULT_JAVA_NON_PROXY_HOSTS = listOf(
            "localhost",
            "127.*",
            "[::1]",
            "*.local",
            "*.ts.net",
            "10.*",
            "192.168.*",
            "169.254.*",
        )

        private val GRADLE_PROXY_OPT_REGEX = Regex("""(?:^|\s)"?-D(?:http\.proxyHost|https\.proxyHost|socksProxyHost|java\.net\.useSystemProxies)=""")

        private fun endpointKey(host: String, port: Int): String = "${host.lowercase(Locale.ROOT)}:$port"

        private fun selectorKnowsDead(host: String, port: Int): Boolean {
            val selector = ProxySelector.getDefault() as? DesktopProxySelector ?: return false
            return selector.isProxyMarkedDead(host, port)
        }

        internal fun hasAnyProxyVar(env: Map<String, String>): Boolean =
            env.keys.any { it.endsWith("_proxy", ignoreCase = true) }

        internal fun hasGradleProxyOpt(gradleOpts: String): Boolean =
            gradleOpts.isNotEmpty() && GRADLE_PROXY_OPT_REGEX.containsMatchIn(gradleOpts)

        internal fun formatProxyUrl(proxy: Proxy): String? {
            val addr = proxy.address() as? InetSocketAddress ?: return null
            val scheme = when (proxy.type()) {
                Proxy.Type.HTTP -> "http"
                Proxy.Type.SOCKS -> "socks5h"
                else -> return null
            }
            val rawHost = addr.hostString.trim()
            if (rawHost.isEmpty() || addr.port !in 1..65535) return null
            val host = if (':' in rawHost && !rawHost.startsWith("[")) "[$rawHost]" else rawHost
            return "$scheme://$host:${addr.port}"
        }

        internal fun buildNoProxy(proxyOverride: String?): String {
            val entries = LinkedHashSet<String>(DEFAULT_NO_PROXY)
            if (!proxyOverride.isNullOrBlank()) {
                for (raw in proxyOverride.split(';')) {
                    val converted = convertOverrideForNoProxy(raw) ?: continue
                    entries.add(converted)
                }
            }
            return entries.joinToString(",")
        }

        internal fun buildJavaNonProxyHosts(proxyOverride: String?): String {
            val entries = LinkedHashSet<String>(DEFAULT_JAVA_NON_PROXY_HOSTS)
            if (!proxyOverride.isNullOrBlank()) {
                for (raw in proxyOverride.split(';')) {
                    val converted = convertOverrideForJava(raw) ?: continue
                    entries.add(converted)
                }
            }
            return entries.joinToString("|")
        }

        internal fun buildGradleProxyOpts(
            httpProxy: Proxy?,
            httpsProxy: Proxy?,
            socksProxy: Proxy?,
            proxyOverride: String?,
        ): String? {
            val parts = ArrayList<String>(6)
            val httpAddr = httpProxy?.takeIf { it.type() == Proxy.Type.HTTP }?.address() as? InetSocketAddress
            val httpsAddr = httpsProxy?.takeIf { it.type() == Proxy.Type.HTTP }?.address() as? InetSocketAddress
            if (httpAddr != null && isSafeGradleHost(httpAddr.hostString)) {
                parts += "-Dhttp.proxyHost=${httpAddr.hostString}"
                parts += "-Dhttp.proxyPort=${httpAddr.port}"
            }
            if (httpsAddr != null && isSafeGradleHost(httpsAddr.hostString)) {
                parts += "-Dhttps.proxyHost=${httpsAddr.hostString}"
                parts += "-Dhttps.proxyPort=${httpsAddr.port}"
            }
            if (parts.isNotEmpty()) {
                parts += "\"-Dhttp.nonProxyHosts=${buildJavaNonProxyHosts(proxyOverride)}\""
                return parts.joinToString(" ")
            }
            val socksAddr = socksProxy?.takeIf { it.type() == Proxy.Type.SOCKS }?.address() as? InetSocketAddress
            if (socksAddr != null && isSafeGradleHost(socksAddr.hostString)) {
                parts += "-DsocksProxyHost=${socksAddr.hostString}"
                parts += "-DsocksProxyPort=${socksAddr.port}"
                parts += "\"-DsocksNonProxyHosts=${buildJavaNonProxyHosts(proxyOverride)}\""
                return parts.joinToString(" ")
            }
            return null
        }

        private fun isSafeGradleHost(host: String): Boolean =
            host.isNotEmpty() && host.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it in ".-_:" }

        private fun convertOverrideForNoProxy(raw: String): String? {
            val entry = raw.trim().lowercase(Locale.ROOT)
            if (entry.isEmpty() || entry == "<local>") return null
            if ("://" in entry) return null
            if (entry.any { it.isWhitespace() || it == ',' || it == '"' || it == '\'' || it.isISOControl() }) return null
            if (entry == "*") return "*"

            // Bracketed IPv6, with or without :port
            if (entry.startsWith("[")) {
                val close = entry.indexOf(']')
                if (close <= 1) return null
                val ip6 = entry.substring(1, close)
                if (DesktopProxySelector.parseIpv6(ip6) == null) return null
                val rest = entry.substring(close + 1)
                return when {
                    rest.isEmpty() -> ip6
                    rest.startsWith(":") -> {
                        val port = rest.substring(1).toIntOrNull() ?: return null
                        if (port !in 1..65535) null else "[$ip6]:$port"
                    }
                    else -> null
                }
            }

            // Bare IPv6 or IPv6 CIDR (more than one colon)
            val firstColon = entry.indexOf(':')
            val lastColon = entry.lastIndexOf(':')
            if (firstColon >= 0 && firstColon != lastColon) {
                val slash = entry.indexOf('/')
                if (slash > 0) {
                    val net = entry.substring(0, slash)
                    val prefix = entry.substring(slash + 1).toIntOrNull() ?: return null
                    if (prefix !in 0..128 || DesktopProxySelector.parseIpv6(net) == null) return null
                    return "$net/$prefix"
                }
                return if (DesktopProxySelector.parseIpv6(entry) != null) entry else null
            }

            // Optional :port on IPv4 or hostname
            val hostPart: String
            val portPart: Int?
            if (firstColon > 0) {
                val port = entry.substring(firstColon + 1).toIntOrNull() ?: return null
                if (port !in 1..65535) return null
                hostPart = entry.substring(0, firstColon).trimEnd('.')
                portPart = port
            } else if (firstColon == 0) {
                return null
            } else {
                hostPart = entry.trimEnd('.')
                portPart = null
            }
            if (hostPart.isEmpty()) return null

            // Explicit IPv4 CIDR
            if ('/' in hostPart) {
                if (portPart != null) return null
                val slash = hostPart.indexOf('/')
                val net = hostPart.substring(0, slash)
                val prefix = hostPart.substring(slash + 1).toIntOrNull() ?: return null
                val ip = DesktopProxySelector.parseIpv4(net) ?: return null
                if (prefix !in 0..32) return null
                val cidr = "$net/$prefix"
                return if (isCoveredByDefaultIpv4Cidr(ip, prefix)) null else cidr
            }

            // Wildcards: *.domain -> .domain, or IPv4 prefix wildcard a.* / a.b.* / a.b.c.* -> CIDR
            if ('*' in hostPart) {
                if (hostPart.startsWith("*.") && '*' !in hostPart.substring(2)) {
                    val domain = hostPart.substring(1) // keeps leading '.'
                    if (domain.length <= 1 || domain == "..") return null
                    return if (portPart != null) "$domain:$portPart" else domain
                }
                if (portPart == null && hostPart.endsWith(".*") && '*' !in hostPart.dropLast(2)) {
                    val cidr = ipv4PrefixWildcardToCidr(hostPart.dropLast(2)) ?: return null
                    val slash = cidr.indexOf('/')
                    val ip = DesktopProxySelector.parseIpv4(cidr.substring(0, slash)) ?: return null
                    val prefix = cidr.substring(slash + 1).toInt()
                    return if (isCoveredByDefaultIpv4Cidr(ip, prefix)) null else cidr
                }
                return null
            }

            return if (portPart != null) "$hostPart:$portPart" else hostPart
        }

        private fun ipv4PrefixWildcardToCidr(prefixPart: String): String? {
            val parts = prefixPart.split('.')
            if (parts.size !in 1..3) return null
            val octets = IntArray(4)
            for (i in parts.indices) {
                val p = parts[i]
                if (p.isEmpty() || p.length > 3 || !p.all { it in '0'..'9' }) return null
                val v = p.toIntOrNull() ?: return null
                if (v !in 0..255) return null
                octets[i] = v
            }
            val prefixLen = parts.size * 8
            return "${octets[0]}.${octets[1]}.${octets[2]}.${octets[3]}/$prefixLen"
        }

        private fun isCoveredByDefaultIpv4Cidr(ip: IntArray, prefix: Int): Boolean {
            val bits = (ip[0] shl 24) or (ip[1] shl 16) or (ip[2] shl 8) or ip[3]
            return DEFAULT_IPV4_CIDRS.any { (netBits, defaultPrefix, mask) ->
                prefix >= defaultPrefix && (bits and mask) == netBits
            }
        }

        private fun convertOverrideForJava(raw: String): String? {
            val entry = raw.trim().lowercase(Locale.ROOT)
            if (entry.isEmpty() || entry == "<local>") return null
            if ("://" in entry || '/' in entry) return null
            if (entry == "*") return "*"
            if (!entry.all { it in 'a'..'z' || it in '0'..'9' || it in ".*:[]-" }) return null

            if (entry.startsWith("[")) {
                if (!entry.endsWith("]") || entry.length <= 2) return null
                val ip6 = entry.substring(1, entry.length - 1)
                return if (DesktopProxySelector.parseIpv6(ip6) != null) entry else null
            }

            val firstColon = entry.indexOf(':')
            val lastColon = entry.lastIndexOf(':')
            if (firstColon >= 0) {
                // Bare IPv6 -> bracket it; host:port -> not supported by Java nonProxyHosts
                if (firstColon == lastColon) return null
                return if (DesktopProxySelector.parseIpv6(entry) != null) "[$entry]" else null
            }

            val clean = entry.trimEnd('.')
            if (clean.isEmpty() || clean == "127.0.0.1") return null
            return if (clean.startsWith(".")) "*$clean" else clean
        }

        /**
         * Short direct TCP connect probe (bypassing [ProxySelector.getDefault] via [Proxy.NO_PROXY]).
         * Bounds total wall time (including DNS for non-literal hosts) to [timeoutMs].
         */
        internal fun tcpConnectReachable(host: String, port: Int, timeoutMs: Int): Boolean {
            if (host.isBlank() || port !in 1..65535 || timeoutMs <= 0) return false
            val isLiteralOrLocalhost = host.equals("localhost", ignoreCase = true) ||
                DesktopProxySelector.parseIpv4(host) != null ||
                DesktopProxySelector.parseIpv6(host) != null
            if (isLiteralOrLocalhost) {
                return runCatching {
                    Socket(Proxy.NO_PROXY).use { socket ->
                        socket.connect(InetSocketAddress(host, port), timeoutMs)
                        true
                    }
                }.getOrDefault(false)
            }
            val socket = Socket(Proxy.NO_PROXY)
            val done = CompletableFuture<Boolean>()
            val worker = Thread({
                try {
                    socket.use { s ->
                        s.connect(InetSocketAddress(host, port), timeoutMs)
                        done.complete(true)
                    }
                } catch (_: Throwable) {
                    done.complete(false)
                }
            }, "leash-proxy-probe").apply { isDaemon = true }
            worker.start()
            return try {
                done.get(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
            } catch (_: Throwable) {
                runCatching { socket.close() }
                false
            }
        }
    }
}
