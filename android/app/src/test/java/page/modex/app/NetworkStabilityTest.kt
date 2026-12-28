package page.modex.app

import java.io.EOFException
import java.io.File
import java.io.IOException
import java.net.ConnectException
import java.net.InetAddress
import java.net.NoRouteToHostException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.KeyStore
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLHandshakeException
import kotlin.concurrent.thread
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import okhttp3.Request
import okhttp3.TlsVersion
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class NetworkStabilityTest {
    @get:Rule val tmp = TemporaryFolder()

    @Before
    fun pinLocale() {
        L10n.setLanguage(L10n.AppLang.ZH)
    }

    @After
    fun resetLocale() {
        L10n.setLanguage(L10n.AppLang.SYSTEM)
    }

    @Test
    fun offlinePollDebouncerSuppressesSingleTransientFailureAndSpeedsUpConfirmation() {
        val debouncer = OfflinePollDebouncer()
        assertEquals(OfflinePollDebouncer.DEFAULT_NORMAL_DELAY_MS, debouncer.nextPollDelayMs(false))
        assertFalse(debouncer.isPendingConfirmation)

        // 1st background transient offline error with active session -> suppressed, fast 2s confirm
        val first =
            debouncer.recordFailure(
                isTransientOffline = true,
                hasActiveSession = true,
                currentlyShowingIssue = false,
                manual = false,
            )
        assertFalse(first)
        assertEquals(1, debouncer.consecutiveOfflineFailures)
        assertTrue(debouncer.isPendingConfirmation)
        assertEquals(OfflinePollDebouncer.DEFAULT_CONFIRM_DELAY_MS, debouncer.nextPollDelayMs(false))

        // Recovery on next poll resets counter and returns to normal 10s interval
        debouncer.recordSuccess()
        assertEquals(0, debouncer.consecutiveOfflineFailures)
        assertFalse(debouncer.isPendingConfirmation)
        assertEquals(OfflinePollDebouncer.DEFAULT_NORMAL_DELAY_MS, debouncer.nextPollDelayMs(false))

        // Two consecutive transient offline failures surface the orange banner
        assertFalse(
            debouncer.recordFailure(
                isTransientOffline = true,
                hasActiveSession = true,
                currentlyShowingIssue = false,
                manual = false,
            )
        )
        assertTrue(
            debouncer.recordFailure(
                isTransientOffline = true,
                hasActiveSession = true,
                currentlyShowingIssue = false,
                manual = false,
            )
        )
        assertEquals(2, debouncer.consecutiveOfflineFailures)
        assertFalse(debouncer.isPendingConfirmation)
        assertEquals(OfflinePollDebouncer.DEFAULT_ERROR_DELAY_MS, debouncer.nextPollDelayMs(true))
    }

    @Test
    fun offlinePollDebouncerNeverSuppressesInitialManualExistingOrNonTransientErrors() {
        val debouncer = OfflinePollDebouncer()

        // Initial connection (no session yet) must surface immediately
        assertTrue(
            debouncer.recordFailure(
                isTransientOffline = true,
                hasActiveSession = false,
                currentlyShowingIssue = false,
                manual = false,
            )
        )
        debouncer.reset()

        // Manual pull-to-refresh / reconnect must surface immediately
        assertTrue(
            debouncer.recordFailure(
                isTransientOffline = true,
                hasActiveSession = true,
                currentlyShowingIssue = false,
                manual = true,
            )
        )
        debouncer.reset()

        // Already showing an issue must stay surfaced
        assertTrue(
            debouncer.recordFailure(
                isTransientOffline = true,
                hasActiveSession = true,
                currentlyShowingIssue = true,
                manual = false,
            )
        )
        debouncer.reset()

        // Non-transient error (e.g. CERTIFICATE / SERVICE / REVOKED) surfaces immediately and clears
        // pending transient state
        assertFalse(
            debouncer.recordFailure(
                isTransientOffline = true,
                hasActiveSession = true,
                currentlyShowingIssue = false,
                manual = false,
            )
        )
        assertTrue(debouncer.isPendingConfirmation)
        assertTrue(
            debouncer.recordFailure(
                isTransientOffline = false,
                hasActiveSession = true,
                currentlyShowingIssue = false,
                manual = false,
            )
        )
        assertEquals(0, debouncer.consecutiveOfflineFailures)
        assertFalse(debouncer.isPendingConfirmation)
    }

    @Test
    fun lanProbePolicyClassifiesFailuresCorrectly() {
        assertEquals(
            LanProbeOutcome.CERTIFICATE_ERROR,
            LanProbePolicy.classifyFailure(SSLHandshakeException("pin mismatch")),
        )
        assertEquals(
            LanProbeOutcome.TIMEOUT,
            LanProbePolicy.classifyFailure(SocketTimeoutException("connect timed out")),
        )
        assertEquals(
            LanProbeOutcome.DEFINITE_UNREACHABLE,
            LanProbePolicy.classifyFailure(NoRouteToHostException("no route")),
        )
        assertEquals(
            LanProbeOutcome.DEFINITE_UNREACHABLE,
            LanProbePolicy.classifyFailure(UnknownHostException("nxdomain")),
        )
        assertEquals(
            LanProbeOutcome.DEFINITE_UNREACHABLE,
            LanProbePolicy.classifyFailure(ConnectException("ECONNREFUSED")),
        )
        assertEquals(
            LanProbeOutcome.TRANSIENT_ERROR,
            LanProbePolicy.classifyFailure(SocketException("Connection reset")),
        )
        assertEquals(
            LanProbeOutcome.TRANSIENT_ERROR,
            LanProbePolicy.classifyFailure(EOFException("unexpected EOF")),
        )
    }

    @Test
    fun lanProbePolicyProbesConcurrentlyAndCancelsSlowSiblingOnFirstHit() = runBlocking {
        val slowCancelled = AtomicInteger(0)
        val startedNs = System.nanoTime()
        val winner =
            LanProbePolicy.probeCandidates(
                candidates = listOf("192.168.1.10", "192.168.1.20"),
                preferRetryOnTimeout = false,
                retryBackoffMs = 0L,
            ) { ip, _ ->
                if (ip == "192.168.1.10") {
                    try {
                        delay(5_000L)
                        LanProbeOutcome.TIMEOUT
                    } finally {
                        slowCancelled.incrementAndGet()
                    }
                } else {
                    delay(20L)
                    LanProbeOutcome.REACHABLE
                }
            }
        val elapsedMs = (System.nanoTime() - startedNs) / 1_000_000L
        assertEquals("192.168.1.20", winner)
        assertTrue("Expected fast concurrent probe (<1000ms), got ${elapsedMs}ms", elapsedMs < 1_000L)
        assertEquals(1, slowCancelled.get())
    }

    @Test
    fun lanProbePolicyRetriesSelectivelyWithoutSlowingRemoteRelayFailover() = runBlocking {
        // 1. Recently on LAN + timeout -> retries once and recovers
        val recentAttempts = CopyOnWriteArrayList<Pair<String, Boolean>>()
        val recovered =
            LanProbePolicy.probeCandidates(
                candidates = listOf("192.168.50.10"),
                preferRetryOnTimeout = true,
                retryBackoffMs = 1L,
            ) { ip, isRetry ->
                recentAttempts.add(ip to isRetry)
                if (!isRetry) LanProbeOutcome.TIMEOUT else LanProbeOutcome.REACHABLE
            }
        assertEquals("192.168.50.10", recovered)
        assertEquals(listOf("192.168.50.10" to false, "192.168.50.10" to true), recentAttempts)

        // 2. Away from LAN (preferRetryOnTimeout = false) + timeout -> NO retry for fast relay failover
        val remoteAttempts = AtomicInteger(0)
        val remoteResult =
            LanProbePolicy.probeCandidates(
                candidates = listOf("192.168.50.10"),
                preferRetryOnTimeout = false,
                retryBackoffMs = 1L,
            ) { _, _ ->
                remoteAttempts.incrementAndGet()
                LanProbeOutcome.TIMEOUT
            }
        assertNull(remoteResult)
        assertEquals(1, remoteAttempts.get())

        // 3. Transient socket error -> retries once even without prior LAN hint
        val transientAttempts = AtomicInteger(0)
        val transientRecovered =
            LanProbePolicy.probeCandidates(
                candidates = listOf("192.168.50.10"),
                preferRetryOnTimeout = false,
                retryBackoffMs = 1L,
            ) { _, isRetry ->
                transientAttempts.incrementAndGet()
                if (!isRetry) LanProbeOutcome.TRANSIENT_ERROR else LanProbeOutcome.REACHABLE
            }
        assertEquals("192.168.50.10", transientRecovered)
        assertEquals(2, transientAttempts.get())

        // 4. Mixed TIMEOUT + TRANSIENT_ERROR across multiple IPs:
        //    - Recently on LAN: retries BOTH so the recently active timed-out IP is never dropped.
        val mixedRetryIps = CopyOnWriteArrayList<String>()
        val mixedRecovered =
            LanProbePolicy.probeCandidates(
                candidates = listOf("192.168.50.10", "172.20.10.2"),
                preferRetryOnTimeout = true,
                retryBackoffMs = 1L,
            ) { ip, isRetry ->
                if (!isRetry) {
                    if (ip == "192.168.50.10") LanProbeOutcome.TIMEOUT
                    else LanProbeOutcome.TRANSIENT_ERROR
                } else {
                    mixedRetryIps.add(ip)
                    if (ip == "192.168.50.10") {
                        delay(10L)
                        LanProbeOutcome.REACHABLE
                    } else {
                        delay(30L)
                        LanProbeOutcome.DEFINITE_UNREACHABLE
                    }
                }
            }
        assertEquals("192.168.50.10", mixedRecovered)
        assertTrue(mixedRetryIps.contains("192.168.50.10"))

        //    - Away from LAN (preferRetryOnTimeout = false): retries ONLY the transient IP,
        //      never re-probing the timed-out IP.
        val awayMixedRetryIps = CopyOnWriteArrayList<String>()
        val awayMixedResult =
            LanProbePolicy.probeCandidates(
                candidates = listOf("192.168.50.10", "172.20.10.2"),
                preferRetryOnTimeout = false,
                retryBackoffMs = 1L,
            ) { ip, isRetry ->
                if (!isRetry) {
                    if (ip == "192.168.50.10") LanProbeOutcome.TIMEOUT
                    else LanProbeOutcome.TRANSIENT_ERROR
                } else {
                    awayMixedRetryIps.add(ip)
                    LanProbeOutcome.DEFINITE_UNREACHABLE
                }
            }
        assertNull(awayMixedResult)
        assertEquals(listOf("172.20.10.2"), awayMixedRetryIps)

        // 5. Definite unreachable or certificate error -> NEVER retries
        for (terminalOutcome in
            listOf(LanProbeOutcome.DEFINITE_UNREACHABLE, LanProbeOutcome.CERTIFICATE_ERROR)) {
            val attempts = AtomicInteger(0)
            val result =
                LanProbePolicy.probeCandidates(
                    candidates = listOf("192.168.50.10"),
                    preferRetryOnTimeout = true,
                    retryBackoffMs = 1L,
                ) { _, _ ->
                    attempts.incrementAndGet()
                    terminalOutcome
                }
            assertNull(result)
            assertEquals("Must not retry on $terminalOutcome", 1, attempts.get())
        }
    }

    @Test
    fun routeCacheTracksRecentLanWindowSeparatelyFromRelay() {
        val host = Host(listOf("192.168.50.88"), 47357, "ab".repeat(32))
        ModexRouteCache.invalidatePin(host.pin)
        assertFalse(ModexRouteCache.wasRecentlyOnLan(host, nowMonoMs = 10_000L))

        ModexRouteCache.recordTransport(
            host,
            ActiveTransport.Kind.LAN,
            "192.168.50.88",
            rttMs = 95,
            nowMonoMs = 10_000L,
        )
        assertTrue(ModexRouteCache.wasRecentlyOnLan(host, nowMonoMs = 45_000L))
        assertFalse(
            ModexRouteCache.wasRecentlyOnLan(
                host,
                nowMonoMs = 10_000L + LanProbePolicy.RECENT_LAN_WINDOW_MS + 1L,
            )
        )

        // Switching to relay immediately disables timeout-retry bias
        ModexRouteCache.recordTransport(
            host,
            ActiveTransport.Kind.RELAY,
            "https://r-1.hk1.modex.page",
            rttMs = 120,
            nowMonoMs = 50_000L,
        )
        assertFalse(ModexRouteCache.wasRecentlyOnLan(host, nowMonoMs = 51_000L))
        ModexRouteCache.invalidatePin(host.pin)
    }

    @Test
    fun lanProbeClientAllowsStaleSocketRetryAndAbsorbsHighJitterTlsHeadProbe() {
        val file = File(tmp.root, "probe-test.p12")
        val password = UUID.randomUUID().toString()
        val keytool = if (File.separatorChar == '\\') "keytool.exe" else "keytool"
        val process =
            ProcessBuilder(
                    File(System.getProperty("java.home"), "bin/$keytool").absolutePath,
                    "-genkeypair",
                    "-alias",
                    "test",
                    "-keyalg",
                    "EC",
                    "-groupname",
                    "secp256r1",
                    "-keystore",
                    file.absolutePath,
                    "-storetype",
                    "PKCS12",
                    "-storepass",
                    password,
                    "-validity",
                    "1",
                    "-dname",
                    "CN=local",
                    "-ext",
                    "SAN=ip:127.0.0.1",
                    "-noprompt",
                )
                .redirectErrorStream(true)
                .start()
        val output = process.inputStream.bufferedReader().use { it.readText() }
        assertEquals(output, 0, process.waitFor())

        val keys = KeyStore.getInstance("PKCS12")
        file.inputStream().use { keys.load(it, password.toCharArray()) }
        val pin =
            MessageDigest.getInstance("SHA-256")
                .digest(keys.getCertificate("test").encoded)
                .joinToString("") { "%02x".format(it) }
        val manager = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        manager.init(keys, password.toCharArray())
        val tls = SSLContext.getInstance("TLS").apply { init(manager.keyManagers, null, null) }
        val loopback = InetAddress.getByName("127.0.0.1")
        val server = tls.serverSocketFactory.createServerSocket(0, 3, loopback)
        val handler =
            thread(isDaemon = true) {
                while (!server.isClosed) {
                    try {
                        server.accept().use { peer ->
                            peer.soTimeout = 4_000
                            val input = peer.getInputStream().bufferedReader()
                            if (input.readLine() == null) return@use
                            while (!input.readLine().isNullOrEmpty()) {
                                /* headers */
                            }
                            // Simulate ~2.0s high-jitter VPN/Wi-Fi RTT that used to fail the 1.8s probe.
                            Thread.sleep(2_000L)
                            val headers =
                                "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                            peer.getOutputStream().write(headers.toByteArray())
                        }
                    } catch (_: IOException) {
                        /* closed */
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }
        try {
            val port = server.localPort
            val host = Host(listOf("10.0.0.1"), port, pin)
            val gw = Gateway(Device("dev1", host, "x".repeat(43), "Mac"))
            val probeClient = gw.lanProbeClient
            assertTrue(
                "lanProbeClient must retry stale keep-alive sockets on idempotent HEAD",
                probeClient.retryOnConnectionFailure,
            )
            assertEquals(LanProbePolicy.CONNECT_TIMEOUT_MS.toInt(), probeClient.connectTimeoutMillis)
            assertEquals(LanProbePolicy.READ_TIMEOUT_MS.toInt(), probeClient.readTimeoutMillis)

            val req = Request.Builder().url("https://127.0.0.1:$port/v1/state").head().build()
            val call = probeClient.newCall(req)
            call.timeout().timeout(LanProbePolicy.CALL_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            call.execute().use { resp ->
                assertEquals(TlsVersion.TLS_1_3, resp.handshake?.tlsVersion)
                assertEquals(401, resp.code)
            }
            probeClient.connectionPool.evictAll()
        } finally {
            server.close()
            handler.join(4_500L)
        }
    }

    @Test
    fun vpnDiagnosticHintsAndRedactedReportSurfaceLanBypassGuidanceOnlyWhenNeeded() {
        val noVpn = DeviceNetworkSnapshot(observed = true, connected = true, isWifi = true, isVpn = false)
        val withVpn = DeviceNetworkSnapshot(observed = true, connected = true, isWifi = true, isVpn = true)
        val unobservedVpn = DeviceNetworkSnapshot(observed = false, connected = true, isWifi = true, isVpn = true)

        assertNull(vpnLanDiagnosticHint(noVpn, hasLanEndpoints = true))
        assertNull(vpnLanDiagnosticHint(withVpn, hasLanEndpoints = false))
        assertNull(vpnLanDiagnosticHint(unobservedVpn, hasLanEndpoints = true))

        val hint = vpnLanDiagnosticHint(withVpn, hasLanEndpoints = true)
        assertNotNull(hint)
        assertTrue(hint!!.contains("VPN"))
        assertTrue(hint.contains("绕过局域网"))

        assertEquals(3, offlineTroubleshootingSteps(vpnActive = false).size)
        val vpnSteps = offlineTroubleshootingSteps(vpnActive = true)
        assertEquals(4, vpnSteps.size)
        assertTrue(vpnSteps.last().contains("VPN"))

        val host = Host(listOf("192.168.50.10"), 47357, "cd".repeat(32))
        val device = Device("dev-secret-id", host, "z".repeat(43), "PrivateMac")
        val report =
            buildRedactedDiagnosticMarkdown(
                device = device,
                snapshot = null,
                transport = ActiveTransport(ActiveTransport.Kind.LAN, "192.168.50.10", 14),
                measuredRttMs = 14,
                lastProbeBucket = "ok",
                network = withVpn,
                appVersionName = "0.3.3",
                appVersionCode = 11,
                stateSyncMs = 840,
            )
        assertTrue(report.contains("- **Measured RTT**: `14 ms`"))
        assertTrue(report.contains("- **Desktop State Sync**: `840 ms`"))
        assertTrue(report.contains("- **VPN Active**: `true`"))
        assertTrue(report.contains("lan_direct_bypasses_http_proxy_only_vpn_tun_may_still_intercept"))
        // Redaction invariants must remain intact
        assertFalse(report.contains("192.168.50.10"))
        assertFalse(report.contains("dev-secret-id"))
        assertFalse(report.contains("PrivateMac"))
    }
}
