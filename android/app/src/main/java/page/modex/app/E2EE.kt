package page.modex.app

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.math.BigInteger
import java.net.URI
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.Inflater
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.math.abs
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject

data class StreamSyncParams(
    val itemWindow: Int = 200,
    val sinceRev: String? = null,
    val anchorTurn: String? = null,
    val anchorItem: String? = null,
)

/**
 * Zero-knowledge end-to-end encryption (`modex-e2ee-v1`) matching Go `host/internal/e2ee` & iOS `ModexE2EE`:
 * - P-256 ECDH (`secp256r1`, 65B uncompressed SEC1 `0x04 || X(32) || Y(32)`)
 * - Single-block RFC 5869 HKDF-SHA256 (`HMAC(HMAC(salt, ikm), info || 0x01)`)
 * - AES-256-GCM (`nonce(12B) || ciphertext || tag(16B)`)
 */
object ModexE2EE {
    const val HEADER_DEVICE_ID = "X-Modex-E2EE-Device"
    const val HEADER_ACCEPT_ENC = "X-Modex-E2EE-Enc"
    const val HEADER_CLOUD_URL = "X-Modex-Cloud-URL"
    const val HEADER_LAN_ADDRESSES = "X-Modex-LAN-Addresses"
    const val SUPPORTED_ENC = "bin2,flate"
    const val FRAME_BIN_RAW: Byte = 0x01
    const val FRAME_BIN_FLATE: Byte = 0x02
    const val STREAM_FLAG_RAW: Byte = 0x00
    const val STREAM_FLAG_FLATE: Byte = 0x01

    private val PAIR_SALT = "modex-e2ee-pair-v1".toByteArray(Charsets.UTF_8)
    private const val DOMAIN_PREFIX = "modex-e2ee-v1"
    private const val DEVICE_INFO_PREFIX = "modex-e2ee-device-v1:"
    private const val MAX_INFLATE_BYTES = 65 * 1024 * 1024
    internal const val MAX_CLOCK_SKEW_MS = 24L * 60L * 60L * 1000L
    internal const val MAX_CLOCK_OFFSET_ENTRIES = 64
    internal const val CLOCK_PROBE_TOLERANCE_MS = 120_000L

    private val secureRandom = SecureRandom()
    private val clockOffsetsMs = ConcurrentHashMap<String, Long>()
    private val upgradeAttemptMs = ConcurrentHashMap<String, Long>()

    data class RuntimeRelayState(
        val pin: String,
        val relayUrl: String?,
        val e2eePub: String?,
        val gatewayId: String?,
        val e2eeKey: String?,
        val addresses: List<String>? = null,
        val port: Int? = null,
    )

    private val runtimeStates = ConcurrentHashMap<String, RuntimeRelayState>()
    private val persistHook = AtomicReference<((String, RuntimeRelayState) -> Unit)?>(null)

    private val p256Params: ECParameterSpec by lazy {
        val params = AlgorithmParameters.getInstance("EC")
        params.init(ECGenParameterSpec("secp256r1"))
        params.getParameterSpec(ECParameterSpec::class.java)
    }

    fun setPersistHandler(handler: ((deviceId: String, state: RuntimeRelayState) -> Unit)?) {
        persistHook.set(handler)
    }

    fun clearPersistHandlerIfMatches(handler: (deviceId: String, state: RuntimeRelayState) -> Unit) {
        persistHook.compareAndSet(handler, null)
    }

    fun parseLanAddressesHeader(raw: String?): List<String> {
        if (raw.isNullOrBlank()) return emptyList()
        val seen = LinkedHashSet<String>()
        for (part in raw.split(',')) {
            val ip = part.trim()
            if (Host.lan(ip)) {
                seen.add(ip)
                if (seen.size == 6) break
            }
        }
        return seen.toList()
    }

