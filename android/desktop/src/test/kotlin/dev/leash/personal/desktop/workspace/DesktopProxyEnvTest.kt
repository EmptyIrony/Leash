package dev.leash.personal.desktop.workspace

import dev.leash.personal.desktop.DesktopProxySelector
import dev.leash.personal.desktop.WindowsProxySettings
import dev.leash.personal.desktop.WindowsProxySettingsSource
import dev.leash.personal.desktop.workspace.ToolCalls.bashArgs
import java.io.File
import java.net.ConnectException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.URI
import java.nio.file.Files
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeFalse
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * Unit and real-command integration tests for [DesktopProxyEnv] and its wiring in [DesktopLocalProcess].
 * Never alters Windows' real proxy settings.
 */
class DesktopProxyEnvTest {
    private val folder = Files.createTempDirectory("leash-proxy-env-").toRealPath()

    @After fun tearDown() {
        folder.toFile().deleteRecursively()
    }

    private fun withProxyEnv(proxyEnv: DesktopProxyEnv, block: () -> Unit) {
        val previous = DesktopLocalProcess.proxyEnv
        DesktopLocalProcess.proxyEnv = proxyEnv
        try {
            block()
        } finally {
            DesktopLocalProcess.proxyEnv = previous
        }
    }

    private fun bashShell(): String {
        val shell = DesktopLocalShell.shell("git-bash")
        assumeTrue("needs Git Bash or POSIX sh", shell.kind == DesktopLocalShell.Kind.Posix)
        return if (File.separatorChar == '\\') "git-bash" else "bash"
    }

    /** Minimal local HTTP counting proxy on 127.0.0.1 for real CLI integration tests. */
    private class CountingProxy(private val body: String = "proxy-ok") : AutoCloseable {
        val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        val port: Int = server.localPort
        val requestLines = CopyOnWriteArrayList<String>()
        @Volatile private var closed = false

        init {
            thread(isDaemon = true, name = "test-counting-proxy-$port") {
                while (!closed) {
                    val sock = runCatching { server.accept() }.getOrNull() ?: break
                    thread(isDaemon = true) {
                        sock.use { s ->
                            s.soTimeout = 3000
                            val buf = ByteArray(4096)
                            val n = runCatching { s.getInputStream().read(buf) }.getOrDefault(-1)
                            if (n > 0) {
                                val firstLine = String(buf, 0, n, Charsets.UTF_8).lineSequence().firstOrNull().orEmpty()
                                requestLines += firstLine
                                val bytes = body.toByteArray(Charsets.UTF_8)
                                val resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n"
                                runCatching {
                                    s.getOutputStream().write(resp.toByteArray(Charsets.UTF_8))
                                    s.getOutputStream().write(bytes)
                                    s.getOutputStream().flush()
                                }
                            }
                        }
                    }
                }
            }
        }

        override fun close() {
            closed = true
            runCatching { server.close() }
        }
    }

    // -------------------------------------------------------------------------
    // Unit tests: settings -> environment mapping (all cases)
    // -------------------------------------------------------------------------

