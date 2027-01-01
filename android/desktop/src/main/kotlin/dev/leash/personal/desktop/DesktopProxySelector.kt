package dev.leash.personal.desktop

import com.sun.jna.platform.win32.Advapi32Util
import com.sun.jna.platform.win32.WinNT
import com.sun.jna.platform.win32.WinReg
import java.io.IOException
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.Proxy
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.SocketTimeoutException
import java.net.URI
import java.net.UnknownHostException
import java.nio.channels.UnresolvedAddressException
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/** Snapshot of Windows' current-user Internet Settings proxy values. */
internal data class WindowsProxySettings(
    val enabled: Boolean,
    val proxyServer: String?,
    val proxyOverride: String?,
    val autoConfigUrl: String? = null,
)

/** Reads Windows system proxy settings; injected in tests so the PC's real settings are never modified. */
internal fun interface WindowsProxySettingsSource {
    fun read(): WindowsProxySettings?
}

/**
 * Reads `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings` directly through JNA
 * (one registry open per call, no subprocess). Returns null off Windows or if the key cannot be opened.
 */
internal object RegistryWindowsProxySettingsSource : WindowsProxySettingsSource {
    private const val INTERNET_SETTINGS = "Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings"
    private val onWindows = System.getProperty("os.name").orEmpty().startsWith("Windows", ignoreCase = true)

    override fun read(): WindowsProxySettings? {
        if (!onWindows) return null
        val keyRef = runCatching {
            Advapi32Util.registryGetKey(WinReg.HKEY_CURRENT_USER, INTERNET_SETTINGS, WinNT.KEY_READ)
        }.getOrNull() ?: return null
        val hkey = keyRef.value ?: return null
        return try {
            val enabled = (runCatching { Advapi32Util.registryGetIntValue(hkey, "ProxyEnable") }.getOrNull() ?: 0) != 0
            val server = if (enabled) runCatching { Advapi32Util.registryGetStringValue(hkey, "ProxyServer") }.getOrNull() else null
            val override = if (enabled) runCatching { Advapi32Util.registryGetStringValue(hkey, "ProxyOverride") }.getOrNull() else null
            val pacUrl = runCatching { Advapi32Util.registryGetStringValue(hkey, "AutoConfigURL") }.getOrNull()
            WindowsProxySettings(
                enabled = enabled,
                proxyServer = server?.takeIf { it.isNotBlank() },
                proxyOverride = override?.takeIf { it.isNotBlank() },
                autoConfigUrl = pacUrl?.takeIf { it.isNotBlank() },
            )
        } finally {
            runCatching { Advapi32Util.registryCloseKey(hkey) }
        }
    }
}

/**
 * Desktop [ProxySelector] that follows Windows' system proxy settings (manual HTTP/HTTPS/SOCKS and PAC via JDK's
 * WinHTTP-backed `DefaultProxySelector`), falling back to `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY` + `NO_PROXY`
 * environment variables when no Windows proxy is configured.
 *
 * Local, private, link-local, Tailscale (`100.64/10`, `fd7a:115c:a1e0::/48`, `*.ts.net`), `*.local`, and single-label
 * hostnames always go direct without any DNS lookup or registry/PAC cost. Proxy endpoints are returned unresolved and
 * followed by [Proxy.NO_PROXY] so a dead proxy fails over cleanly to direct.
 */