    fun latestState(deviceId: String?, host: Host, e2eeKey: String?): Pair<Host, String?> {
        if (deviceId.isNullOrBlank()) return host to e2eeKey
        val cached = runtimeStates[deviceId] ?: return host to e2eeKey
        if (cached.pin != host.pin) return host to e2eeKey
        val mergedAddresses =
            cached.addresses
                ?.filter(Host::lan)
                ?.distinct()
                ?.take(6)
                ?.takeIf { it.isNotEmpty() } ?: host.addresses
        val mergedPort = cached.port?.takeIf { it in 1024..65535 } ?: host.port
        val mergedHost =
            host.copy(
                addresses = mergedAddresses,
                port = mergedPort,
                relayUrl = cached.relayUrl?.takeIf { it.isNotBlank() } ?: host.relayUrl,
                e2eePub = host.e2eePub ?: cached.e2eePub,
                gatewayId = host.gatewayId ?: cached.gatewayId,
            )
        return mergedHost to (e2eeKey ?: cached.e2eeKey)
    }

    fun updateState(deviceId: String, state: RuntimeRelayState) {
        runtimeStates[deviceId] = state
        persistHook.get()?.invoke(deviceId, state)
    }

    fun forgetDevice(deviceId: String) {
        runtimeStates.remove(deviceId)
        upgradeAttemptMs.remove(deviceId)
    }

    fun shouldAttemptSilentUpgrade(deviceId: String, nowMs: Long = System.currentTimeMillis()): Boolean {
        val prev = upgradeAttemptMs[deviceId] ?: 0L
        if (nowMs - prev < 60_000L) return false
        upgradeAttemptMs[deviceId] = nowMs
        return true
    }

    // --- Clock Skew & Replay ---

    internal fun shouldAutoRetryClockSkew(writing: Boolean): Boolean = !writing

    internal fun isValidClockSkewCandidate(
        serverTsMs: Long,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean = serverTsMs > 0L && abs(serverTsMs - nowMs) <= MAX_CLOCK_SKEW_MS

    internal fun clockOffsetMs(host: String): Long =
        clockOffsetsMs[host.trim().lowercase()] ?: 0L

    internal fun clearClockSkew(host: String? = null) {
        if (host == null) {
            clockOffsetsMs.clear()
        } else {
            clockOffsetsMs.remove(host.trim().lowercase())
        }
    }

    fun adjustedTimestampMs(host: String, nowMs: Long = System.currentTimeMillis()): Long {
        val clean = host.trim().lowercase()
        return nowMs + (clockOffsetsMs[clean] ?: 0L)
    }

    fun recordClockSkew(
        host: String,
        serverTsMs: Long,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean {
        val clean = host.trim().lowercase()
        if (clean.isEmpty() || !isValidClockSkewCandidate(serverTsMs, nowMs)) return false
        if (!clockOffsetsMs.containsKey(clean) && clockOffsetsMs.size >= MAX_CLOCK_OFFSET_ENTRIES) {
            clockOffsetsMs.clear()
        }
        clockOffsetsMs[clean] = serverTsMs - nowMs
        return true
    }

    internal fun validateAuthenticatedPingTimestamp(
        decrypted: DecryptedRpcResponse,
        candidateServerTsMs: Long,
        nowMs: Long = System.currentTimeMillis(),
    ): Long? {
        if (decrypted.status != 200) return null
        if (!isValidClockSkewCandidate(candidateServerTsMs, nowMs)) return null
        val obj =
            runCatching { Json.parseToJsonElement(decrypted.body.decodeToString()).jsonObject }
                .getOrNull() ?: return null
        if (!obj.flag("ok")) return null
        val authTs = obj.int("ts") ?: return null
        if (!isValidClockSkewCandidate(authTs, nowMs)) return null
        if (abs(authTs - candidateServerTsMs) > CLOCK_PROBE_TOLERANCE_MS) return null
        return authTs
    }

    fun generateRequestId(): String {
        val bytes = ByteArray(16)
        secureRandom.nextBytes(bytes)
        return bytes.joinToString("") { "%02x".format(it) }
    }

    fun parseClockSkewServerTs(statusCode: Int, body: String): Long? {
        if (statusCode != 401 || body.isBlank()) return null
        return try {
            val obj = Json.parseToJsonElement(body).jsonObject
            if (obj.str("error") != "e2ee_replay_clock_skew") return null
            obj.int("server_ts_ms")?.takeIf { it > 0L }
        } catch (_: Exception) {
            null
        }
    }

    // --- Base64 & Primitives ---

    fun base64UrlEncode(data: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(data)

    fun decodeBase64Flexible(raw: String): ByteArray? {
        val s = raw.trim().replace('-', '+').replace('_', '/')
        if (s.isEmpty()) return null
        val padded =
            when (s.length % 4) {
                2 -> "$s=="
                3 -> "$s="
                else -> s
            }
        return try {
            Base64.getDecoder().decode(padded)
        } catch (_: Exception) {
            null
        }
    }

    fun isValidPublicKeyB64(raw: String): Boolean {
        val bytes = decodeBase64Flexible(raw) ?: return false
        if (bytes.size != 65 || bytes[0] != 0x04.toByte()) return false
        return try {
            val x = BigInteger(1, bytes.copyOfRange(1, 33))
            val y = BigInteger(1, bytes.copyOfRange(33, 65))
            KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), p256Params))
            true
        } catch (_: Exception) {
            false
        }
    }