    @Test fun manualGlobalHttpProxySetsLowercaseEnvNoProxyAndGradleOpts() {
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null)
            },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ -> true },
        )
        val env = linkedMapOf("PATH" to "C:\\Windows")
        proxyEnv.applyTo(env)

        assertEquals("http://127.0.0.1:7890", env["http_proxy"])
        assertEquals("http://127.0.0.1:7890", env["https_proxy"])
        assertNull(env["all_proxy"])
        assertNull(env["HTTP_PROXY"])

        val noProxy = env["no_proxy"]!!.split(',')
        for (expected in listOf("localhost", "127.0.0.1", "::1", ".local", ".ts.net", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10", "fe80::/10", "fc00::/7")) {
            assertTrue("no_proxy missing $expected: $noProxy", expected in noProxy)
        }

        val gradleOpts = env["GRADLE_OPTS"]!!
        assertTrue(gradleOpts, "-Dhttp.proxyHost=127.0.0.1" in gradleOpts)
        assertTrue(gradleOpts, "-Dhttp.proxyPort=7890" in gradleOpts)
        assertTrue(gradleOpts, "-Dhttps.proxyHost=127.0.0.1" in gradleOpts)
        assertTrue(gradleOpts, "-Dhttps.proxyPort=7890" in gradleOpts)
        assertTrue(gradleOpts, "\"-Dhttp.nonProxyHosts=" in gradleOpts)
        assertTrue(gradleOpts, "localhost|127.*|[::1]|*.local|*.ts.net|10.*|192.168.*|169.254.*" in gradleOpts)
    }

    @Test fun perSchemeHttpHttpsAndSocksProxySetsMatchingVars() {
        fun apply(server: String): Map<String, String> {
            val proxyEnv = DesktopProxyEnv(
                windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = true, proxyServer = server, proxyOverride = null) },
                isKnownDead = { _, _ -> false },
                tcpProbe = { _, _ -> true },
            )
            return linkedMapOf<String, String>().also(proxyEnv::applyTo)
        }

        val allThree = apply("http=127.0.0.1:8080;https=127.0.0.1:8443;socks=127.0.0.1:1080")
        assertEquals("http://127.0.0.1:8080", allThree["http_proxy"])
        assertEquals("http://127.0.0.1:8443", allThree["https_proxy"])
        assertEquals("socks5h://127.0.0.1:1080", allThree["all_proxy"])
        assertTrue("-Dhttp.proxyPort=8080" in allThree["GRADLE_OPTS"]!!)
        assertTrue("-Dhttps.proxyPort=8443" in allThree["GRADLE_OPTS"]!!)
        assertFalse("HTTP/HTTPS present -> should not emit socksProxyHost", "socksProxyHost" in allThree["GRADLE_OPTS"]!!)

        val httpOnly = apply("http=127.0.0.1:8080")
        assertEquals("http://127.0.0.1:8080", httpOnly["http_proxy"])
        assertNull(httpOnly["https_proxy"])
        assertNull(httpOnly["all_proxy"])
        assertTrue("-Dhttp.proxyPort=8080" in httpOnly["GRADLE_OPTS"]!!)
        assertFalse("https.proxyHost" in httpOnly["GRADLE_OPTS"]!!)

        val httpsOnly = apply("https=127.0.0.1:8443")
        assertNull(httpsOnly["http_proxy"])
        assertEquals("http://127.0.0.1:8443", httpsOnly["https_proxy"])
        assertNull(httpsOnly["all_proxy"])
        assertFalse("http.proxyHost" in httpsOnly["GRADLE_OPTS"]!!)
        assertTrue("-Dhttps.proxyPort=8443" in httpsOnly["GRADLE_OPTS"]!!)

        val httpAndSocks = apply("http=127.0.0.1:8080;socks=127.0.0.1:1080")
        assertEquals("http://127.0.0.1:8080", httpAndSocks["http_proxy"])
        assertEquals("socks5h://127.0.0.1:1080", httpAndSocks["https_proxy"])
        assertEquals("socks5h://127.0.0.1:1080", httpAndSocks["all_proxy"])
        assertTrue("-Dhttp.proxyPort=8080" in httpAndSocks["GRADLE_OPTS"]!!)
        assertFalse("https.proxyHost" in httpAndSocks["GRADLE_OPTS"]!!)
    }

    @Test fun socksOnlyProxySetsSocks5hUrlsAllProxyAndGradleSocksOpts() {
        for (server in listOf("socks=127.0.0.1:1080", "socks5://127.0.0.1:1080")) {
            val proxyEnv = DesktopProxyEnv(
                windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = true, proxyServer = server, proxyOverride = null) },
                isKnownDead = { _, _ -> false },
                tcpProbe = { _, _ -> true },
            )
            val env = linkedMapOf<String, String>().also(proxyEnv::applyTo)
            assertEquals(server, "socks5h://127.0.0.1:1080", env["http_proxy"])
            assertEquals(server, "socks5h://127.0.0.1:1080", env["https_proxy"])
            assertEquals(server, "socks5h://127.0.0.1:1080", env["all_proxy"])
            val gradleOpts = env["GRADLE_OPTS"]!!
            assertTrue(gradleOpts, "-DsocksProxyHost=127.0.0.1" in gradleOpts)
            assertTrue(gradleOpts, "-DsocksProxyPort=1080" in gradleOpts)
            assertTrue(gradleOpts, "\"-DsocksNonProxyHosts=" in gradleOpts)
            assertFalse("http.proxyHost" in gradleOpts)
        }

        val ipv6 = DesktopProxyEnv(
            windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = true, proxyServer = "socks5://[::1]:1080", proxyOverride = null) },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ -> true },
        )
        val env6 = linkedMapOf<String, String>().also(ipv6::applyTo)
        assertEquals("socks5h://[::1]:1080", env6["all_proxy"])
    }

    @Test fun credentialsInProxyServerAreStrippedAndNeverEmitted() {
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(
                    enabled = true,
                    proxyServer = "http=alice:s3cr3t@127.0.0.1:8080;https=https://bob:pw@127.0.0.1:8443/;socks=carol:tok@127.0.0.1:1080",
                    proxyOverride = null,
                )
            },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ -> true },
        )
        val env = linkedMapOf<String, String>().also(proxyEnv::applyTo)
        assertEquals("http://127.0.0.1:8080", env["http_proxy"])
        assertEquals("http://127.0.0.1:8443", env["https_proxy"])
        assertEquals("socks5h://127.0.0.1:1080", env["all_proxy"])
        val allValues = env.values.joinToString(" ")
        for (secret in listOf("alice", "s3cr3t", "bob", "pw", "carol", "tok", "@")) {
            assertFalse("leaked '$secret' in $allValues", secret in allValues)
        }
    }

    @Test fun proxyOverrideEntriesAreTranslatedCleanlyForNoProxyAndJava() {
        val override = listOf(
            "localhost",
            "127.*",
            "10.*",
            "172.16.*",
            "172.31.*",
            "192.168.*",
            "*.local",
            "*.ts.net",
            "*.corp.example",
            ".partner.example",
            "api.internal:8443",
            "203.0.113.*",
            "198.51.100.0/24",
            "[fd00::1]",
            "<local>",
            "http://scheme-only.example",
            "foo*bar.example",
            "bad host",
        ).joinToString(";")

        val noProxy = DesktopProxyEnv.buildNoProxy(override).split(',')
        assertTrue("127.0.0.0/8" in noProxy)
        assertTrue(".corp.example" in noProxy)
        assertTrue(".partner.example" in noProxy)
        assertTrue("api.internal:8443" in noProxy)
        assertTrue("203.0.113.0/24" in noProxy)
        assertTrue("198.51.100.0/24" in noProxy)
        assertTrue("fd00::1" in noProxy)
        // Redundant private CIDRs and unexpressible entries are omitted
        assertFalse("172.16.0.0/16" in noProxy)
        assertFalse("172.31.0.0/16" in noProxy)
        assertFalse("<local>" in noProxy)
        assertFalse(noProxy.any { "scheme-only" in it })
        assertFalse(noProxy.any { "foo*bar" in it })
        assertFalse(noProxy.any { "bad host" in it })
        assertEquals("no duplicates", noProxy.distinct(), noProxy)

        val javaNonProxy = DesktopProxyEnv.buildJavaNonProxyHosts(override).split('|')
        assertTrue("*.corp.example" in javaNonProxy)
        assertTrue("*.partner.example" in javaNonProxy)
        assertTrue("203.0.113.*" in javaNonProxy)
        assertTrue("[fd00::1]" in javaNonProxy)
        assertFalse("<local>" in javaNonProxy)
        assertFalse(javaNonProxy.any { "scheme-only" in it })
        assertFalse(javaNonProxy.any { "api.internal:8443" in it })
        assertFalse(javaNonProxy.any { "198.51.100.0/24" in it })
        assertFalse(javaNonProxy.any { "bad host" in it })
        assertEquals("no duplicates", javaNonProxy.distinct(), javaNonProxy)
    }

    @Test fun existingUserProxyEnvVarOfEitherCaseWinsAndChangesNothing() {
        val reads = AtomicInteger(0)
        val probes = AtomicInteger(0)
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                reads.incrementAndGet()
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null)
            },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ ->
                probes.incrementAndGet()
                true
            },
        )
        val cases = listOf(
            "http_proxy" to "http://10.1.2.3:3128",
            "HTTP_PROXY" to "http://10.1.2.3:3128",
            "https_proxy" to "http://10.1.2.3:3128",
            "HTTPS_PROXY" to "http://10.1.2.3:3128",
            "all_proxy" to "socks5h://10.1.2.3:1080",
            "ALL_PROXY" to "socks5h://10.1.2.3:1080",
            "no_proxy" to "example.com",
            "NO_PROXY" to "example.com",
            "http_proxy" to "",
        )
        for ((k, v) in cases) {
            val env = linkedMapOf(k to v, "GRADLE_OPTS" to "-Xmx1g")
            val before = env.toMap()
            proxyEnv.applyTo(env)
            assertEquals("env must stay unchanged when $k=$v is set", before, env)
        }
        assertEquals("no registry reads when user proxy var exists", 0, reads.get())
        assertEquals("no probes when user proxy var exists", 0, probes.get())
    }

    @Test fun existingGradleOptsAreAppendedOrPreservedWhenUserConfiguredProxy() {
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null)
            },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ -> true },
        )

        // Existing non-proxy GRADLE_OPTS are preserved and proxy flags appended
        val withOther = linkedMapOf("GRADLE_OPTS" to "-Xmx2g -Dfile.encoding=UTF-8")
        proxyEnv.applyTo(withOther)
        assertTrue(withOther["GRADLE_OPTS"]!!.startsWith("-Xmx2g -Dfile.encoding=UTF-8 -Dhttp.proxyHost=127.0.0.1"))
        assertEquals("http://127.0.0.1:7890", withOther["http_proxy"])

        // Existing proxy flags in GRADLE_OPTS are left completely untouched
        for (existing in listOf(
            "-Dhttp.proxyHost=corp.proxy -Dhttp.proxyPort=8080",
            "-Xmx1g -Dhttps.proxyHost=corp.proxy",
            "-DsocksProxyHost=corp.socks",
            "-Djava.net.useSystemProxies=true",
        )) {
            val env = linkedMapOf("GRADLE_OPTS" to existing)
            proxyEnv.applyTo(env)
            assertEquals("existing GRADLE_OPTS must win: $existing", existing, env["GRADLE_OPTS"])
            assertEquals("non-Gradle tools still get http_proxy", "http://127.0.0.1:7890", env["http_proxy"])
        }
    }

    @Test fun systemProxyOffAndDynamicToggleTakeEffectPerCall() {
        val probes = AtomicInteger(0)
        val current = AtomicReference(WindowsProxySettings(enabled = false, proxyServer = "127.0.0.1:7890", proxyOverride = null))
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource { current.get() },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ ->
                probes.incrementAndGet()
                true
            },
        )

        // Proxy off: untouched and zero probes
        val env1 = linkedMapOf("FOO" to "bar")
        proxyEnv.applyTo(env1)
        assertEquals(mapOf("FOO" to "bar"), env1)
        assertEquals(0, probes.get())

        // Turn on
        current.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null))
        val env2 = linkedMapOf("FOO" to "bar")
        proxyEnv.applyTo(env2)
        assertEquals("http://127.0.0.1:7890", env2["http_proxy"])
        assertEquals(1, probes.get())

        // Change port -> takes effect on next call
        current.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7897", proxyOverride = null))
        val env3 = linkedMapOf("FOO" to "bar")
        proxyEnv.applyTo(env3)
        assertEquals("http://127.0.0.1:7897", env3["http_proxy"])
        assertEquals(2, probes.get())

        // Turn off again -> untouched on next call
        current.set(WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null))
        val env4 = linkedMapOf("FOO" to "bar")
        proxyEnv.applyTo(env4)
        assertEquals(mapOf("FOO" to "bar"), env4)
        assertEquals(2, probes.get())
    }

    @Test fun pacOnlySettingLeavesEnvironmentUntouched() {
        val probes = AtomicInteger(0)
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(
                    enabled = false,
                    proxyServer = null,
                    proxyOverride = null,
                    autoConfigUrl = "http://127.0.0.1/proxy.pac",
                )
            },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ ->
                probes.incrementAndGet()
                true
            },
        )
        val env = linkedMapOf("PATH" to "C:\\Windows")
        proxyEnv.applyTo(env)
        assertEquals(mapOf("PATH" to "C:\\Windows"), env)
        assertEquals(0, probes.get())
    }

    @Test fun deadProxyIsNotHandedOutAndProbeResultIsCachedForTtl() {
        val clock = AtomicLong(1_000L)
        val probes = AtomicInteger(0)
        var alive = false
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null)
            },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, _ ->
                probes.incrementAndGet()
                alive
            },
            nowMs = { clock.get() },
            probeCacheTtlMs = 5_000L,
        )

        // First call probes -> dead -> env untouched
        val env1 = linkedMapOf<String, String>()
        proxyEnv.applyTo(env1)
        assertTrue(env1.isEmpty())
        assertEquals(1, probes.get())

        // Second call within TTL uses cache -> still 1 probe, env untouched
        clock.addAndGet(2_000L)
        val env2 = linkedMapOf<String, String>()
        proxyEnv.applyTo(env2)
        assertTrue(env2.isEmpty())
        assertEquals(1, probes.get())

        // Proxy comes back alive; after TTL expires, re-probes and hands it out
        alive = true
        clock.addAndGet(4_000L)
        val env3 = linkedMapOf<String, String>()
        proxyEnv.applyTo(env3)
        assertEquals("http://127.0.0.1:7890", env3["http_proxy"])
        assertEquals(2, probes.get())
    }

    @Test fun deadProxyKnownToDesktopProxySelectorSkipsTcpProbe() {
        val clock = AtomicLong(10_000L)
        val selector = DesktopProxySelector(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null)
            },
            env = { null },
            nowMs = { clock.get() },
            deadProxyCooldownMs = 15_000L,
            log = {},
        )
        selector.connectFailed(
            URI("https://example.com"),
            InetSocketAddress.createUnresolved("127.0.0.1", 7890),
            ConnectException("Connection refused"),
        )
        assertTrue(selector.isProxyMarkedDead("127.0.0.1", 7890))

        val probes = AtomicInteger(0)
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null)
            },
            isKnownDead = { h, p -> selector.isProxyMarkedDead(h, p) },
            tcpProbe = { _, _ ->
                probes.incrementAndGet()
                true
            },
        )
        val env = linkedMapOf<String, String>()
        proxyEnv.applyTo(env)
        assertTrue("dead proxy in selector must not be handed out", env.isEmpty())
        assertEquals("selector knowledge avoids TCP probe", 0, probes.get())

        // Once selector cooldown expires, TCP probe runs and hands out live proxy
        clock.addAndGet(16_000L)
        proxyEnv.applyTo(env)
        assertEquals("http://127.0.0.1:7890", env["http_proxy"])
        assertEquals(1, probes.get())
    }

    @Test fun perSchemePartialDeadProxyOmitsOnlyDeadEndpoint() {
        val proxyEnv = DesktopProxyEnv(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(
                    enabled = true,
                    proxyServer = "http=127.0.0.1:8080;https=127.0.0.1:8080;socks=127.0.0.1:1080",
                    proxyOverride = null,
                )
            },
            isKnownDead = { _, _ -> false },
            tcpProbe = { _, port -> port == 8080 },
        )
        val env = linkedMapOf<String, String>().also(proxyEnv::applyTo)
        assertEquals("http://127.0.0.1:8080", env["http_proxy"])
        assertEquals("http://127.0.0.1:8080", env["https_proxy"])
        assertNull("dead socks endpoint omitted", env["all_proxy"])
    }

    @Test fun realTcpConnectProbeHandlesLiveAndClosedLoopbackWithinTimeout() {
        val server = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val port = server.localPort
        try {
            assertTrue("listening loopback port must be reachable", DesktopProxyEnv.tcpConnectReachable("127.0.0.1", port, 200))
        } finally {
            server.close()
        }
        val startedNs = System.nanoTime()
        assertFalse("closed loopback port must be unreachable", DesktopProxyEnv.tcpConnectReachable("127.0.0.1", port, 200))
        val elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedNs)
        assertTrue("dead proxy probe must return promptly (took ${elapsedMs}ms)", elapsedMs < 1_500L)
    }

    // -------------------------------------------------------------------------
    // Real integration tests through DesktopLocalShell & DesktopLocalMcpProcess
    // -------------------------------------------------------------------------

    @Test fun realDesktopLocalShellCurlUsesInjectedSystemProxyAndNotWhenOffOrDead() {
        assumeFalse("parent env already has *_proxy", DesktopProxyEnv.hasAnyProxyVar(System.getenv()))
        val shell = bashShell()

        CountingProxy("hello-via-proxy").use { proxy ->
            val current = AtomicReference(
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${proxy.port}", proxyOverride = null)
            )
            val proxyEnv = DesktopProxyEnv(
                windows = WindowsProxySettingsSource { current.get() },
                isKnownDead = { _, _ -> false },
            )
            withProxyEnv(proxyEnv) {
                // 1. Proxy ON: curl to a made-up .invalid host reaches our counting proxy cleanly
                val r1 = DesktopLocalShell.run(
                    DesktopLocalJobs.Job(),
                    bashArgs("curl -sS --max-time 5 http://leash-proxy-test.invalid/hello", 15_000, 100_000),
                    folder,
                    shell,
                )
                assertEquals("curl should succeed via proxy: ${r1.output}", 0, r1.exitCode)
                assertEquals("output must not include any proxy chatter", "hello-via-proxy", r1.output)
                assertTrue("proxy must receive curl request, got ${proxy.requestLines}", proxy.requestLines.any { it.startsWith("GET http://leash-proxy-test.invalid/hello ") })

                // 2. Proxy OFF: next command immediately drops proxy without restart
                proxy.requestLines.clear()
                current.set(WindowsProxySettings(enabled = false, proxyServer = "127.0.0.1:${proxy.port}", proxyOverride = null))
                val r2 = DesktopLocalShell.run(
                    DesktopLocalJobs.Job(),
                    bashArgs("curl -sS --max-time 3 http://leash-proxy-test.invalid/off", 15_000, 100_000),
                    folder,
                    shell,
                )
                assertNotEquals("curl to .invalid should fail with proxy off", 0, r2.exitCode)
                assertTrue("proxy must get 0 hits when off, got ${proxy.requestLines}", proxy.requestLines.isEmpty())

                // 3. ProxyOverride bypass: host listed in ProxyOverride goes into no_proxy and bypasses the proxy
                proxy.requestLines.clear()
                current.set(
                    WindowsProxySettings(
                        enabled = true,
                        proxyServer = "127.0.0.1:${proxy.port}",
                        proxyOverride = "*.leash-proxy-test.invalid;leash-proxy-test.invalid;<local>",
                    )
                )
                val rBypass = DesktopLocalShell.run(
                    DesktopLocalJobs.Job(),
                    bashArgs("curl -sS --max-time 3 http://leash-proxy-test.invalid/bypass", 15_000, 100_000),
                    folder,
                    shell,
                )
                assertNotEquals("bypassed .invalid host should not reach proxy", 0, rBypass.exitCode)
                assertTrue("proxy must get 0 hits for overridden host, got ${proxy.requestLines}", proxy.requestLines.isEmpty())

                // 4. Dead proxy (closed loopback port): env has no http_proxy handed out
                val deadPort = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
                current.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:$deadPort", proxyOverride = null))
                val r3 = DesktopLocalShell.run(
                    DesktopLocalJobs.Job(),
                    bashArgs("""printf '%s|%s' "${'$'}http_proxy" "${'$'}no_proxy"""", 15_000, 100_000),
                    folder,
                    shell,
                )
                assertEquals(0, r3.exitCode)
                assertEquals("dead proxy must not be handed out", "|", r3.output)
            }
        }
    }

    @Test fun realDesktopLocalShellGitLsRemoteUsesProxyAndRespectsGitConfigOverride() {
        assumeFalse("parent env already has *_proxy", DesktopProxyEnv.hasAnyProxyVar(System.getenv()))
        val shell = bashShell()

        CountingProxy("").use { sysProxy ->
            CountingProxy("").use { gitCfgProxy ->
                val proxyEnv = DesktopProxyEnv(
                    windows = WindowsProxySettingsSource {
                        WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${sysProxy.port}", proxyOverride = null)
                    },
                    isKnownDead = { _, _ -> false },
                )
                withProxyEnv(proxyEnv) {
                    // 1. git ls-remote over HTTP hits the injected system proxy
                    DesktopLocalShell.run(
                        DesktopLocalJobs.Job(),
                        bashArgs("git ls-remote http://leash-proxy-test.invalid/repo.git", 15_000, 100_000),
                        folder,
                        shell,
                    )
                    assertTrue(
                        "git ls-remote must hit counting proxy, got ${sysProxy.requestLines}",
                        sysProxy.requestLines.any { "leash-proxy-test.invalid/repo.git" in it },
                    )

                    // 2. Explicit git http.proxy config takes precedence over injected http_proxy
                    sysProxy.requestLines.clear()
                    DesktopLocalShell.run(
                        DesktopLocalJobs.Job(),
                        bashArgs("git -c http.proxy=http://127.0.0.1:${gitCfgProxy.port} ls-remote http://leash-proxy-test.invalid/override.git", 15_000, 100_000),
                        folder,
                        shell,
                    )
                    assertTrue("git config proxy must receive the request, got ${gitCfgProxy.requestLines}", gitCfgProxy.requestLines.any { "override.git" in it })
                    assertTrue("system proxy must not be used when git http.proxy is configured, got ${sysProxy.requestLines}", sysProxy.requestLines.isEmpty())
                }
            }
        }
    }

    @Test fun realDesktopLocalShellBackgroundAndMcpProcessReceiveProxyEnv() {
        assumeFalse("parent env already has *_proxy", DesktopProxyEnv.hasAnyProxyVar(System.getenv()))
        val shell = bashShell()

        CountingProxy("ok").use { proxy ->
            val expectedUrl = "http://127.0.0.1:${proxy.port}"
            val proxyEnv = DesktopProxyEnv(
                windows = WindowsProxySettingsSource {
                    WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${proxy.port}", proxyOverride = "*.corp.example")
                },
                isKnownDead = { _, _ -> false },
            )
            withProxyEnv(proxyEnv) {
                // Background command path (DesktopLocalShell.start)
                val bg = DesktopLocalShell.start(
                    """printf '%s|%s' "${'$'}http_proxy" "${'$'}https_proxy"""",
                    folder,
                    shell,
                    apart = true,
                )
                val bgOut = bg.inputStream.reader(Charsets.UTF_8).readText()
                assertEquals(0, bg.waitFor())
                assertEquals("$expectedUrl|$expectedUrl", bgOut)

                // Stdio MCP server path (DesktopLocalMcpProcess -> DesktopLocalProcess.configured)
                fun mcpEnv(extraEnv: Map<String, String>, http: String = "http_proxy"): List<String> {
                    val cfg = DesktopLocalMcpServerConfig(
                        id = "proxy-mcp",
                        name = "proxy-mcp",
                        command = FakeMcpServer.launcher,
                        args = FakeMcpServer.arguments("env", http, "https_proxy", "no_proxy", "GRADLE_OPTS"),
                        env = extraEnv,
                    )
                    val ans = DesktopLocalMcpProcess(cfg, 30_000, DesktopLocalJobs.Job())
                        .ask(listOf("""{"id":2}"""), 2, "tools/list")
                    return ans["result"]!!.jsonObject["content"]!!.jsonArray
                        .map { String(Base64.getDecoder().decode(it.jsonPrimitive.content), Charsets.UTF_8) }
                }

                val injected = mcpEnv(emptyMap())
                assertEquals(expectedUrl, injected[0])
                assertEquals(expectedUrl, injected[1])
                assertTrue(".corp.example" in injected[2])
                assertTrue("-Dhttp.proxyPort=${proxy.port}" in injected[3])

                // User-configured MCP env proxy wins over system proxy (asked for as it was set: outside Windows case counts)
                val overridden = mcpEnv(mapOf("HTTP_PROXY" to "http://127.0.0.1:9"), http = "HTTP_PROXY")
                assertEquals("http://127.0.0.1:9", overridden[0])
                assertEquals("", overridden[1])
                assertEquals("", overridden[2])
            }
        }
    }

    @Test fun realDesktopLocalShellGradleUsesGradleOptsAndRespectsGradleProperties() {
        assumeFalse("parent env already has *_proxy", DesktopProxyEnv.hasAnyProxyVar(System.getenv()))
        assumeTrue("Windows Gradle test", File.separatorChar == '\\')
        val gradleBat = File(System.getProperty("user.home"), ".gradle/wrapper/dists/gradle-9.4.1-bin")
            .walk().firstOrNull { it.name == "gradle.bat" }
        assumeTrue("cached gradle-9.4.1 required", gradleBat != null)

        val shell = bashShell()
        val gradleHome = folder.resolve("guser").toFile().apply { mkdirs() }
        val proj = folder.resolve("proj").toFile().apply { mkdirs() }
        File(proj, "settings.gradle").writeText("rootProject.name = 'proxy-probe'\n")
        File(proj, "build.gradle").writeText(
            """
            repositories {
                maven {
                    url = uri("http://leash-proxy-test.invalid/maven")
                    allowInsecureProtocol = true
                }
            }
            configurations { probeCfg }
            dependencies { probeCfg "com.example:nonexistent-proxy-test:1.0.0" }
            tasks.register("probeProxy") {
                doLast {
                    try { configurations.probeCfg.resolve() } catch (Exception ignored) {}
                }
            }
            """.trimIndent() + "\n"
        )

        val javaHome = File(System.getProperty("user.home"), ".jdks/azul-17.0.18")
            .takeIf { it.isDirectory }?.absolutePath ?: System.getProperty("java.home")
        val gCmd = "\"${gradleBat!!.absolutePath.replace('\\', '/')}\""
        val gHomeArg = "\"${gradleHome.absolutePath.replace('\\', '/')}\""
        val javaExport = "JAVA_HOME=\"${javaHome.replace('\\', '/')}\""

        CountingProxy("").use { sysProxy ->
            CountingProxy("").use { userPropProxy ->
                val proxyEnv = DesktopProxyEnv(
                    windows = WindowsProxySettingsSource {
                        WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${sysProxy.port}", proxyOverride = null)
                    },
                    isKnownDead = { _, _ -> false },
                )
                try {
                    withProxyEnv(proxyEnv) {
                        // 1. --no-daemon build hits the injected counting proxy
                        val rNoDaemon = DesktopLocalShell.run(
                            DesktopLocalJobs.Job(),
                            bashArgs("$javaExport $gCmd -g $gHomeArg --no-daemon probeProxy --console=plain", 90_000, 200_000),
                            proj.toPath(),
                            shell,
                        )
                        assertEquals("gradle --no-daemon failed: ${rNoDaemon.output}", 0, rNoDaemon.exitCode)
                        assertTrue("gradle --no-daemon must hit proxy, got ${sysProxy.requestLines}", sysProxy.requestLines.any { "nonexistent-proxy-test" in it })

                        // 2. --daemon build hits the injected counting proxy
                        sysProxy.requestLines.clear()
                        val rDaemon = DesktopLocalShell.run(
                            DesktopLocalJobs.Job(),
                            bashArgs("$javaExport $gCmd -g $gHomeArg --daemon probeProxy --console=plain", 90_000, 200_000),
                            proj.toPath(),
                            shell,
                        )
                        assertEquals("gradle --daemon failed: ${rDaemon.output}", 0, rDaemon.exitCode)
                        assertTrue("gradle --daemon must hit proxy, got ${sysProxy.requestLines}", sysProxy.requestLines.any { "nonexistent-proxy-test" in it })

                        // 3. User gradle.properties takes precedence over injected GRADLE_OPTS
                        sysProxy.requestLines.clear()
                        userPropProxy.requestLines.clear()
                        File(gradleHome, "gradle.properties").writeText(
                            "systemProp.http.proxyHost=127.0.0.1\nsystemProp.http.proxyPort=${userPropProxy.port}\n"
                        )
                        val rUserProp = DesktopLocalShell.run(
                            DesktopLocalJobs.Job(),
                            bashArgs("$javaExport $gCmd -g $gHomeArg --daemon probeProxy --console=plain", 90_000, 200_000),
                            proj.toPath(),
                            shell,
                        )
                        assertEquals("gradle with user gradle.properties failed: ${rUserProp.output}", 0, rUserProp.exitCode)
                        assertTrue("user gradle.properties proxy must win, got ${userPropProxy.requestLines}", userPropProxy.requestLines.any { "nonexistent-proxy-test" in it })
                        assertTrue("injected GRADLE_OPTS must not override user gradle.properties, got ${sysProxy.requestLines}", sysProxy.requestLines.isEmpty())
                    }
                } finally {
                    // Stop ONLY our isolated throwaway Gradle daemon
                    runCatching {
                        DesktopLocalShell.run(
                            DesktopLocalJobs.Job(),
                            bashArgs("$javaExport $gCmd -g $gHomeArg --stop", 30_000, 100_000),
                            proj.toPath(),
                            shell,
                        )
                    }
                }
            }
        }
    }
}
