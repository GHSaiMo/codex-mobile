package page.modex.app

import java.io.ByteArrayOutputStream
import java.net.URLEncoder
import java.util.zip.Deflater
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
}