    fun deriveGatewayId(pubB64: String): String? {
        val bytes = decodeBase64Flexible(pubB64) ?: return null
        if (bytes.size != 65 || bytes[0] != 0x04.toByte()) return null
        val hash = MessageDigest.getInstance("SHA-256").digest(bytes)
        return "gw_" + hash.copyOfRange(0, 8).joinToString("") { "%02x".format(it) }
    }

    private fun toUnsigned32Bytes(bi: BigInteger): ByteArray {
        val raw = bi.toByteArray()
        val out = ByteArray(32)
        when {
            raw.size == 32 -> System.arraycopy(raw, 0, out, 0, 32)
            raw.size > 32 -> System.arraycopy(raw, raw.size - 32, out, 0, 32)
            else -> System.arraycopy(raw, 0, out, 32 - raw.size, raw.size)
        }
        return out
    }

    fun generateEphemeralKeyPair(): Pair<KeyPair, String> {
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"), secureRandom)
        val kp = kpg.generateKeyPair()
        val w = (kp.public as ECPublicKey).w
        val sec1 = ByteArray(65)
        sec1[0] = 0x04
        System.arraycopy(toUnsigned32Bytes(w.affineX), 0, sec1, 1, 32)
        System.arraycopy(toUnsigned32Bytes(w.affineY), 0, sec1, 33, 32)
        return kp to base64UrlEncode(sec1)
    }

