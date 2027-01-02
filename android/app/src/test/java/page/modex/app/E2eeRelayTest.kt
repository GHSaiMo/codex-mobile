package page.modex.app

import com.sun.net.httpserver.HttpServer
import java.io.ByteArrayOutputStream
import java.net.InetSocketAddress
import java.net.URLEncoder
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.Deflater
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class E2eeRelayTest {
    private val fp = "ac".repeat(32)
    private val code = "x".repeat(43)

    @Test
    fun parsesV2InvitationsWithAndWithoutLan() {
        val (_, gwPub) = ModexE2EE.generateEphemeralKeyPair()
        val relay = "https://r-a1b2c3d4.hk1.modex.page"
        val encRelay = URLEncoder.encode(relay, "UTF-8")

        val withLan = "codexmobile://pair?v=2&h=10.0.0.4&p=47357&fp=$fp&k=$code&r=$encRelay&pk=$gwPub"
        val p1 = Invitation.parse(withLan)
        assertEquals(listOf("10.0.0.4"), p1.host.addresses)
        assertEquals(relay, p1.host.relayUrl)
        assertEquals(gwPub, p1.host.e2eePub)
        assertTrue(p1.host.expectedGatewayId?.startsWith("gw_") == true)

        val remoteOnly = "codexmobile://pair?v=2&p=47357&fp=$fp&k=$code&r=$encRelay&pk=$gwPub"
        val p2 = Invitation.parse(remoteOnly)
        assertTrue(p2.host.addresses.isEmpty())
        assertEquals("r-a1b2c3d4.hk1.modex.page", p2.host.displayEndpoint)

        // Reject invalid relay URLs and malformed public keys
        denied(Fault.LINK) {
            Invitation.parse(remoteOnly.replace(encRelay, URLEncoder.encode("http://10.0.0.1", "UTF-8")))
        }
        denied(Fault.LINK) {
            Invitation.parse(remoteOnly.replace(gwPub, "bad-key"))
        }
    }

    @Test
    fun e2eePairRpcAndSequencedStreamRoundTrip() {
        val (gwKp, gwPub) = ModexE2EE.generateEphemeralKeyPair()
        val (cliKp, cliPub, envJson) = ModexE2EE.encryptPairEnvelope(code, "Pixel", gwPub)
        val gwShared = ModexE2EE.sharedSecret(gwKp.private, cliPub)
        val cliShared = ModexE2EE.sharedSecret(cliKp.private, gwPub)
        assertArrayEquals(gwShared, cliShared)
        assertTrue(envJson.contains(cliPub))

        val salt = ByteArray(16) { 0x42 }
        val devKey = ModexE2EE.deriveDeviceKey(cliShared, salt, "dev1")
        assertEquals(32, devKey.size)

        // Test flate-compressed SSE frame decryption with seq AAD
        val eventJson = """{"kind":"snapshot","text":"${"hello-modex-".repeat(80)}"}"""
        val deflater = Deflater(4, true)
        deflater.setInput(eventJson.encodeToByteArray())
        deflater.finish()
        val compOut = ByteArrayOutputStream()
        val buf = ByteArray(1024)
        while (!deflater.finished()) {
            val n = deflater.deflate(buf)
            if (n > 0) compOut.write(buf, 0, n)
        }
        deflater.end()
        val compBytes = compOut.toByteArray()
        val framed = ByteArray(1 + compBytes.size).also {
            it[0] = ModexE2EE.STREAM_FLAG_FLATE
            System.arraycopy(compBytes, 0, it, 1, compBytes.size)
        }
        val enc = ModexE2EE.encrypt(devKey, framed, ModexE2EE.frameSeqAad("dev1", "stream-s2c", 0))
        val dec = ModexE2EE.decryptStreamEventLine(ModexE2EE.base64UrlEncode(enc), "dev1", devKey, 0)
        assertEquals(eventJson, dec)

        // Wrong sequence number must fail GCM authentication
        assertThrows(Exception::class.java) {
            ModexE2EE.decryptStreamEventLine(ModexE2EE.base64UrlEncode(enc), "dev1", devKey, 1)
        }

        // Persist round-trip with relay fields
        val host = Host(emptyList(), 47357, fp, "https://r-a1b2c3d4.hk1.modex.page", gwPub, ModexE2EE.deriveGatewayId(gwPub))
        val dev = Device("dev1", host, code, "Mac", e2eeKey = ModexE2EE.base64UrlEncode(devKey))
        val encoded = Hosts().add(dev).encode()
        val decoded = Hosts.decode(encoded)
        assertEquals(host, decoded.current?.host)
        assertEquals(dev.e2eeKey, decoded.current?.e2eeKey)
        assertEquals("a1b2c3d4", RelayPoolResolver.extractSid(host.relayUrl))
    }

    @Test
    fun gatewayMultiSegmentPathsNeverEncodeSlashesToPercent2F() {
        val host = Host(listOf("192.168.1.10"), 47357, fp)
        val dev = Device("dev1", host, code, "Mac")
        val gw = Gateway(dev)

        val cases =
            listOf(
                "e2ee/upgrade" to "/v1/e2ee/upgrade",
                "push/register" to "/v1/push/register",
                "push/channels/test" to "/v1/push/channels/test",
                "voice/settings" to "/v1/voice/settings",
                "audio/dictate" to "/v1/audio/dictate",
                "realtime/events" to "/v1/realtime/events",
                "/v1/realtime/voices" to "/v1/realtime/voices",
            )
        for ((rawPath, expectedPath) in cases) {
            val lanUrl = gw.buildLanUrl("192.168.1.10", rawPath, mapOf("session" to "s1"))
            assertFalse("LAN URL must not contain %2F: $lanUrl", lanUrl.toString().contains("%2F", true))
            assertEquals(expectedPath, lanUrl.encodedPath)
            assertEquals("s1", lanUrl.queryParameter("session"))

            val inner = gw.buildInnerPath(rawPath, mapOf("session" to "s1"))
            assertFalse("Inner path must not contain %2F: $inner", inner.contains("%2F", true))
            assertEquals("$expectedPath?session=s1", inner)
        }
    }

    @Test
    fun e2eeRpcSupportsCustomBinaryContentTypeAndRealtimeStreamOpen() {
        val devKey = ByteArray(32) { (it + 1).toByte() }
        val pcm = byteArrayOf(0x01, 0x02, 0x03, 0x04, 0x7F, -128)
        val relay = "https://r-a1b2c3d4.hk1.modex.page"

        // Binary PCM RPC request preserves custom Content-Type and raw body bytes
        val encRpc =
            ModexE2EE.encryptRpcRequest(
                relayBaseUrl = relay,
                deviceId = "dev1",
                key = devKey,
                token = code,
                innerPath = "/v1/audio/dictate",
                method = "POST",
                grant = "gv1",
                body = pcm,
                contentType = "audio/pcm;rate=16000",
            )
        val plainRpc = ModexE2EE.decrypt(devKey, encRpc, ModexE2EE.frameAad("dev1", "c2s"))
        assertEquals(ModexE2EE.FRAME_BIN_RAW, plainRpc[0])
        val metaLen =
            ((plainRpc[1].toInt() and 0xFF) shl 24) or
                ((plainRpc[2].toInt() and 0xFF) shl 16) or
                ((plainRpc[3].toInt() and 0xFF) shl 8) or
                (plainRpc[4].toInt() and 0xFF)
        val meta =
            kotlinx.serialization.json.Json.parseToJsonElement(
                    plainRpc.copyOfRange(5, 5 + metaLen).decodeToString()
                )
                .obj()
        assertEquals("POST", meta.str("m"))
        assertEquals("/v1/audio/dictate", meta.str("p"))
        assertEquals("audio/pcm;rate=16000", meta["h"].obj().str("Content-Type"))
        assertEquals("Bearer $code", meta["h"].obj().str("Authorization"))
        assertEquals("gv1", meta["h"].obj().str("X-Modex-Grant"))
        assertArrayEquals(pcm, plainRpc.copyOfRange(5 + metaLen, plainRpc.size))

        // Realtime stream-open encodes session & /v1/realtime/events without thread
        val encRt =
            ModexE2EE.encryptStreamOpen(
                relayBaseUrl = relay,
                deviceId = "dev1",
                key = devKey,
                token = code,
                thread = "",
                grant = "gv1",
                session = "rt-sess-42",
                path = "/v1/realtime/events",
            )
        val rtPayload =
            kotlinx.serialization.json.Json.parseToJsonElement(
                    ModexE2EE.decrypt(devKey, encRt, ModexE2EE.frameAad("dev1", "stream-open"))
                        .decodeToString()
                )
                .obj()
        assertEquals("rt-sess-42", rtPayload.str("session"))
        assertEquals("/v1/realtime/events", rtPayload.str("path"))
        assertFalse("thread" in rtPayload)
        assertEquals("gv1", rtPayload.str("grant"))
        assertEquals("Bearer $code", rtPayload.str("auth"))

        // Chat stream-open preserves thread without session/path
        val encChat =
            ModexE2EE.encryptStreamOpen(
                relayBaseUrl = relay,
                deviceId = "dev1",
                key = devKey,
                token = code,
                thread = "thr-9",
                grant = "gv1",
            )
        val chatPayload =
            kotlinx.serialization.json.Json.parseToJsonElement(
                    ModexE2EE.decrypt(devKey, encChat, ModexE2EE.frameAad("dev1", "stream-open"))
                        .decodeToString()
                )
                .obj()
        assertEquals("thr-9", chatPayload.str("thread"))
        assertFalse("session" in chatPayload)
        assertFalse("path" in chatPayload)
    }

    @Test
    fun lanRouteCacheEnforcesReadWriteAndNegativeTtls() {
        val host = Host(listOf("192.168.1.50"), 47357, "de".repeat(32))
        ModexRouteCache.invalidatePin(host.pin)
        assertEquals(ModexRouteCache.Lookup.Miss, ModexRouteCache.lookupLan(host, writing = false, nowMonoMs = 1_000L))

        ModexRouteCache.recordLan(host, "192.168.1.50", nowMonoMs = 1_000L)
        assertEquals(
            ModexRouteCache.Lookup.Hit("192.168.1.50"),
            ModexRouteCache.lookupLan(host, writing = true, nowMonoMs = 5_500L),
        )
        // Positive write TTL (5s) expires before positive read TTL (15s)
        assertEquals(
            ModexRouteCache.Lookup.Miss,
            ModexRouteCache.lookupLan(host, writing = true, nowMonoMs = 6_500L),
        )
        ModexRouteCache.recordLan(host, "192.168.1.50", nowMonoMs = 10_000L)
        assertEquals(
            ModexRouteCache.Lookup.Hit("192.168.1.50"),
            ModexRouteCache.lookupLan(host, writing = false, nowMonoMs = 24_000L),
        )
        assertEquals(
            ModexRouteCache.Lookup.Miss,
            ModexRouteCache.lookupLan(host, writing = false, nowMonoMs = 26_000L),
        )

        // Negative TTL (6s)
        ModexRouteCache.recordLan(host, null, nowMonoMs = 30_000L)
        assertEquals(
            ModexRouteCache.Lookup.Unreachable,
            ModexRouteCache.lookupLan(host, writing = false, nowMonoMs = 35_000L),
        )
        assertEquals(
            ModexRouteCache.Lookup.Miss,
            ModexRouteCache.lookupLan(host, writing = false, nowMonoMs = 37_000L),
        )

        // ActiveTransport recording: lightweight ping RTT is preserved over slow /v1/state responses
        ModexRouteCache.recordTransport(
            host,
            ActiveTransport.Kind.LAN,
            "192.168.1.50",
            14,
            nowMonoMs = 40_000L,
            isLightweightProbe = true,
        )
        ModexRouteCache.recordTransport(
            host,
            ActiveTransport.Kind.LAN,
            "192.168.1.50",
            982,
            nowMonoMs = 45_000L,
            isLightweightProbe = false,
        )
        val lanTransport = Gateway(Device("dev1", host, code, "Mac")).lastActiveTransport()
        assertNotNull(lanTransport)
        assertEquals(14, lanTransport!!.rttMs)

        // Switching transport updates RTT immediately
        ModexRouteCache.recordTransport(
            host,
            ActiveTransport.Kind.RELAY,
            "https://r-1.hk1.modex.page",
            42,
            nowMonoMs = 46_000L,
        )
        val gw = Gateway(Device("dev1", host, code, "Mac"))
        val transport = gw.lastActiveTransport()
        assertNotNull(transport)
        assertTrue(transport!!.isRelay)
        assertEquals("r-1.hk1.modex.page", transport.displayEndpoint)
        assertEquals(42, transport.rttMs)
        gw.clearRouteCache()
        ModexRouteCache.invalidatePin(host.pin)
    }

    @Test
    fun e2eeStreamOpenEncodesIncrementalSyncParameters() {
        val devKey = ByteArray(32) { (it + 7).toByte() }
        val enc =
            ModexE2EE.encryptStreamOpen(
                relayBaseUrl = "https://r-a1b2c3d4.hk1.modex.page",
                deviceId = "dev-sync",
                key = devKey,
                token = code,
                thread = "thread-1",
                grant = "grant-v1",
                sync =
                    StreamSyncParams(
                        itemWindow = 200,
                        sinceRev = "REV-A:11",
                        anchorTurn = "turn-9",
                        anchorItem = "item-42",
                    ),
            )
        val plain =
            ModexE2EE.decrypt(devKey, enc, ModexE2EE.frameAad("dev-sync", "stream-open"))
                .decodeToString()
        val obj = kotlinx.serialization.json.Json.parseToJsonElement(plain).obj()
        assertEquals("thread-1", obj.str("thread"))
        assertEquals(200L, obj.int("itemWindow"))
        assertEquals("REV-A:11", obj.str("sinceRev"))
        assertEquals("turn-9", obj.str("anchorTurn"))
        assertEquals("item-42", obj.str("anchorItem"))
    }

    @Test
    fun lanAddressesHeaderHotSyncUpdatesGatewayCandidatesAndDevicePersistence() {
        val parsed =
            ModexE2EE.parseLanAddressesHeader(
                " 10.10.20.50 , 127.0.0.1, 8.8.8.8, 100.64.1.2, 192.168.50.88, 10.10.20.50, 172.16.0.1, 172.31.255.1, 10.0.0.2, 10.0.0.3, 10.0.0.4"
            )
        assertEquals(
            listOf("10.10.20.50", "192.168.50.88", "172.16.0.1", "172.31.255.1", "10.0.0.2", "10.0.0.3"),
            parsed,
        )
        assertTrue(ModexE2EE.parseLanAddressesHeader("127.0.0.1,203.0.113.5,invalid").isEmpty())
        assertTrue(ModexE2EE.parseLanAddressesHeader(null).isEmpty())

        val devId = "dev-hot-lan-1"
        val oldHost = Host(listOf("192.168.1.10"), 47357, fp, "https://r-a1b2c3d4.hk1.modex.page")
        val dev = Device(devId, oldHost, code, "Mac")
        val gw = Gateway(dev)
        assertEquals(listOf("192.168.1.10"), gw.candidates())

        try {
            val state =
                ModexE2EE.RuntimeRelayState(
                    pin = fp,
                    relayUrl = oldHost.relayUrl,
                    e2eePub = null,
                    gatewayId = null,
                    e2eeKey = null,
                    addresses = listOf("10.10.20.50", "192.168.50.88"),
                    port = 47357,
                )
            ModexE2EE.updateState(devId, state)

            // Existing Gateway instance immediately switches to hot-synced LAN addresses (dropping stale last IP).
            assertEquals(listOf("10.10.20.50", "192.168.50.88"), gw.candidates())

            // Device.withRelayState persists new LAN addresses cleanly without losing relayUrl.
            val persisted = dev.withRelayState(state)
            assertEquals(listOf("10.10.20.50", "192.168.50.88"), persisted.host.addresses)
            assertEquals(oldHost.relayUrl, persisted.host.relayUrl)

            // Empty addresses in RuntimeRelayState never wipe existing LAN addresses.
            val emptyUpdate = state.copy(addresses = emptyList())
            ModexE2EE.updateState(devId, emptyUpdate)
            assertEquals(listOf("192.168.1.10"), gw.candidates())
            assertEquals(listOf("10.10.20.50", "192.168.50.88"), persisted.withRelayState(emptyUpdate).host.addresses)
        } finally {
            ModexE2EE.forgetDevice(devId)
        }
    }

    @Test
    fun e2eeClockSkewRejectsUnboundedValuesForbidsWriteAutoRetryAndValidatesAuthenticatedPing() {
        val host = "r-clocktest.hk1.modex.page"
        val nowMs = 1_750_000_000_000L
        try {
            ModexE2EE.clearClockSkew(host)

            // Writes must NEVER auto-retry on unauthenticated 401 clock skew; reads may after auth probe.
            assertFalse(ModexE2EE.shouldAutoRetryClockSkew(writing = true))
            assertTrue(ModexE2EE.shouldAutoRetryClockSkew(writing = false))

            // Out-of-bounds or invalid timestamps must be rejected without mutating stored offset.
            assertFalse(ModexE2EE.recordClockSkew(host, 0L, nowMs))
            assertFalse(ModexE2EE.recordClockSkew(host, -5_000L, nowMs))
            assertFalse(ModexE2EE.recordClockSkew(host, 1L, nowMs))
            assertFalse(
                ModexE2EE.recordClockSkew(host, nowMs + ModexE2EE.MAX_CLOCK_SKEW_MS + 1L, nowMs)
            )
            assertFalse(
                ModexE2EE.recordClockSkew(host, nowMs - ModexE2EE.MAX_CLOCK_SKEW_MS - 1L, nowMs)
            )
            assertEquals(0L, ModexE2EE.clockOffsetMs(host))

            // Authenticated GET /v1/ping validation accepts matching encrypted server timestamp.
            val candidateTs = nowMs + 15 * 60_000L
            val validPing =
                ModexE2EE.DecryptedRpcResponse(
                    status = 200,
                    headers = emptyMap(),
                    body = """{"ok":true,"host":"Mac","ts":${candidateTs + 250L}}""".encodeToByteArray(),
                )
            assertEquals(
                candidateTs + 250L,
                ModexE2EE.validateAuthenticatedPingTimestamp(validPing, candidateTs, nowMs),
            )

            // Replayed old ping response cannot authenticate a future candidate timestamp.
            val replayedOldPing =
                ModexE2EE.DecryptedRpcResponse(
                    status = 200,
                    headers = emptyMap(),
                    body = """{"ok":true,"ts":${nowMs - 5_000L}}""".encodeToByteArray(),
                )
            assertNull(
                ModexE2EE.validateAuthenticatedPingTimestamp(replayedOldPing, candidateTs, nowMs)
            )

            // Non-200 or ok=false or missing ts fails closed.
            val notFoundPing =
                ModexE2EE.DecryptedRpcResponse(
                    status = 404,
                    headers = emptyMap(),
                    body = """{"ok":true,"ts":$candidateTs}""".encodeToByteArray(),
                )
            assertNull(ModexE2EE.validateAuthenticatedPingTimestamp(notFoundPing, candidateTs, nowMs))

            val failedOkPing =
                ModexE2EE.DecryptedRpcResponse(
                    status = 200,
                    headers = emptyMap(),
                    body = """{"ok":false,"ts":$candidateTs}""".encodeToByteArray(),
                )
            assertNull(ModexE2EE.validateAuthenticatedPingTimestamp(failedOkPing, candidateTs, nowMs))

            // Valid bounded clock skew records cleanly and timestampOverrideMs does not mutate cache.
            assertTrue(ModexE2EE.recordClockSkew(host, candidateTs, nowMs))
            assertEquals(15 * 60_000L, ModexE2EE.clockOffsetMs(host))

            val devKey = ByteArray(32) { (it + 3).toByte() }
            val probeTs = nowMs + 30 * 60_000L
            val encProbe =
                ModexE2EE.encryptRpcRequest(
                    relayBaseUrl = "https://$host",
                    deviceId = "dev-clock",
                    key = devKey,
                    token = code,
                    innerPath = "/v1/ping",
                    method = "GET",
                    grant = "",
                    body = null,
                    timestampOverrideMs = probeTs,
                )
            val plainProbe = ModexE2EE.decrypt(devKey, encProbe, ModexE2EE.frameAad("dev-clock", "c2s"))
            val metaLen =
                ((plainProbe[1].toInt() and 0xFF) shl 24) or
                    ((plainProbe[2].toInt() and 0xFF) shl 16) or
                    ((plainProbe[3].toInt() and 0xFF) shl 8) or
                    (plainProbe[4].toInt() and 0xFF)
            val metaObj =
                kotlinx.serialization.json.Json.parseToJsonElement(
                        plainProbe.copyOfRange(5, 5 + metaLen).decodeToString()
                    )
                    .obj()
            assertEquals(probeTs, metaObj.int("ts"))
            assertEquals(15 * 60_000L, ModexE2EE.clockOffsetMs(host))
        } finally {
            ModexE2EE.clearClockSkew(host)
        }
    }

    @Test
    fun decryptRpcResponseRejectsSignedIntOverflowMetaLenAndPreservesV1Aad() {
        val devKey = ByteArray(32) { (it + 11).toByte() }
        val devId = "dev-overflow"

        // metaLen = 0x7FFFFFFD (Int.MAX_VALUE - 2): previously overflowed `4 + metaLen` to negative!
        val maliciousPlain =
            byteArrayOf(
                ModexE2EE.FRAME_BIN_RAW,
                0x7F,
                0xFF.toByte(),
                0xFF.toByte(),
                0xFD.toByte(),
                '{'.code.toByte(),
                '}'.code.toByte(),
            )
        val encMalicious =
            ModexE2EE.encrypt(devKey, maliciousPlain, ModexE2EE.frameAad(devId, "s2c"))
        val err =
            assertThrows(java.io.IOException::class.java) {
                ModexE2EE.decryptRpcResponse(encMalicious, devId, devKey)
            }
        assertTrue(err.message.orEmpty().contains("metaLen"))

        // Valid v1 s2c binary response round-trips with unchanged `modex-e2ee-v1:<dev>:s2c` AAD.
        val meta = """{"s":200,"h":{"Content-Type":"application/json"}}""".encodeToByteArray()
        val body = """{"ok":true}""".encodeToByteArray()
        val validPlain =
            ByteArray(1 + 4 + meta.size + body.size).also { out ->
                out[0] = ModexE2EE.FRAME_BIN_RAW
                out[1] = ((meta.size ushr 24) and 0xFF).toByte()
                out[2] = ((meta.size ushr 16) and 0xFF).toByte()
                out[3] = ((meta.size ushr 8) and 0xFF).toByte()
                out[4] = (meta.size and 0xFF).toByte()
                System.arraycopy(meta, 0, out, 5, meta.size)
                System.arraycopy(body, 0, out, 5 + meta.size, body.size)
            }
        val encValid = ModexE2EE.encrypt(devKey, validPlain, ModexE2EE.frameAad(devId, "s2c"))
        val dec = ModexE2EE.decryptRpcResponse(encValid, devId, devKey)
        assertEquals(200, dec.status)
        assertEquals("""{"ok":true}""", dec.body.decodeToString())
    }

    @Test
    fun boundedResponseReadsAndRelayPoolTemplatePinningEnforceHardLimits() {
        val exact = ByteArray(64) { 'a'.code.toByte() }.toResponseBody(null)
        assertEquals(64, readBoundedBytes(exact, 64L, failOnOverflow = true).size)

        val oversized = ByteArray(65) { 'b'.code.toByte() }.toResponseBody(null)
        assertThrows(java.io.IOException::class.java) {
            readBoundedBytes(oversized, 64L, failOnOverflow = true)
        }

        // Prefix mode caps oversized error bodies without throwing or exhausting memory.
        val oversizedErr = ByteArray(200) { 'e'.code.toByte() }.toResponseBody(null)
        val truncated = readBoundedBytes(oversizedErr, 64L, failOnOverflow = false)
        assertEquals(64, truncated.size)

        // RelayPoolResolver strictly enforces *.modex.page host templates and non-empty gateway_id.
        assertTrue(RelayPoolResolver.isValidTemplate("r-{sid}.hk1.modex.page"))
        assertFalse(RelayPoolResolver.isValidTemplate("r-{sid}.evil.example"))
        assertFalse(RelayPoolResolver.isValidTemplate("r-{sid}.modex.page.evil.example"))
        assertFalse(RelayPoolResolver.isValidTemplate("r-{sid}.hk1.modex.page/path"))
        assertNull(
            kotlinx.coroutines.runBlocking {
                RelayPoolResolver.resolveActiveRelayUrl("https://r-a1b2c3d4.hk1.modex.page", null)
            }
        )
        assertNull(
            kotlinx.coroutines.runBlocking {
                RelayPoolResolver.resolveActiveRelayUrl("https://r-a1b2c3d4.hk1.modex.page", "  ")
            }
        )
    }

    @Test
    fun relayUrlAcceptsPublicIPv4AndDomainsWhileBlockingPrivateAndReservedIPs() {
        val (_, gwPub) = ModexE2EE.generateEphemeralKeyPair()

        // Valid self-hosted public IPv4 relays (with/without custom port) and public domains
        for (good in listOf(
            "https://8.148.25.176:8443",
            "https://8.148.25.176",
            "https://1.1.1.1:443/",
            "https://relay.example.com:8443",
            "https://r-a1b2c3d4.hk1.modex.page",
            "https://relay.xn--fiqs8s:8443",
        )) {
            assertTrue("Expected valid relay URL: $good", RelayPoolResolver.isValidRelayUrl(good))
        }

        // Invitation v2 parsing accepts public IPv4:port self-hosted relay URLs end-to-end
        val ipRelay = "https://8.148.25.176:8443"
        val encIpRelay = URLEncoder.encode(ipRelay, "UTF-8")
        val inv = Invitation.parse("codexmobile://pair?v=2&p=47357&fp=$fp&k=$code&r=$encIpRelay&pk=$gwPub")
        assertEquals(ipRelay, inv.host.relayUrl)
        assertFalse(RelayPoolResolver.isOfficialRelayHost(ipRelay))
        assertNull(RelayPoolResolver.extractSid(ipRelay))

        // Reject private, loopback, link-local/metadata, CGNAT, test-net, multicast, malformed IPs, and disallowed TLDs
        for (bad in listOf(
            "http://8.148.25.176:8443",
            "https://127.0.0.1:8443",
            "https://10.0.0.1:8443",
            "https://172.16.0.1:8443",
            "https://192.168.1.1:8443",
            "https://100.64.0.1:8443",
            "https://169.254.169.254",
            "https://0.0.0.0:8443",
            "https://192.0.2.1:8443",
            "https://198.51.100.1:8443",
            "https://203.0.113.1:8443",
            "https://198.18.0.1:8443",
            "https://224.0.0.1:8443",
            "https://255.255.255.255:8443",
            "https://08.148.25.176:8443",
            "https://8.148.25.999:8443",
            "https://8.148:8443",
            "https://localhost:8443",
            "https://relay.local:8443",
            "https://relay.internal:8443",
            "https://relay.test:8443",
            "https://8.148.25.176:8443/path",
            "https://user@8.148.25.176:8443",
            "https://8.148.25.176:0",
        )) {
            assertFalse("Expected rejected relay URL: $bad", RelayPoolResolver.isValidRelayUrl(bad))
        }
    }

    private fun encodeBinaryRpcResponsePlain(
        status: Int,
        headers: Map<String, String>,
        body: ByteArray,
        compress: Boolean = false,
    ): ByteArray {
        val meta =
            fields("s" to status, "h" to fields(*headers.entries.map { it.key to it.value }.toTypedArray()))
                .toString()
                .encodeToByteArray()
        val unpacked =
            ByteArray(4 + meta.size + body.size).also { out ->
                out[0] = ((meta.size ushr 24) and 0xFF).toByte()
                out[1] = ((meta.size ushr 16) and 0xFF).toByte()
                out[2] = ((meta.size ushr 8) and 0xFF).toByte()
                out[3] = (meta.size and 0xFF).toByte()
                System.arraycopy(meta, 0, out, 4, meta.size)
                System.arraycopy(body, 0, out, 4 + meta.size, body.size)
            }
        if (!compress) {
            return ByteArray(1 + unpacked.size).also { out ->
                out[0] = ModexE2EE.FRAME_BIN_RAW
                System.arraycopy(unpacked, 0, out, 1, unpacked.size)
            }
        }
        val deflater = Deflater(4, true)
        deflater.setInput(unpacked)
        deflater.finish()
        val comp = ByteArrayOutputStream()
        val buf = ByteArray(1024)
        while (!deflater.finished()) {
            val n = deflater.deflate(buf)
            if (n > 0) comp.write(buf, 0, n)
        }
        deflater.end()
        val compBytes = comp.toByteArray()
        return ByteArray(1 + compBytes.size).also { out ->
            out[0] = ModexE2EE.FRAME_BIN_FLATE
            System.arraycopy(compBytes, 0, out, 1, compBytes.size)
        }
    }

    private fun encodeStreamPayload(jsonLine: String, compress: Boolean = false): ByteArray {
        val raw = jsonLine.encodeToByteArray()
        if (!compress) {
            return ByteArray(1 + raw.size).also { out ->
                out[0] = ModexE2EE.STREAM_FLAG_RAW
                System.arraycopy(raw, 0, out, 1, raw.size)
            }
        }
        val deflater = Deflater(4, true)
        deflater.setInput(raw)
        deflater.finish()
        val comp = ByteArrayOutputStream()
        val buf = ByteArray(1024)
        while (!deflater.finished()) {
            val n = deflater.deflate(buf)
            if (n > 0) comp.write(buf, 0, n)
        }
        deflater.end()
        val compBytes = comp.toByteArray()
        return ByteArray(1 + compBytes.size).also { out ->
            out[0] = ModexE2EE.STREAM_FLAG_FLATE
            System.arraycopy(compBytes, 0, out, 1, compBytes.size)
        }
    }

    @Test
    fun bind1RpcRoundTripRejectsCrossReqIdAndUnboundDowngrade() {
        val devId = "dev-bind1-rpc"
        val devKey = ByteArray(32) { (it + 19).toByte() }
        val reqIdA = "bind1-rpc-req-aaaa0001"
        val reqIdB = "bind1-rpc-req-bbbb0002"

        // Exact AAD byte-for-byte parity with host/internal/e2ee/crypto.go FrameBoundAAD
        assertEquals(
            "modex-e2ee-v1:dev-bind1-rpc:s2c:$reqIdA",
            ModexE2EE.frameBoundAad(" $devId ", "s2c", " $reqIdA ").decodeToString(),
        )

        // Malformed request IDs (empty or containing :\r\n\0) are rejected fail-closed
        for (badId in listOf("", "   ", "bad:id-1234", "bad\nid-1234", "bad\rid-1234", "bad\u0000id-1234")) {
            assertThrows(IllegalArgumentException::class.java) {
                ModexE2EE.frameBoundAad(devId, "s2c", badId)
            }
            assertThrows(IllegalArgumentException::class.java) {
                ModexE2EE.encryptRpcRequest(
                    relayBaseUrl = "https://r-a1b2c3d4.hk1.modex.page",
                    deviceId = devId,
                    key = devKey,
                    token = code,
                    innerPath = "/v1/ping",
                    method = "GET",
                    grant = "",
                    body = null,
                    requestId = badId,
                )
            }
        }

        // Request embeds the exact reqID inside Binary v2 metadata
        val encReq =
            ModexE2EE.encryptRpcRequest(
                relayBaseUrl = "https://r-a1b2c3d4.hk1.modex.page",
                deviceId = devId,
                key = devKey,
                token = code,
                innerPath = "/v1/ping",
                method = "GET",
                grant = "",
                body = null,
                requestId = reqIdA,
            )
        val plainReq = ModexE2EE.decrypt(devKey, encReq, ModexE2EE.frameAad(devId, "c2s"))
        val metaLen =
            ((plainReq[1].toInt() and 0xFF) shl 24) or
                ((plainReq[2].toInt() and 0xFF) shl 16) or
                ((plainReq[3].toInt() and 0xFF) shl 8) or
                (plainReq[4].toInt() and 0xFF)
        val reqMeta =
            Json.parseToJsonElement(plainReq.copyOfRange(5, 5 + metaLen).decodeToString()).obj()
        assertEquals(reqIdA, reqMeta.str("id"))

        // Bound RPC response round-trip (raw binary + flate-compressed binary)
        val bodyText = """{"ok":true,"payload":"${"bind1-rpc-".repeat(80)}"}"""
        for (compress in listOf(false, true)) {
            val plainResp =
                encodeBinaryRpcResponsePlain(
                    status = 200,
                    headers = mapOf("Content-Type" to "application/json"),
                    body = bodyText.encodeToByteArray(),
                    compress = compress,
                )
            val boundEnc =
                ModexE2EE.encrypt(devKey, plainResp, ModexE2EE.frameBoundAad(devId, "s2c", reqIdA))

            val dec = ModexE2EE.decryptRpcResponse(boundEnc, devId, devKey, boundReqId = reqIdA)
            assertEquals(200, dec.status)
            assertEquals(bodyText, dec.body.decodeToString())

            // Cross-reqID substitution MUST fail GCM auth
            assertThrows(javax.crypto.AEADBadTagException::class.java) {
                ModexE2EE.decryptRpcResponse(boundEnc, devId, devKey, boundReqId = reqIdB)
            }
            // Legacy unbound AAD MUST NOT decrypt a bind1 response
            assertThrows(javax.crypto.AEADBadTagException::class.java) {
                ModexE2EE.decryptRpcResponse(boundEnc, devId, devKey, boundReqId = null)
            }
        }

        // Unbound-AAD downgrade attack: client requested bind1 (boundReqId = reqIdA),
        // relay stripped bind1 so host encrypted with legacy unbound s2c AAD -> MUST fail GCM auth!
        val legacyPlain =
            encodeBinaryRpcResponsePlain(
                status = 200,
                headers = mapOf("Content-Type" to "application/json"),
                body = """{"ok":true}""".encodeToByteArray(),
            )
        val legacyEnc = ModexE2EE.encrypt(devKey, legacyPlain, ModexE2EE.frameAad(devId, "s2c"))
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            ModexE2EE.decryptRpcResponse(legacyEnc, devId, devKey, boundReqId = reqIdA)
        }
        // Empty non-null boundReqId MUST fail closed instead of silently falling back to legacy AAD
        assertThrows(IllegalArgumentException::class.java) {
            ModexE2EE.decryptRpcResponse(legacyEnc, devId, devKey, boundReqId = "")
        }
        // Legacy mode (boundReqId = null) decrypts legacy host response cleanly
        val legacyDec = ModexE2EE.decryptRpcResponse(legacyEnc, devId, devKey, boundReqId = null)
        assertEquals(200, legacyDec.status)
        assertEquals("""{"ok":true}""", legacyDec.body.decodeToString())
    }

    @Test
    fun bind1StreamRoundTripRejectsWrongReqIdWrongSeqAndUnboundDowngrade() {
        val devId = "dev-bind1-stream"
        val devKey = ByteArray(32) { (it + 37).toByte() }
        val streamReqA = "bind1-stream-aaaa0001"
        val streamReqB = "bind1-stream-bbbb0002"

        // Exact AAD byte-for-byte parity with host/internal/e2ee/crypto.go FrameBoundSeqAAD
        assertEquals(
            "modex-e2ee-v1:dev-bind1-stream:stream-s2c:$streamReqA:0",
            ModexE2EE.frameBoundSeqAad(" $devId ", "stream-s2c", " $streamReqA ", 0L).decodeToString(),
        )
        assertEquals(
            "modex-e2ee-v1:dev-bind1-stream:stream-s2c:$streamReqA:42",
            ModexE2EE.frameBoundSeqAad(devId, "stream-s2c", streamReqA, 42L).decodeToString(),
        )
        assertThrows(IllegalArgumentException::class.java) {
            ModexE2EE.frameBoundSeqAad(devId, "stream-s2c", streamReqA, -1L)
        }
        assertThrows(IllegalArgumentException::class.java) {
            ModexE2EE.frameBoundSeqAad(devId, "stream-s2c", "bad:stream", 0L)
        }

        // Normal & realtime stream-open payloads embed exact reqID and reject malformed reqIDs
        val encChatOpen =
            ModexE2EE.encryptStreamOpen(
                relayBaseUrl = "https://r-a1b2c3d4.hk1.modex.page",
                deviceId = devId,
                key = devKey,
                token = code,
                thread = "thr-bind1",
                grant = "gv1",
                requestId = streamReqA,
            )
        val chatOpenObj =
            Json.parseToJsonElement(
                    ModexE2EE.decrypt(devKey, encChatOpen, ModexE2EE.frameAad(devId, "stream-open"))
                        .decodeToString()
                )
                .obj()
        assertEquals(streamReqA, chatOpenObj.str("id"))
        assertEquals("thr-bind1", chatOpenObj.str("thread"))

        val encRtOpen =
            ModexE2EE.encryptRealtimeStreamOpen(
                relayBaseUrl = "https://r-a1b2c3d4.hk1.modex.page",
                deviceId = devId,
                key = devKey,
                token = code,
                sessionId = "rt-bind1-1",
                grant = "gv1",
                requestId = streamReqB,
            )
        val rtOpenObj =
            Json.parseToJsonElement(
                    ModexE2EE.decrypt(devKey, encRtOpen, ModexE2EE.frameAad(devId, "stream-open"))
                        .decodeToString()
                )
                .obj()
        assertEquals(streamReqB, rtOpenObj.str("id"))
        assertEquals("rt-bind1-1", rtOpenObj.str("session"))
        assertEquals("/v1/realtime/events", rtOpenObj.str("path"))

        assertThrows(IllegalArgumentException::class.java) {
            ModexE2EE.encryptStreamOpen(
                relayBaseUrl = "https://r-a1b2c3d4.hk1.modex.page",
                deviceId = devId,
                key = devKey,
                token = code,
                thread = "thr-1",
                grant = "gv1",
                requestId = "bad:req:id",
            )
        }

        // Sequenced raw + flate-compressed bind1 SSE frame round-trip
        val event0 = """{"kind":"snapshot","text":"first-bound-frame"}"""
        val event1 = """{"kind":"delta","text":"${"second-bound-frame-".repeat(60)}"}"""
        val frame0Enc =
            ModexE2EE.encrypt(
                devKey,
                encodeStreamPayload(event0, compress = false),
                ModexE2EE.frameBoundSeqAad(devId, "stream-s2c", streamReqA, 0L),
            )
        val frame1Enc =
            ModexE2EE.encrypt(
                devKey,
                encodeStreamPayload(event1, compress = true),
                ModexE2EE.frameBoundSeqAad(devId, "stream-s2c", streamReqA, 1L),
            )
        val b64Frame0 = ModexE2EE.base64UrlEncode(frame0Enc)
        val b64Frame1 = ModexE2EE.base64UrlEncode(frame1Enc)

        assertEquals(event0, ModexE2EE.decryptStreamEventLine(b64Frame0, devId, devKey, 0L, boundReqId = streamReqA))
        assertEquals(event1, ModexE2EE.decryptStreamEventLine(b64Frame1, devId, devKey, 1L, boundReqId = streamReqA))

        // Wrong stream reqID MUST fail GCM auth
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            ModexE2EE.decryptStreamEventLine(b64Frame0, devId, devKey, 0L, boundReqId = streamReqB)
        }
        // Wrong seq MUST fail GCM auth
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            ModexE2EE.decryptStreamEventLine(b64Frame0, devId, devKey, 1L, boundReqId = streamReqA)
        }
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            ModexE2EE.decryptStreamEventLine(b64Frame1, devId, devKey, 0L, boundReqId = streamReqA)
        }

        // Unbound-AAD downgrade attack on stream: legacy stream-s2c:0 frame MUST fail when bind1 requested
        val legacyFrame0 =
            ModexE2EE.encrypt(
                devKey,
                encodeStreamPayload(event0, compress = false),
                ModexE2EE.frameSeqAad(devId, "stream-s2c", 0L),
            )
        val b64Legacy0 = ModexE2EE.base64UrlEncode(legacyFrame0)
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            ModexE2EE.decryptStreamEventLine(b64Legacy0, devId, devKey, 0L, boundReqId = streamReqA)
        }
        // Empty non-null boundReqId MUST fail closed instead of downgrading to legacy AAD
        assertThrows(IllegalArgumentException::class.java) {
            ModexE2EE.decryptStreamEventLine(b64Legacy0, devId, devKey, 0L, boundReqId = "")
        }
        // Legacy mode (boundReqId = null) decrypts legacy stream frames cleanly
        assertEquals(event0, ModexE2EE.decryptStreamEventLine(b64Legacy0, devId, devKey, 0L, boundReqId = null))
    }

    @Test
    fun bind1CapabilityNegotiationHealthzStickyUpgradeAndLegacyFallback() {
        val relayA = "https://r-aaaa1111.hk1.modex.page"
        val relayAMigrated = "https://r-aaaa1111.sg1.modex.page"
        val gwA = "gw_aaaa111122223333"
        val relayB = "https://r-bbbb2222.hk1.modex.page"
        val gwB = "gw_bbbb222233334444"

        try {
            ModexE2EE.clearCapabilities()

            // Header token parsing (exact case-insensitive token matching, not substring)
            assertTrue(ModexE2EE.capsHeaderSupportsBind1("req-bin2,replay-v1,stream-sse1,bind-v1"))
            assertTrue(ModexE2EE.capsHeaderSupportsBind1("REQ-BIN2, BIND-V1"))
            assertFalse(ModexE2EE.capsHeaderSupportsBind1("req-bin2,replay-v1,stream-sse1"))
            assertFalse(ModexE2EE.capsHeaderSupportsBind1("bind-v10,not-bind-v1"))
            assertFalse(ModexE2EE.capsHeaderSupportsBind1(null))
            assertFalse(ModexE2EE.capsHeaderSupportsBind1(""))

            // Accept-Enc header builders
            assertEquals("bin2,flate", ModexE2EE.rpcAcceptEncHeader(useBind1 = false))
            assertEquals("bin2,flate,bind1", ModexE2EE.rpcAcceptEncHeader(useBind1 = true))
            assertEquals("flate", ModexE2EE.streamAcceptEncHeader(useBind1 = false))
            assertEquals("flate,bind1", ModexE2EE.streamAcceptEncHeader(useBind1 = true))

            // Unknown host defaults to legacy (false)
            assertFalse(ModexE2EE.supportsBind1(relayA, gwA))
            assertFalse(ModexE2EE.supportsBind1(relayB, gwB))

            // /healthz JSON "enc": [..., "bind1"] activates bind1 even without X-Modex-E2EE-Caps,
            // and mismatched gateway_id is strictly ignored!
            val hardenedHealthz =
                Json.parseToJsonElement(
                        """{"status":"ok","e2ee":true,"enc":["bin2","flate","stream-sse1","bind1"],"gateway_id":"$gwA"}"""
                    )
                    .jsonObject
            assertFalse(RelayPoolResolver.verifyAndRecordHealthz(relayA, gwB, "req-bin2,bind-v1", hardenedHealthz))
            assertFalse(ModexE2EE.supportsBind1(relayA, gwA))
            assertFalse(ModexE2EE.supportsBind1(relayA, gwB))

            assertTrue(RelayPoolResolver.verifyAndRecordHealthz(relayA, gwA, null, hardenedHealthz))
            assertTrue(ModexE2EE.supportsBind1(relayA, gwA))
            // Same gateway migrated to another relay pool node inherits bind1 via gateway_id
            assertTrue(ModexE2EE.supportsBind1(relayAMigrated, gwA))
            // Distinct legacy gateway remains unaffected
            assertFalse(ModexE2EE.supportsBind1(relayB, gwB))

            // Stripped / missing X-Modex-E2EE-Caps on a subsequent response MUST NOT downgrade gwA
            ModexE2EE.recordCapabilities(relayA, gwA, null)
            assertTrue(ModexE2EE.supportsBind1(relayA, gwA))
            ModexE2EE.recordCapabilities(relayA, gwA, "req-bin2,replay-v1,stream-sse1")
            assertTrue(ModexE2EE.supportsBind1(relayA, gwA))

            // Legacy host (gwB) stays false when /healthz & caps omit bind1/bind-v1,
            // and seamlessly upgrades (false -> true) if host later advertises bind-v1
            val legacyHealthz =
                Json.parseToJsonElement(
                        """{"status":"ok","e2ee":true,"enc":["bin2","flate","stream-sse1"],"gateway_id":"$gwB"}"""
                    )
                    .jsonObject
            assertTrue(
                RelayPoolResolver.verifyAndRecordHealthz(
                    relayB,
                    gwB,
                    "req-bin2,replay-v1,stream-sse1",
                    legacyHealthz,
                )
            )
            assertFalse(ModexE2EE.supportsBind1(relayB, gwB))

            ModexE2EE.recordCapabilities(relayB, gwB, "req-bin2,replay-v1,stream-sse1,bind-v1")
            assertTrue(ModexE2EE.supportsBind1(relayB, gwB))

            // Cross-key anti-downgrade ratchet: host upgraded while gatewayId == null MUST stay true
            // when a subsequent response with gatewayId != null arrives with stripped/missing or
            // non-bind1 X-Modex-E2EE-Caps (never shadow host=true with gw=false).
            val relayC = "https://r-cccc3333.hk1.modex.page"
            val relayCMigrated = "https://r-cccc3333.sg1.modex.page"
            val gwC = "gw_cccc333344445555"
            assertTrue(
                ModexE2EE.recordCapabilities(
                    relayBaseUrl = relayC,
                    gatewayId = null,
                    capsHeader = "req-bin2,replay-v1,stream-sse1,bind-v1",
                )
            )
            assertTrue(ModexE2EE.supportsBind1(relayC, gwC))
            assertTrue(ModexE2EE.recordCapabilities(relayC, gwC, null))
            assertTrue(ModexE2EE.supportsBind1(relayC, gwC))
            assertTrue(ModexE2EE.supportsBind1(relayCMigrated, gwC))
            assertTrue(ModexE2EE.recordCapabilities(relayC, gwC, "req-bin2,replay-v1,stream-sse1"))
            assertTrue(ModexE2EE.supportsBind1(relayC, gwC))

            // Reverse cross-key propagation: gatewayId upgraded first, then host arrives without bind-v1
            val relayD = "https://r-dddd4444.hk1.modex.page"
            val gwD = "gw_dddd444455556666"
            assertTrue(ModexE2EE.recordCapabilities(null, gwD, "req-bin2,bind-v1"))
            assertTrue(ModexE2EE.recordCapabilities(relayD, gwD, "req-bin2"))
            assertTrue(ModexE2EE.supportsBind1(relayD, gwD))
            assertTrue(ModexE2EE.supportsBind1(relayD, null))

            // Blank/null caps on an unknown gateway must not seed false cache entries
            val sizeBeforeBlank = ModexE2EE.capabilityCacheSize()
            assertFalse(ModexE2EE.recordCapabilities("https://r-eeee5555.hk1.modex.page", "gw_eeee555566667777", null))
            assertEquals(sizeBeforeBlank, ModexE2EE.capabilityCacheSize())

            // Clearing a single host/gateway resets only that entry; cache remains bounded
            ModexE2EE.clearCapabilities(relayB, gwB)
            assertFalse(ModexE2EE.supportsBind1(relayB, gwB))
            assertTrue(ModexE2EE.supportsBind1(relayA, gwA))

            repeat(ModexE2EE.MAX_CAPABILITY_ENTRIES + 24) { idx ->
                ModexE2EE.recordCapabilities(
                    relayBaseUrl = "https://r-cap$idx.hk1.modex.page",
                    gatewayId = "gw_cap_$idx",
                    capsHeader = if (idx % 2 == 0) "req-bin2,bind-v1" else "req-bin2",
                )
            }
            assertTrue(ModexE2EE.capabilityCacheSize() <= ModexE2EE.MAX_CAPABILITY_ENTRIES)
        } finally {
            ModexE2EE.clearCapabilities()
        }
    }

    @Test
    fun gatewayRelayEndToEndBind1NegotiationStreamsAndDowngradeRejection() = runBlocking {
        val devKey = ByteArray(32) { (it + 53).toByte() }
        val devKeyB64 = ModexE2EE.base64UrlEncode(devKey)
        val devId = "dev-e2e-bind1"
        val (_, gwPubHardened) = ModexE2EE.generateEphemeralKeyPair()
        val gwIdHardened = ModexE2EE.deriveGatewayId(gwPubHardened)!!
        val (_, gwPubLegacy) = ModexE2EE.generateEphemeralKeyPair()
        val gwIdLegacy = ModexE2EE.deriveGatewayId(gwPubLegacy)!!

        val rpcAcceptEncSeen = CopyOnWriteArrayList<String>()
        val streamAcceptEncSeen = CopyOnWriteArrayList<String>()
        val streamOpenPathsSeen = CopyOnWriteArrayList<String>()
        val simulateRelayStripBind1 = AtomicBoolean(false)
        val omitCapsHeader = AtomicBoolean(false)

        fun startMockGateway(hardened: Boolean): Pair<HttpServer, String> {
            val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
            server.createContext("/v1/e2ee/rpc") { ex ->
                try {
                    val encHeader = ex.requestHeaders.getFirst(ModexE2EE.HEADER_ACCEPT_ENC).orEmpty()
                    rpcAcceptEncSeen.add(encHeader)
                    val encBody = ex.requestBody.readBytes()
                    val plain = ModexE2EE.decrypt(devKey, encBody, ModexE2EE.frameAad(devId, "c2s"))
                    val metaLen =
                        ((plain[1].toInt() and 0xFF) shl 24) or
                            ((plain[2].toInt() and 0xFF) shl 16) or
                            ((plain[3].toInt() and 0xFF) shl 8) or
                            (plain[4].toInt() and 0xFF)
                    val meta =
                        Json.parseToJsonElement(plain.copyOfRange(5, 5 + metaLen).decodeToString())
                            .jsonObject
                    val reqId = meta.str("id")
                    val useBind =
                        hardened &&
                            !simulateRelayStripBind1.get() &&
                            ModexE2EE.headerContainsToken(encHeader, ModexE2EE.ENC_BIND1)
                    val aad =
                        if (useBind) ModexE2EE.frameBoundAad(devId, "s2c", reqId)
                        else ModexE2EE.frameAad(devId, "s2c")
                    val respPlain =
                        encodeBinaryRpcResponsePlain(
                            status = 200,
                            headers = mapOf("Content-Type" to "application/json"),
                            body = """{"ok":true,"bound":$useBind}""".encodeToByteArray(),
                        )
                    val respEnc = ModexE2EE.encrypt(devKey, respPlain, aad)
                    if (hardened && !omitCapsHeader.get()) {
                        ex.responseHeaders.add(
                            ModexE2EE.HEADER_CAPS,
                            "req-bin2,replay-v1,stream-sse1,bind-v1",
                        )
                    } else if (!hardened) {
                        ex.responseHeaders.add(ModexE2EE.HEADER_CAPS, "req-bin2,replay-v1,stream-sse1")
                    }
                    ex.responseHeaders.add("Content-Type", "application/octet-stream")
                    ex.sendResponseHeaders(200, respEnc.size.toLong())
                    ex.responseBody.use { it.write(respEnc) }
                } catch (e: Exception) {
                    val msg = (e.message ?: "err").encodeToByteArray()
                    ex.sendResponseHeaders(500, msg.size.toLong())
                    ex.responseBody.use { it.write(msg) }
                }
            }
            server.createContext("/v1/e2ee/stream") { ex ->
                try {
                    val encHeader = ex.requestHeaders.getFirst(ModexE2EE.HEADER_ACCEPT_ENC).orEmpty()
                    streamAcceptEncSeen.add(encHeader)
                    val encOpen = ex.requestBody.readBytes()
                    val openObj =
                        Json.parseToJsonElement(
                                ModexE2EE.decrypt(
                                        devKey,
                                        encOpen,
                                        ModexE2EE.frameAad(devId, "stream-open"),
                                    )
                                    .decodeToString()
                            )
                            .jsonObject
                    val reqId = openObj.str("id")
                    val streamPath = openObj.str("path").ifBlank { "/v1/events" }
                    streamOpenPathsSeen.add(streamPath)
                    val useBind =
                        hardened &&
                            !simulateRelayStripBind1.get() &&
                            ModexE2EE.headerContainsToken(encHeader, ModexE2EE.ENC_BIND1)
                    val events =
                        listOf(
                            """{"kind":"snapshot","path":"$streamPath","bound":$useBind}""",
                            """{"kind":"delta","seq":1,"bound":$useBind}""",
                        )
                    val sseOut = StringBuilder()
                    events.forEachIndexed { idx, jsonLine ->
                        val aad =
                            if (useBind) {
                                ModexE2EE.frameBoundSeqAad(devId, "stream-s2c", reqId, idx.toLong())
                            } else {
                                ModexE2EE.frameSeqAad(devId, "stream-s2c", idx.toLong())
                            }
                        val frameEnc =
                            ModexE2EE.encrypt(devKey, encodeStreamPayload(jsonLine, compress = idx == 1), aad)
                        sseOut.append("data: ").append(ModexE2EE.base64UrlEncode(frameEnc)).append("\n\n")
                    }
                    val bytes = sseOut.toString().encodeToByteArray()
                    if (hardened && !omitCapsHeader.get()) {
                        ex.responseHeaders.add(
                            ModexE2EE.HEADER_CAPS,
                            "req-bin2,replay-v1,stream-sse1,bind-v1",
                        )
                    } else if (!hardened) {
                        ex.responseHeaders.add(ModexE2EE.HEADER_CAPS, "req-bin2,replay-v1,stream-sse1")
                    }
                    ex.responseHeaders.add("Content-Type", "text/event-stream; charset=utf-8")
                    ex.sendResponseHeaders(200, bytes.size.toLong())
                    ex.responseBody.use { it.write(bytes) }
                } catch (e: Exception) {
                    val msg = (e.message ?: "err").encodeToByteArray()
                    ex.sendResponseHeaders(500, msg.size.toLong())
                    ex.responseBody.use { it.write(msg) }
                }
            }
            server.start()
            return server to "http://127.0.0.1:${server.address.port}"
        }

        val (hardenedServer, hardenedUrl) = startMockGateway(hardened = true)
        val (legacyServer, legacyUrl) = startMockGateway(hardened = false)
        try {
            ModexE2EE.clearCapabilities()

            val hardenedHost =
                Host(
                    emptyList(),
                    47357,
                    fp,
                    "https://r-a1b2c3d4.hk1.modex.page",
                    gwPubHardened,
                    gwIdHardened,
                )
            val hardenedGw = Gateway(Device(devId, hardenedHost, code, "Mac-Hardened", e2eeKey = devKeyB64))

            // 1. Cold RPC #1 omits bind1, succeeds on legacy AAD, and learns bind-v1 from X-Modex-E2EE-Caps
            val r1 =
                hardenedGw.sendViaRelayRaw(
                    mergedHost = hardenedHost,
                    relayUrl = hardenedUrl,
                    devId = devId,
                    devKey = devKey,
                    tok = code,
                    path = "ping",
                    params = emptyMap(),
                    grant = "",
                    method = "GET",
                    bodyBytes = null,
                    allowFailover = false,
                )
            assertEquals("bin2,flate", rpcAcceptEncSeen[0])
            assertFalse(Json.parseToJsonElement(r1.decodeToString()).obj().flag("bound"))
            assertTrue(ModexE2EE.supportsBind1(hardenedUrl, gwIdHardened))

            // 2. RPC #2 automatically negotiates bind1 and decrypts under s2c:<reqID>
            val r2 =
                hardenedGw.sendViaRelayRaw(
                    mergedHost = hardenedHost,
                    relayUrl = hardenedUrl,
                    devId = devId,
                    devKey = devKey,
                    tok = code,
                    path = "ping",
                    params = emptyMap(),
                    grant = "",
                    method = "GET",
                    bodyBytes = null,
                    allowFailover = false,
                )
            assertEquals("bin2,flate,bind1", rpcAcceptEncSeen[1])
            assertTrue(Json.parseToJsonElement(r2.decodeToString()).obj().flag("bound"))

            // 3. Stripping X-Modex-E2EE-Caps on RPC #3 MUST NOT downgrade RPC #4
            omitCapsHeader.set(true)
            hardenedGw.sendViaRelayRaw(
                mergedHost = hardenedHost,
                relayUrl = hardenedUrl,
                devId = devId,
                devKey = devKey,
                tok = code,
                path = "ping",
                params = emptyMap(),
                grant = "",
                method = "GET",
                bodyBytes = null,
                allowFailover = false,
            )
            assertEquals("bin2,flate,bind1", rpcAcceptEncSeen[2])
            assertTrue(ModexE2EE.supportsBind1(hardenedUrl, gwIdHardened))
            omitCapsHeader.set(false)

            // 4. Normal event stream AND realtime voice stream both negotiate flate,bind1
            val chatFrames =
                hardenedGw
                    .relayEventStream(
                        relayUrl = hardenedUrl,
                        gatewayId = gwIdHardened,
                        devId = devId,
                        devKey = devKey,
                        tok = code,
                        thread = "thr-1",
                        session = null,
                        path = null,
                        version = "gv1",
                    )
                    .toList()
            assertEquals(2, chatFrames.size)
            assertTrue(chatFrames[0].flag("bound"))
            assertTrue(chatFrames[1].flag("bound"))
            assertEquals("flate,bind1", streamAcceptEncSeen[0])
            assertEquals("/v1/events", streamOpenPathsSeen[0])

            val rtFrames =
                hardenedGw
                    .relayEventStream(
                        relayUrl = hardenedUrl,
                        gatewayId = gwIdHardened,
                        devId = devId,
                        devKey = devKey,
                        tok = code,
                        thread = "",
                        session = "rt-sess-1",
                        path = "/v1/realtime/events",
                        version = "gv1",
                    )
                    .toList()
            assertEquals(2, rtFrames.size)
            assertTrue(rtFrames[0].flag("bound"))
            assertEquals("/v1/realtime/events", rtFrames[0].str("path"))
            assertEquals("flate,bind1", streamAcceptEncSeen[1])
            assertEquals("/v1/realtime/events", streamOpenPathsSeen[1])

            // 5. Active relay strip-downgrade attack MUST fail closed (zero unbound fallback!)
            simulateRelayStripBind1.set(true)
            val rpcReadErr =
                assertThrows(GatewayException::class.java) {
                    runBlocking {
                        hardenedGw.sendViaRelayRaw(
                            mergedHost = hardenedHost,
                            relayUrl = hardenedUrl,
                            devId = devId,
                            devKey = devKey,
                            tok = code,
                            path = "ping",
                            params = emptyMap(),
                            grant = "",
                            method = "GET",
                            bodyBytes = null,
                            allowFailover = false,
                        )
                    }
                }
            assertEquals(Fault.INVALID, rpcReadErr.fault)

            val rpcWriteErr =
                assertThrows(GatewayException::class.java) {
                    runBlocking {
                        hardenedGw.sendViaRelayRaw(
                            mergedHost = hardenedHost,
                            relayUrl = hardenedUrl,
                            devId = devId,
                            devKey = devKey,
                            tok = code,
                            path = "action",
                            params = emptyMap(),
                            grant = "gv1",
                            method = "POST",
                            bodyBytes = "{}".encodeToByteArray(),
                            allowFailover = false,
                        )
                    }
                }
            assertEquals(Fault.UNKNOWN, rpcWriteErr.fault)

            val chatDowngradeErr =
                assertThrows(GatewayException::class.java) {
                    runBlocking {
                        hardenedGw
                            .relayEventStream(
                                relayUrl = hardenedUrl,
                                gatewayId = gwIdHardened,
                                devId = devId,
                                devKey = devKey,
                                tok = code,
                                thread = "thr-1",
                                session = null,
                                path = null,
                                version = "gv1",
                            )
                            .toList()
                    }
                }
            assertEquals(Fault.INVALID, chatDowngradeErr.fault)

            val rtDowngradeErr =
                assertThrows(GatewayException::class.java) {
                    runBlocking {
                        hardenedGw
                            .relayEventStream(
                                relayUrl = hardenedUrl,
                                gatewayId = gwIdHardened,
                                devId = devId,
                                devKey = devKey,
                                tok = code,
                                thread = "",
                                session = "rt-sess-1",
                                path = "/v1/realtime/events",
                                version = "gv1",
                            )
                            .toList()
                    }
                }
            assertEquals(Fault.INVALID, rtDowngradeErr.fault)
            simulateRelayStripBind1.set(false)

            // 6. Legacy v1 host remains 100% compatible across RPC, chat stream, and realtime stream
            rpcAcceptEncSeen.clear()
            streamAcceptEncSeen.clear()
            val legacyHost =
                Host(
                    emptyList(),
                    47357,
                    "ef".repeat(32),
                    "https://r-deadbeef.hk1.modex.page",
                    gwPubLegacy,
                    gwIdLegacy,
                )
            val legacyGw = Gateway(Device(devId, legacyHost, code, "Mac-Legacy", e2eeKey = devKeyB64))
            repeat(2) {
                val resp =
                    legacyGw.sendViaRelayRaw(
                        mergedHost = legacyHost,
                        relayUrl = legacyUrl,
                        devId = devId,
                        devKey = devKey,
                        tok = code,
                        path = "ping",
                        params = emptyMap(),
                        grant = "",
                        method = "GET",
                        bodyBytes = null,
                        allowFailover = false,
                    )
                assertFalse(Json.parseToJsonElement(resp.decodeToString()).obj().flag("bound"))
            }
            assertEquals(listOf("bin2,flate", "bin2,flate"), rpcAcceptEncSeen)
            assertFalse(ModexE2EE.supportsBind1(legacyUrl, gwIdLegacy))

            val legacyChat =
                legacyGw
                    .relayEventStream(
                        relayUrl = legacyUrl,
                        gatewayId = gwIdLegacy,
                        devId = devId,
                        devKey = devKey,
                        tok = code,
                        thread = "thr-legacy",
                        session = null,
                        path = null,
                        version = "gv1",
                    )
                    .toList()
            assertEquals(2, legacyChat.size)
            assertFalse(legacyChat[0].flag("bound"))

            val legacyRt =
                legacyGw
                    .relayEventStream(
                        relayUrl = legacyUrl,
                        gatewayId = gwIdLegacy,
                        devId = devId,
                        devKey = devKey,
                        tok = code,
                        thread = "",
                        session = "rt-legacy",
                        path = "/v1/realtime/events",
                        version = "gv1",
                    )
                    .toList()
            assertEquals(2, legacyRt.size)
            assertFalse(legacyRt[0].flag("bound"))
            assertEquals(listOf("flate", "flate"), streamAcceptEncSeen)
        } finally {
            hardenedServer.stop(0)
            legacyServer.stop(0)
            ModexE2EE.clearCapabilities()
        }
    }
}