internal class DesktopProxySelector(
    private val windows: WindowsProxySettingsSource = RegistryWindowsProxySettingsSource,
    private val env: (String) -> String? = System::getenv,
    private val pacFallback: ProxySelector? = null,
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000L },
    private val deadProxyCooldownMs: Long = DEFAULT_DEAD_COOLDOWN_MS,
    private val log: (String) -> Unit = { System.err.println(it) },
) : ProxySelector() {

    private val deadProxies = ConcurrentHashMap<String, Long>()
    @Volatile private var lastSettingsKey: String? = null
    @Volatile private var lastLoggedChoice: String? = null

    override fun select(uri: URI?): List<Proxy> {
        if (uri == null) throw IllegalArgumentException("URI can't be null.")
        val scheme = normalizeScheme(uri.scheme) ?: return DIRECT_ONLY
        val host = extractNormalizedHost(uri) ?: return DIRECT_ONLY
        if (isAlwaysDirectHost(host)) return DIRECT_ONLY

        val port = effectivePort(uri, scheme)
        val win = runCatching { windows.read() }.getOrNull()

        // 1. Windows manual system proxy (ProxyEnable=1 + ProxyServer).
        if (win != null && win.enabled && !win.proxyServer.isNullOrBlank()) {
            resetDeadIfSettingsChanged("win-manual:${win.proxyServer}")
            if (matchesWindowsOverride(win.proxyOverride, host, port, scheme)) return DIRECT_ONLY
            val proxy = parseWindowsProxyServer(win.proxyServer, scheme) ?: return DIRECT_ONLY
            return withFallbackAndLogging(proxy, source = "windows")
        }

        // 2. Windows PAC script (AutoConfigURL) via JDK's WinHTTP-backed DefaultProxySelector.
        if (win != null && !win.autoConfigUrl.isNullOrBlank()) {
            resetDeadIfSettingsChanged("win-pac:${win.autoConfigUrl}")
            val delegate = pacFallback ?: return DIRECT_ONLY
            val pacUri = toPacUri(uri, scheme)
            val fromJdk = runCatching { delegate.select(pacUri) }.getOrNull().orEmpty()
            val usable = fromJdk.filter { it.type() != Proxy.Type.DIRECT && !isProxyMarkedDead(it) }
            if (usable.isEmpty()) return DIRECT_ONLY
            logChoiceOnce("windows-pac", usable.first())
            return usable + Proxy.NO_PROXY
        }

        // 3. Environment variables (HTTPS_PROXY / HTTP_PROXY / ALL_PROXY + NO_PROXY).
        val rawEnvProxy = selectEnvProxyValue(scheme)
        if (!rawEnvProxy.isNullOrBlank()) {
            resetDeadIfSettingsChanged("env:${getEnv("HTTPS_PROXY").orEmpty()}|${getEnv("HTTP_PROXY").orEmpty()}|${getEnv("ALL_PROXY").orEmpty()}")
            val noProxy = getEnv("NO_PROXY")
            if (matchesNoProxy(noProxy, host, port)) return DIRECT_ONLY
            val proxy = parseProxyEndpoint(rawEnvProxy, defaultType = Proxy.Type.HTTP) ?: return DIRECT_ONLY
            return withFallbackAndLogging(proxy, source = "env")
        }

        resetDeadIfSettingsChanged("direct")
        logDirectOnce()
        return DIRECT_ONLY
    }

    override fun connectFailed(uri: URI?, sa: SocketAddress?, ioe: IOException?) {
        if (uri == null || sa == null || ioe == null) {
            throw IllegalArgumentException("Arguments can't be null.")
        }
        val addr = sa as? InetSocketAddress ?: return
        if (!isProxyUnreachable(ioe)) return
        val key = proxyKey(addr)
        deadProxies[key] = nowMs() + deadProxyCooldownMs
        log("Leash proxy unreachable (${addr.hostString}:${addr.port}), falling back to direct for ${deadProxyCooldownMs / 1000}s")
    }

    private fun withFallbackAndLogging(proxy: Proxy, source: String): List<Proxy> {
        if (isProxyMarkedDead(proxy)) return DIRECT_ONLY
        logChoiceOnce(source, proxy)
        return listOf(proxy, Proxy.NO_PROXY)
    }

    private fun resetDeadIfSettingsChanged(key: String) {
        val prev = lastSettingsKey
        if (prev != key) {
            lastSettingsKey = key
            deadProxies.clear()
        }
    }

    internal fun isProxyMarkedDead(host: String, port: Int): Boolean {
        val key = "${host.lowercase(Locale.ROOT)}:$port"
        val expiry = deadProxies[key] ?: return false
        if (nowMs() < expiry) return true
        deadProxies.remove(key, expiry)
        return false
    }

    private fun isProxyMarkedDead(proxy: Proxy): Boolean {
        val addr = proxy.address() as? InetSocketAddress ?: return false
        return isProxyMarkedDead(addr.hostString, addr.port)
    }

    private fun logChoiceOnce(source: String, proxy: Proxy) {
        val addr = proxy.address() as? InetSocketAddress ?: return
        // Log only proxy type and host:port (never raw URLs or credentials).
        val summary = "${proxy.type()} ${addr.hostString}:${addr.port} ($source)"
        if (lastLoggedChoice != summary) {
            lastLoggedChoice = summary
            log("Leash proxy: $summary")
        }
    }

    private fun logDirectOnce() {
        val prev = lastLoggedChoice
        if (prev != null && prev != "direct") {
            lastLoggedChoice = "direct"
            log("Leash proxy: direct")
        }
    }

    private fun selectEnvProxyValue(scheme: String): String? = when (scheme) {
        "https" -> getEnv("HTTPS_PROXY") ?: getEnv("ALL_PROXY")
        "http" -> getEnv("HTTP_PROXY") ?: getEnv("ALL_PROXY")
        "socks" -> getEnv("ALL_PROXY")
        else -> null
    }

    private fun getEnv(upperName: String): String? =
        env(upperName)?.takeIf { it.isNotBlank() }
            ?: env(upperName.lowercase(Locale.ROOT))?.takeIf { it.isNotBlank() }

    companion object {
        const val DEFAULT_DEAD_COOLDOWN_MS = 15_000L
        private val DIRECT_ONLY = listOf(Proxy.NO_PROXY)
        private val installLock = Any()

        /**
         * Installs [DesktopProxySelector] as the JVM default before the first network client is created.
         * Enables `java.net.useSystemProxies` first so JDK's captured default selector can evaluate Windows PAC scripts.
         */
        fun install() {
            synchronized(installLock) {
                if (ProxySelector.getDefault() is DesktopProxySelector) return
                if (System.getProperty("java.net.useSystemProxies") == null) {
                    System.setProperty("java.net.useSystemProxies", "true")
                }
                val jdkDefault = ProxySelector.getDefault()
                ProxySelector.setDefault(DesktopProxySelector(pacFallback = jdkDefault))
            }
        }

        internal fun isProxyUnreachable(t: Throwable?): Boolean {
            var cur = t
            val seen = HashSet<Throwable>(4)
            while (cur != null && seen.add(cur)) {
                if (cur is ConnectException ||
                    cur is NoRouteToHostException ||
                    cur is SocketTimeoutException ||
                    cur is UnknownHostException ||
                    cur is UnresolvedAddressException
                ) {
                    return true
                }
                cur = cur.cause
            }
            return false
        }

        private fun proxyKey(addr: InetSocketAddress): String =
            "${addr.hostString.lowercase(Locale.ROOT)}:${addr.port}"

        internal fun normalizeScheme(scheme: String?): String? = when (scheme?.lowercase(Locale.ROOT)) {
            "http", "ws" -> "http"
            "https", "wss" -> "https"
            "socket", "socks" -> "socks"
            else -> null
        }

        private fun toPacUri(uri: URI, normalizedScheme: String): URI {
            val raw = uri.scheme?.lowercase(Locale.ROOT)
            if (raw == "http" || raw == "https" || raw == "socket") return uri
            val target = if (normalizedScheme == "https") "https" else "http"
            return runCatching {
                URI(target, uri.rawUserInfo, uri.host, uri.port, uri.rawPath, uri.rawQuery, uri.rawFragment)
            }.getOrDefault(uri)
        }

        internal fun effectivePort(uri: URI, normalizedScheme: String): Int {
            if (uri.port > 0) return uri.port
            return when (normalizedScheme) {
                "https" -> 443
                "http" -> 80
                "socks" -> 1080
                else -> -1
            }
        }

        internal fun extractNormalizedHost(uri: URI): String? {
            var host = uri.host
            if (host.isNullOrEmpty()) {
                val auth = uri.rawAuthority ?: return null
                val afterUser = auth.substringAfterLast('@')
                host = if (afterUser.startsWith("[")) {
                    val close = afterUser.indexOf(']')
                    if (close > 1) afterUser.substring(1, close) else null
                } else {
                    afterUser.substringBefore(':')
                }
            }
            if (host.isNullOrBlank()) return null
            var h = host.trim()
            if (h.startsWith("[") && h.endsWith("]") && h.length > 2) {
                h = h.substring(1, h.length - 1)
            }
            val pct = h.indexOf('%')
            if (pct >= 0) h = h.substring(0, pct)
            h = h.trimEnd('.').lowercase(Locale.ROOT)
            return h.takeIf { it.isNotEmpty() }
        }

        /**
         * Hosts that must always connect directly without DNS resolution:
         * localhost, 127/8, ::1, 10/8, 172.16/12, 192.168/16, 169.254/16,
         * fe80::/10, fc00::/7, Tailscale (100.64/10, fd7a:115c:a1e0::/48, *.ts.net),
         * *.local, and plain single-label names without a dot.
         */
        internal fun isAlwaysDirectHost(normalizedHost: String): Boolean {
            if (normalizedHost.isEmpty()) return true

            val ipv4 = parseIpv4(normalizedHost)
            if (ipv4 != null) return isAlwaysDirectIpv4(ipv4)

            if (':' in normalizedHost) {
                val ipv6 = parseIpv6(normalizedHost)
                return ipv6 != null && isAlwaysDirectIpv6(ipv6)
            }

            if (normalizedHost == "localhost" || normalizedHost.endsWith(".localhost")) return true
            if ('.' !in normalizedHost) return true
            if (normalizedHost.endsWith(".local")) return true
            if (normalizedHost.endsWith(".ts.net")) return true
            return false
        }

        private fun isAlwaysDirectIpv4(ip: IntArray): Boolean {
            val a = ip[0]
            val b = ip[1]
            return a == 0 ||
                a == 127 ||
                a == 10 ||
                (a == 172 && b in 16..31) ||
                (a == 192 && b == 168) ||
                (a == 169 && b == 254) ||
                (a == 100 && b in 64..127)
        }

        private fun isAlwaysDirectIpv6(bytes: ByteArray): Boolean {
            // :: (unspecified) or ::1 (loopback)
            var prefixZero = true
            for (i in 0 until 15) {
                if (bytes[i].toInt() != 0) {
                    prefixZero = false
                    break
                }
            }
            if (prefixZero && (bytes[15].toInt() == 0 || bytes[15].toInt() == 1)) return true

            val b0 = bytes[0].toInt() and 0xFF
            val b1 = bytes[1].toInt() and 0xFF
            // fe80::/10 (link-local)
            if (b0 == 0xFE && (b1 and 0xC0) == 0x80) return true
            // fc00::/7 (ULA; includes Tailscale fd7a:115c:a1e0::/48)
            if ((b0 and 0xFE) == 0xFC) return true

            // IPv4-mapped IPv6 ::ffff:a.b.c.d
            var isMapped = true
            for (i in 0 until 10) {
                if (bytes[i].toInt() != 0) {
                    isMapped = false
                    break
                }
            }
            if (isMapped && (bytes[10].toInt() and 0xFF) == 0xFF && (bytes[11].toInt() and 0xFF) == 0xFF) {
                val mapped = intArrayOf(
                    bytes[12].toInt() and 0xFF,
                    bytes[13].toInt() and 0xFF,
                    bytes[14].toInt() and 0xFF,
                    bytes[15].toInt() and 0xFF,
                )
                return isAlwaysDirectIpv4(mapped)
            }
            return false
        }

        /** Pure IPv4 literal parser (a.b.c.d); never invokes DNS. */
        internal fun parseIpv4(host: String): IntArray? {
            val parts = host.split('.')
            if (parts.size != 4) return null
            val out = IntArray(4)
            for (i in 0 until 4) {
                val p = parts[i]
                if (p.isEmpty() || p.length > 3) return null
                var v = 0
                for (ch in p) {
                    if (ch !in '0'..'9') return null
                    v = v * 10 + (ch - '0')
                }
                if (v > 255) return null
                out[i] = v
            }
            return out
        }

        /** Pure RFC 4291 IPv6 literal parser (supports `::` and trailing embedded IPv4); never invokes DNS. */
        internal fun parseIpv6(raw: String): ByteArray? {
            val s = raw.trim().removePrefix("[").removeSuffix("]").substringBefore('%')
            if (s.isEmpty() || ':' !in s) return null
            val doubleColon = s.indexOf("::")
            if (doubleColon >= 0 && s.indexOf("::", doubleColon + 2) >= 0) return null

            fun parseGroups(segment: String, allowIpv4Tail: Boolean): List<Int>? {
                if (segment.isEmpty()) return emptyList()
                val tokens = segment.split(':')
                val groups = ArrayList<Int>(tokens.size + 1)
                for (idx in tokens.indices) {
                    val tok = tokens[idx]
                    if (tok.isEmpty()) return null
                    if ('.' in tok) {
                        if (!allowIpv4Tail || idx != tokens.lastIndex) return null
                        val v4 = parseIpv4(tok) ?: return null
                        groups.add((v4[0] shl 8) or v4[1])
                        groups.add((v4[2] shl 8) or v4[3])
                    } else {
                        if (tok.length > 4) return null
                        val v = tok.toIntOrNull(16) ?: return null
                        if (v !in 0..0xFFFF) return null
                        groups.add(v)
                    }
                }
                return groups
            }

            val allGroups: List<Int> = if (doubleColon >= 0) {
                val left = parseGroups(s.substring(0, doubleColon), allowIpv4Tail = false) ?: return null
                val right = parseGroups(s.substring(doubleColon + 2), allowIpv4Tail = true) ?: return null
                val missing = 8 - left.size - right.size
                if (missing < 1) return null
                ArrayList<Int>(8).apply {
                    addAll(left)
                    repeat(missing) { add(0) }
                    addAll(right)
                }
            } else {
                val groups = parseGroups(s, allowIpv4Tail = true) ?: return null
                if (groups.size != 8) return null
                groups
            }

            val bytes = ByteArray(16)
            for (i in 0 until 8) {
                bytes[i * 2] = ((allGroups[i] ushr 8) and 0xFF).toByte()
                bytes[i * 2 + 1] = (allGroups[i] and 0xFF).toByte()
            }
            return bytes
        }

        /** Parses Windows `ProxyServer` (global `host:port` or per-scheme `http=...;https=...;socks=...`). */
        internal fun parseWindowsProxyServer(raw: String, normalizedScheme: String): Proxy? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            if ('=' !in trimmed) {
                return parseProxyEndpoint(trimmed, defaultType = Proxy.Type.HTTP)
            }
            val map = LinkedHashMap<String, String>()
            for (part in trimmed.split(';', ' ', '\t')) {
                val eq = part.indexOf('=')
                if (eq <= 0) continue
                val key = part.substring(0, eq).trim().lowercase(Locale.ROOT)
                val value = part.substring(eq + 1).trim()
                if (key.isNotEmpty() && value.isNotEmpty()) map[key] = value
            }
            fun socksEntry(): Proxy? {
                val v = map["socks"] ?: map["socks5"] ?: map["socks5h"] ?: map["socks4"] ?: return null
                return parseProxyEndpoint(v, defaultType = Proxy.Type.SOCKS)
            }
            return when (normalizedScheme) {
                "http" -> map["http"]?.let { parseProxyEndpoint(it, defaultType = Proxy.Type.HTTP) } ?: socksEntry()
                "https" -> map["https"]?.let { parseProxyEndpoint(it, defaultType = Proxy.Type.HTTP) } ?: socksEntry()
                "socks" -> socksEntry()
                else -> null
            }
        }

        /**
         * Parses a single proxy endpoint (`127.0.0.1:7890`, `http://127.0.0.1:7890`, `socks5://[::1]:1080`,
         * `http://user:pass@host:port/`). Strips any credentials and returns an unresolved [InetSocketAddress].
         */
        internal fun parseProxyEndpoint(raw: String, defaultType: Proxy.Type): Proxy? {
            var s = raw.trim()
            if (s.isEmpty()) return null

            var type = defaultType
            var explicitScheme: String? = null
            val schemeSep = s.indexOf("://")
            if (schemeSep > 0) {
                explicitScheme = s.substring(0, schemeSep).trim().lowercase(Locale.ROOT)
                s = s.substring(schemeSep + 3)
                type = when (explicitScheme) {
                    "http", "https" -> Proxy.Type.HTTP
                    "socks", "socks4", "socks4a", "socks5", "socks5h" -> Proxy.Type.SOCKS
                    else -> return null
                }
            }

            // Drop path/query/fragment.
            val slash = s.indexOfAny(charArrayOf('/', '?', '#'))
            if (slash >= 0) s = s.substring(0, slash)

            // Strip any embedded userinfo (never stored or logged).
            val at = s.lastIndexOf('@')
            if (at >= 0) s = s.substring(at + 1)

            s = s.trim()
            if (s.isEmpty()) return null

            val host: String
            val portStr: String?
            if (s.startsWith("[")) {
                val close = s.indexOf(']')
                if (close <= 1) return null
                host = s.substring(1, close).trim()
                val rest = s.substring(close + 1)
                portStr = when {
                    rest.isEmpty() -> null
                    rest.startsWith(":") -> rest.substring(1)
                    else -> return null
                }
            } else {
                val firstColon = s.indexOf(':')
                val lastColon = s.lastIndexOf(':')
                if (firstColon > 0 && firstColon == lastColon) {
                    host = s.substring(0, lastColon).trim()
                    portStr = s.substring(lastColon + 1).trim()
                } else if (firstColon < 0) {
                    host = s
                    portStr = null
                } else {
                    // Bare IPv6 without brackets and without port.
                    host = s
                    portStr = null
                }
            }

            if (host.isEmpty()) return null
            val port = if (portStr != null) {
                val p = portStr.toIntOrNull() ?: return null
                if (p !in 1..65535) return null
                p
            } else {
                when {
                    type == Proxy.Type.SOCKS -> 1080
                    explicitScheme == "https" -> 443
                    else -> 80
                }
            }
            return Proxy(type, InetSocketAddress.createUnresolved(host, port))
        }

        /** Matches Windows `ProxyOverride` (`;`-separated, `*` wildcards, `<local>`, optional scheme and `:port`). */
        internal fun matchesWindowsOverride(override: String?, host: String, port: Int, normalizedScheme: String): Boolean {
            if (override.isNullOrBlank()) return false
            for (rawEntry in override.split(';')) {
                var entry = rawEntry.trim().lowercase(Locale.ROOT)
                if (entry.isEmpty()) continue
                if (entry == "<local>") {
                    if ('.' !in host && ':' !in host) return true
                    continue
                }
                val schemeSep = entry.indexOf("://")
                if (schemeSep > 0) {
                    val entryScheme = normalizeScheme(entry.substring(0, schemeSep)) ?: continue
                    if (entryScheme != normalizedScheme) continue
                    entry = entry.substring(schemeSep + 3)
                }
                val (patternHost, entryPort) = splitHostPortPattern(entry) ?: continue
                if (entryPort != null && entryPort != port) continue
                val cleanPattern = patternHost.trimEnd('.')
                if (cleanPattern.isNotEmpty() && wildcardMatches(cleanPattern, host)) return true
            }
            return false
        }

        /** Matches standard `NO_PROXY` / `no_proxy` (comma-separated domains, leading `.`, `*`, `:port`, CIDR). */
        internal fun matchesNoProxy(noProxy: String?, host: String, port: Int): Boolean {
            if (noProxy.isNullOrBlank()) return false
            val hostIpv4 = parseIpv4(host)
            val hostIpv6 = if (hostIpv4 == null && ':' in host) parseIpv6(host) else null
            for (rawEntry in noProxy.split(',')) {
                val entry = rawEntry.trim().lowercase(Locale.ROOT)
                if (entry.isEmpty()) continue
                if (entry == "*") return true
                if ('/' in entry) {
                    if (matchesCidr(entry, hostIpv4, hostIpv6)) return true
                    continue
                }
                val (patternHost, entryPort) = splitHostPortPattern(entry) ?: continue
                if (entryPort != null && entryPort != port) continue
                val clean = patternHost.trimEnd('.')
                if (clean.isEmpty()) continue
                if ('*' in clean) {
                    if (wildcardMatches(clean, host)) return true
                    continue
                }
                val domain = clean.removePrefix(".")
                if (domain.isEmpty()) continue
                if (host == domain || host.endsWith(".$domain")) return true
            }
            return false
        }

        private fun splitHostPortPattern(entry: String): Pair<String, Int?>? {
            if (entry.startsWith("[")) {
                val close = entry.indexOf(']')
                if (close <= 1) return null
                val host = entry.substring(1, close)
                val rest = entry.substring(close + 1)
                return when {
                    rest.isEmpty() -> host to null
                    rest.startsWith(":") -> {
                        val p = rest.substring(1).toIntOrNull() ?: return null
                        host to p
                    }
                    else -> null
                }
            }
            val firstColon = entry.indexOf(':')
            val lastColon = entry.lastIndexOf(':')
            if (firstColon > 0 && firstColon == lastColon) {
                val maybePort = entry.substring(lastColon + 1).toIntOrNull()
                if (maybePort != null) return entry.substring(0, lastColon) to maybePort
            }
            return entry to null
        }

        private fun matchesCidr(cidr: String, hostIpv4: IntArray?, hostIpv6: ByteArray?): Boolean {
            val slash = cidr.indexOf('/')
            if (slash <= 0 || slash == cidr.lastIndex) return false
            val prefix = cidr.substring(slash + 1).toIntOrNull() ?: return false
            val net = cidr.substring(0, slash)
            if (hostIpv4 != null) {
                val netV4 = parseIpv4(net) ?: return false
                if (prefix !in 0..32) return false
                val hostBits = (hostIpv4[0] shl 24) or (hostIpv4[1] shl 16) or (hostIpv4[2] shl 8) or hostIpv4[3]
                val netBits = (netV4[0] shl 24) or (netV4[1] shl 16) or (netV4[2] shl 8) or netV4[3]
                val mask = if (prefix == 0) 0 else (-1 shl (32 - prefix))
                return (hostBits and mask) == (netBits and mask)
            }
            if (hostIpv6 != null) {
                val netV6 = parseIpv6(net) ?: return false
                if (prefix !in 0..128) return false
                val fullBytes = prefix / 8
                val remBits = prefix % 8
                for (i in 0 until fullBytes) {
                    if (hostIpv6[i] != netV6[i]) return false
                }
                if (remBits > 0) {
                    val mask = (0xFF shl (8 - remBits)) and 0xFF
                    if ((hostIpv6[fullBytes].toInt() and mask) != (netV6[fullBytes].toInt() and mask)) return false
                }
                return true
            }
            return false
        }

        /** Linear-time `*` wildcard matching without regex compilation. */
        internal fun wildcardMatches(pattern: String, text: String): Boolean {
            var p = 0
            var t = 0
            var starIdx = -1
            var matchIdx = 0
            while (t < text.length) {
                when {
                    p < pattern.length && pattern[p] == text[t] -> {
                        p++
                        t++
                    }
                    p < pattern.length && pattern[p] == '*' -> {
                        starIdx = p++
                        matchIdx = t
                    }
                    starIdx != -1 -> {
                        p = starIdx + 1
                        t = ++matchIdx
                    }
                    else -> return false
                }
            }
            while (p < pattern.length && pattern[p] == '*') p++
            return p == pattern.length
        }
    }
}