    fun sharedSecret(privateKey: PrivateKey, peerPubB64: String): ByteArray {
        val raw = decodeBase64Flexible(peerPubB64) ?: throw IllegalArgumentException("invalid pubkey")
        if (raw.size != 65 || raw[0] != 0x04.toByte()) throw IllegalArgumentException("invalid P-256 pubkey")
        val x = BigInteger(1, raw.copyOfRange(1, 33))
        val y = BigInteger(1, raw.copyOfRange(33, 65))
        val peerPub = KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), p256Params))
        val ka = KeyAgreement.getInstance("ECDH")
        ka.init(privateKey)
        ka.doPhase(peerPub, true)
        return ka.generateSecret()
    }

    fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray): ByteArray {
        val effectiveSalt = if (salt.isEmpty()) ByteArray(32) else salt
        val extract = Mac.getInstance("HmacSHA256")
        extract.init(SecretKeySpec(effectiveSalt, "HmacSHA256"))
        val prk = extract.doFinal(ikm)

        val expand = Mac.getInstance("HmacSHA256")
        expand.init(SecretKeySpec(prk, "HmacSHA256"))
        expand.update(info)
        expand.update(0x01.toByte())
        return expand.doFinal()
    }

    fun derivePairKey(sharedSecret: ByteArray, clientPubB64: String, gatewayPubB64: String): ByteArray {
        val info = "pair:${clientPubB64.trim()}:${gatewayPubB64.trim()}".toByteArray(Charsets.UTF_8)
        return hkdfSha256(sharedSecret, PAIR_SALT, info)
    }

    fun deriveDeviceKey(sharedSecret: ByteArray, salt: ByteArray, deviceId: String): ByteArray {
        val info = "$DEVICE_INFO_PREFIX${deviceId.trim()}".toByteArray(Charsets.UTF_8)
        return hkdfSha256(sharedSecret, salt, info)
    }

    fun frameAad(deviceId: String, direction: String): ByteArray =
        "$DOMAIN_PREFIX:${deviceId.trim()}:$direction".toByteArray(Charsets.UTF_8)

    fun frameSeqAad(deviceId: String, direction: String, seq: Long): ByteArray =
        "$DOMAIN_PREFIX:${deviceId.trim()}:$direction:$seq".toByteArray(Charsets.UTF_8)

    fun pairFrameAad(clientPubB64: String, direction: String): ByteArray =
        "modex-e2ee-pair-v1:${clientPubB64.trim()}:$direction".toByteArray(Charsets.UTF_8)

    fun encrypt(key: ByteArray, plaintext: ByteArray, aad: ByteArray): ByteArray {
        require(key.size == 32) { "invalid AES-256 key size" }
        val nonce = ByteArray(12).also { secureRandom.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        val ct = cipher.doFinal(plaintext)
        return ByteArray(12 + ct.size).also {
            System.arraycopy(nonce, 0, it, 0, 12)
            System.arraycopy(ct, 0, it, 12, ct.size)
        }
    }

    fun decrypt(key: ByteArray, frame: ByteArray, aad: ByteArray): ByteArray {
        require(key.size == 32) { "invalid AES-256 key size" }
        if (frame.size < 28) throw IllegalArgumentException("e2ee frame too short")
        val nonce = frame.copyOfRange(0, 12)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        return cipher.doFinal(frame, 12, frame.size - 12)
    }

    fun inflateRaw(data: ByteArray, offset: Int = 0, length: Int = data.size - offset): ByteArray {
        if (length <= 0) return ByteArray(0)
        val inflater = Inflater(true)
        try {
            inflater.setInput(data, offset, length)
            val out = ByteArrayOutputStream(minOf(length * 3, 64 * 1024))
            val buf = ByteArray(8192)
            while (!inflater.finished()) {
                val n = inflater.inflate(buf)
                if (n > 0) {
                    if (out.size() + n > MAX_INFLATE_BYTES) throw IOException("inflated payload exceeded cap")
                    out.write(buf, 0, n)
                } else if (inflater.needsInput() || inflater.needsDictionary()) {
                    break
                }
            }
            return out.toByteArray()
        } catch (e: java.util.zip.DataFormatException) {
            throw IOException("inflate failed: ${e.message}", e)
        } finally {
            inflater.end()
        }
    }

    // --- Envelopes ---

    data class DecryptedRpcResponse(val status: Int, val headers: Map<String, String>, val body: ByteArray)

    fun encryptPairEnvelope(code: String, name: String, gatewayPubB64: String): Triple<KeyPair, String, String> {
        val (kp, clientPub) = generateEphemeralKeyPair()
        val shared = sharedSecret(kp.private, gatewayPubB64)
        val pairKey = derivePairKey(shared, clientPub, gatewayPubB64)
        val inner = fields("code" to code, "name" to name).toString().encodeToByteArray()
        val cipher = encrypt(pairKey, inner, pairFrameAad(clientPub, "c2s"))
        val env =
            fields(
                    "client_pub" to clientPub,
                    "ciphertext" to Base64.getEncoder().encodeToString(cipher),
                )
                .toString()
        return Triple(kp, clientPub, env)
    }

    fun decryptPairEnvelope(
        outerJson: String,
        privateKey: PrivateKey,
        clientPubB64: String,
        gatewayPubB64: String,
    ): Pair<Int, Obj> {
        val outer = Json.parseToJsonElement(outerJson).jsonObject
        val enc = decodeBase64Flexible(outer.str("ciphertext")) ?: throw IOException("bad pair ciphertext")
        val shared = sharedSecret(privateKey, gatewayPubB64)
        val pairKey = derivePairKey(shared, clientPubB64, gatewayPubB64)
        val plain = decrypt(pairKey, enc, pairFrameAad(clientPubB64, "s2c")).decodeToString()
        val wrapped = Json.parseToJsonElement(plain).jsonObject
        val status = wrapped.int("status")?.toInt() ?: 200
        return status to wrapped["body"].obj()
    }

    fun encryptRpcRequest(
        relayBaseUrl: String,
        deviceId: String,
        key: ByteArray,
        token: String,
        innerPath: String,
        method: String,
        grant: String,
        body: ByteArray?,
        contentType: String = "application/json",
        extraHeaders: Map<String, String> = emptyMap(),
        timestampOverrideMs: Long? = null,
    ): ByteArray {
        val host = runCatching { URI(relayBaseUrl).host.orEmpty() }.getOrDefault("")
        val resolvedContentType = contentType.trim().ifBlank { "application/json" }
        val headerPairs = mutableListOf<Pair<String, Any?>>()
        extraHeaders.forEach { (k, v) -> if (k.isNotBlank() && v.isNotBlank()) headerPairs.add(k to v) }
        headerPairs.add("Authorization" to "Bearer $token")
        headerPairs.add("X-Modex-Grant" to grant.takeIf { it.isNotBlank() })
        headerPairs.add("Content-Type" to if (body != null) resolvedContentType else null)
        val headersObj = fields(*headerPairs.toTypedArray())
        val metaJson =
            fields(
                    "m" to method.uppercase(),
                    "p" to innerPath,
                    "h" to headersObj,
                    "ts" to (timestampOverrideMs ?: adjustedTimestampMs(host)),
                    "id" to generateRequestId(),
                )
                .toString()
                .encodeToByteArray()
        val rawBody = body ?: ByteArray(0)
        val frame = ByteArray(1 + 4 + metaJson.size + rawBody.size)
        frame[0] = FRAME_BIN_RAW
        val len = metaJson.size
        frame[1] = ((len ushr 24) and 0xFF).toByte()
        frame[2] = ((len ushr 16) and 0xFF).toByte()
        frame[3] = ((len ushr 8) and 0xFF).toByte()
        frame[4] = (len and 0xFF).toByte()
        System.arraycopy(metaJson, 0, frame, 5, len)
        if (rawBody.isNotEmpty()) System.arraycopy(rawBody, 0, frame, 5 + len, rawBody.size)
        return encrypt(key, frame, frameAad(deviceId, "c2s"))
    }

    fun decryptRpcResponse(encData: ByteArray, deviceId: String, key: ByteArray): DecryptedRpcResponse {
        val plain = decrypt(key, encData, frameAad(deviceId, "s2c"))
        if (plain.isEmpty()) throw IOException("empty E2EE response")
        val first = plain[0]
        if (first == FRAME_BIN_RAW || first == FRAME_BIN_FLATE) {
            val unpacked =
                if (first == FRAME_BIN_FLATE) inflateRaw(plain, 1, plain.size - 1)
                else plain.copyOfRange(1, plain.size)
            if (unpacked.size < 4) throw IOException("truncated binary E2EE response")
            val metaLen =
                ((unpacked[0].toInt() and 0xFF) shl 24) or
                    ((unpacked[1].toInt() and 0xFF) shl 16) or
                    ((unpacked[2].toInt() and 0xFF) shl 8) or
                    (unpacked[3].toInt() and 0xFF)
            if (metaLen < 2 || metaLen > unpacked.size - 4) throw IOException("invalid binary metaLen")
            val metaObj =
                Json.parseToJsonElement(unpacked.copyOfRange(4, 4 + metaLen).decodeToString()).jsonObject
            val status = metaObj.int("s")?.toInt() ?: 200
            val hdrs = metaObj["h"].obj().entries.associate { (k, v) -> k to (v as? kotlinx.serialization.json.JsonPrimitive)?.content.orEmpty() }
            val body = unpacked.copyOfRange(4 + metaLen, unpacked.size)
            return DecryptedRpcResponse(status, hdrs, body)
        }
        val obj = Json.parseToJsonElement(plain.decodeToString()).jsonObject
        val status = obj.int("s")?.toInt() ?: 200
        val hdrs = obj["h"].obj().entries.associate { (k, v) -> k to (v as? kotlinx.serialization.json.JsonPrimitive)?.content.orEmpty() }
        val b64 = obj.str("b")
        val body = if (b64.isNotEmpty()) (decodeBase64Flexible(b64) ?: throw IOException("bad body b64")) else ByteArray(0)
        return DecryptedRpcResponse(status, hdrs, body)
    }

    fun encryptStreamOpen(
        relayBaseUrl: String,
        deviceId: String,
        key: ByteArray,
        token: String,
        thread: String = "",
        grant: String = "",
        session: String? = null,
        path: String? = null,
        sync: StreamSyncParams? = null,
    ): ByteArray {
        val host = runCatching { URI(relayBaseUrl).host.orEmpty() }.getOrDefault("")
        val payload =
            fields(
                    "thread" to thread.takeIf { it.isNotBlank() },
                    "session" to session?.takeIf { it.isNotBlank() },
                    "path" to path?.takeIf { it.isNotBlank() },
                    "grant" to grant.takeIf { it.isNotBlank() },
                    "itemWindow" to sync?.itemWindow?.takeIf { it > 0 },
                    "sinceRev" to sync?.sinceRev?.takeIf { it.isNotBlank() },
                    "anchorTurn" to sync?.anchorTurn?.takeIf { it.isNotBlank() },
                    "anchorItem" to sync?.anchorItem?.takeIf { it.isNotBlank() },
                    "auth" to "Bearer $token",
                    "ts" to adjustedTimestampMs(host),
                    "id" to generateRequestId(),
                )
                .toString()
                .encodeToByteArray()
        return encrypt(key, payload, frameAad(deviceId, "stream-open"))
    }

    fun encryptRealtimeStreamOpen(
        relayBaseUrl: String,
        deviceId: String,
        key: ByteArray,
        token: String,
        sessionId: String,
        grant: String,
    ): ByteArray =
        encryptStreamOpen(
            relayBaseUrl = relayBaseUrl,
            deviceId = deviceId,
            key = key,
            token = token,
            thread = "",
            grant = grant,
            session = sessionId,
            path = "/v1/realtime/events",
        )

    fun decryptStreamEventLine(b64Frame: String, deviceId: String, key: ByteArray, seq: Long): String {
        val raw = decodeBase64Flexible(b64Frame) ?: throw IOException("bad sse b64")
        val plain = decrypt(key, raw, frameSeqAad(deviceId, "stream-s2c", seq))
        if (plain.isEmpty()) throw IOException("empty sse frame")
        val jsonBytes =
            when (plain[0]) {
                STREAM_FLAG_RAW -> plain.copyOfRange(1, plain.size)
                STREAM_FLAG_FLATE -> inflateRaw(plain, 1, plain.size - 1)
                else -> throw IOException("unknown sse flag ${plain[0]}")
            }
        return jsonBytes.decodeToString()
    }
}
