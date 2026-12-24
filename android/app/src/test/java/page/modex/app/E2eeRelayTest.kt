package page.modex.app

import java.io.ByteArrayOutputStream
import java.net.URLEncoder
import java.util.zip.Deflater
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
}
