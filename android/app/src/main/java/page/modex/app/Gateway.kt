package page.modex.app

import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.Proxy
import java.net.URI
import java.net.URLEncoder
import java.net.UnknownHostException
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSession
import javax.net.ssl.X509TrustManager
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.internal.tls.OkHostnameVerifier
import okio.BufferedSink

internal fun leafSha256Hex(cert: X509Certificate): String =
    MessageDigest.getInstance("SHA-256").digest(cert.encoded).joinToString("") { "%02x".format(it) }

internal fun constantTimePinMatches(cert: X509Certificate, expectedPin: String): Boolean {
    val actual = leafSha256Hex(cert).encodeToByteArray()
    val expected = expectedPin.encodeToByteArray()
    return actual.size == 64 && MessageDigest.isEqual(actual, expected)
}

/**
 * The QR code pins the complete self-signed leaf DER SHA-256.
 * Validity period and self-signature remain strictly enforced.
 */
internal class LeafTrust(private val pin: String) : X509TrustManager {
    override fun checkClientTrusted(chain: Array<X509Certificate>, type: String): Unit =
        throw CertificateException()

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

    override fun checkServerTrusted(chain: Array<X509Certificate>, type: String) {
        val leaf = chain.firstOrNull() ?: throw CertificateException()
        if (!constantTimePinMatches(leaf, pin)) throw CertificateException()
        leaf.checkValidity()
        leaf.verify(leaf.publicKey)
    }
}

/**
 * Relaxes IP SAN hostname matching strictly for canonical RFC 1918 private IPv4 targets after
 * re-verifying the pinned leaf certificate SHA-256 fingerprint on the TLS session. Non-private
 * hosts (domains, public IPs, loopback) remain subject to `OkHostnameVerifier`.
 */
internal class PinnedLanHostnameVerifier(private val pin: String) : HostnameVerifier {
    override fun verify(hostname: String, session: SSLSession): Boolean {
        val leaf =
            runCatching { session.peerCertificates.firstOrNull() as? X509Certificate }
                .getOrNull() ?: return false
        if (!constantTimePinMatches(leaf, pin)) return false
        if (Host.lan(hostname)) return true
        return OkHostnameVerifier.verify(hostname, session)
    }
}

internal val sharedOkHttpBase: OkHttpClient by lazy {
    OkHttpClient.Builder()
        .retryOnConnectionFailure(false)
        .followRedirects(false)
        .followSslRedirects(false)
        .build()
}

private const val MAX_PINNED_CLIENT_CACHE = 32
private val pinnedClientsByPin = ConcurrentHashMap<String, OkHttpClient>()

internal fun pinned(host: Host): OkHttpClient {
    if (!host.valid()) fail(Fault.LINK)
    pinnedClientsByPin[host.pin]?.let { return it }
    val trust = LeafTrust(host.pin)
    val tls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
    val spec =
        ConnectionSpec.Builder(ConnectionSpec.MODERN_TLS).tlsVersions(TlsVersion.TLS_1_3).build()
    val created =
        sharedOkHttpBase
            .newBuilder()
            .sslSocketFactory(tls.socketFactory, trust)
            .hostnameVerifier(PinnedLanHostnameVerifier(host.pin))
            .connectionSpecs(listOf(spec))
            .proxy(Proxy.NO_PROXY)
            // Dedicated per-pin connection pool (never shared across different host pins),
            // expiring idle sockets before the gateway's 28 s idle timeout.
            .connectionPool(ConnectionPool(5, 18, TimeUnit.SECONDS))
            .retryOnConnectionFailure(false)
            .followRedirects(false)
            .followSslRedirects(false)
            .connectTimeout(4, TimeUnit.SECONDS)
            .writeTimeout(15, TimeUnit.SECONDS)
            .readTimeout(28, TimeUnit.SECONDS)
            .build()
    if (pinnedClientsByPin.size >= MAX_PINNED_CLIENT_CACHE) {
        val it = pinnedClientsByPin.entries.iterator()
        while (it.hasNext() && pinnedClientsByPin.size >= MAX_PINNED_CLIENT_CACHE) {
            val evicted = it.next()
            it.remove()
            evicted.value.connectionPool.evictAll()
        }
    }
    return pinnedClientsByPin.putIfAbsent(host.pin, created)?.also {
        created.connectionPool.evictAll()
    } ?: created
}

internal fun evictPinnedClient(pin: String) {
    pinnedClientsByPin.remove(pin)?.connectionPool?.evictAll()
}

private val relayHttpBase: OkHttpClient by lazy {
    sharedOkHttpBase
        .newBuilder()
        .connectionPool(ConnectionPool(5, 30, TimeUnit.SECONDS))
        .retryOnConnectionFailure(false)
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(10, TimeUnit.SECONDS)
        .writeTimeout(20, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()
}

private val relayHttpReads: OkHttpClient by lazy {
    relayHttpBase.newBuilder().retryOnConnectionFailure(true).build()
}

private val relayHttpStream: OkHttpClient by lazy {
    relayHttpReads
        .newBuilder()
        .callTimeout(0, TimeUnit.MILLISECONDS)
        .readTimeout(45, TimeUnit.SECONDS)
        .build()
}

internal class Once(
    private val data: ByteArray,
    private val mediaType: String = "application/json",
) : RequestBody() {
    override fun isOneShot() = true

    override fun contentType() = mediaType.toMediaType()

    override fun contentLength() = data.size.toLong()

    override fun writeTo(sink: BufferedSink) {
        sink.write(data)
    }
}

internal fun statusError(code: Int, write: Boolean, pairing: Boolean = false): Fault =
    when (code) {
        410 -> Fault.EXPIRED
        401 -> Fault.REVOKED
        403 -> Fault.DENIED
        409 -> Fault.CHANGED
        424 -> Fault.GIT
        422 -> Fault.MODEL
        400,
        404 -> Fault.REJECTED
        else ->
            when {
                pairing -> Fault.PAIR_UNKNOWN
                write -> Fault.UNKNOWN
                code == 503 -> Fault.SERVICE
                else -> Fault.REJECTED
            }
    }

internal fun normalizeGatewayPath(path: String): String {
    val trimmed = path.trim()
    return when {
        trimmed.startsWith("/v1/") -> trimmed.removePrefix("/v1/").trimStart('/')
        trimmed.startsWith("v1/") -> trimmed.removePrefix("v1/").trimStart('/')
        else -> trimmed.trimStart('/')
    }
}

internal const val MAX_ERROR_BODY_BYTES = 64L * 1024L
internal const val MAX_META_BODY_BYTES = 256L * 1024L
internal const val MAX_PAIR_BODY_BYTES = 1024L * 1024L

internal fun readBoundedBytes(
    body: ResponseBody?,
    maxBytes: Long,
    failOnOverflow: Boolean = true,
): ByteArray {
    if (body == null) return ByteArray(0)
    val limit = maxBytes.coerceAtLeast(1L)
    if (failOnOverflow) {
        val declared = body.contentLength()
        if (declared > limit) {
            throw IOException("response body exceeds $limit bytes")
        }
    }
    val source = body.source()
    return if (failOnOverflow) {
        if (source.request(limit + 1L)) {
            throw IOException("response body exceeds $limit bytes")
        }
        source.readByteArray()
    } else {
        if (source.request(limit)) {
            source.readByteArray(limit)
        } else {
            source.readByteArray()
        }
    }
}

internal fun readBoundedUtf8(
    body: ResponseBody?,
    maxBytes: Long,
    failOnOverflow: Boolean = true,
): String = readBoundedBytes(body, maxBytes, failOnOverflow).decodeToString()

internal fun classifyMidStreamError(e: IOException): Fault =
    if (e is SSLException) Fault.CERTIFICATE else Fault.OFFLINE

internal fun extractServerError(bytes: ByteArray): String? {
    if (bytes.isEmpty()) return null
    val snippet = bytes.copyOf(minOf(bytes.size, 4096)).decodeToString().trim()
    if (!snippet.startsWith("{")) return null
    return runCatching {
            val obj = Json.parseToJsonElement(snippet).jsonObject
            obj.str("error").ifBlank { obj.str("message") }.trim().take(240).ifBlank { null }
        }
        .getOrNull()
}

data class ActiveTransport(
    val kind: Kind,
    val endpoint: String,
    val rttMs: Int,
    val recordedAt: Long = System.currentTimeMillis(),
) {
    enum class Kind {
        LAN,
        RELAY,
    }

    val isLan: Boolean
        get() = kind == Kind.LAN

    val isRelay: Boolean
        get() = kind == Kind.RELAY

    val displayEndpoint: String
        get() =
            when (kind) {
                Kind.LAN -> endpoint
                Kind.RELAY ->
                    runCatching { URI(endpoint).host }.getOrNull()?.takeIf { it.isNotBlank() }
                        ?: endpoint
            }
}

internal object ModexRouteCache {
    const val POSITIVE_READ_TTL_MS = 15_000L
    const val POSITIVE_WRITE_TTL_MS = 5_000L
    const val NEGATIVE_TTL_MS = 6_000L

    sealed class Lookup {
        data class Hit(val ip: String) : Lookup()
        data object Unreachable : Lookup()
        data object Miss : Lookup()
    }

    private data class RouteEntry(val ip: String?, val recordedMonoMs: Long)

    private data class TransportStamp(
        val kind: ActiveTransport.Kind,
        val endpoint: String,
        val recordedMonoMs: Long,
        val probeRttMonoMs: Long = 0L,
    )

    private const val PROBE_RTT_HOLD_MS = 120_000L

    private val routes = ConcurrentHashMap<String, RouteEntry>()
    private val transports = ConcurrentHashMap<String, ActiveTransport>()
    private val transportStamps = ConcurrentHashMap<String, TransportStamp>()

    private fun monoNowMs(): Long = System.nanoTime() / 1_000_000L

    private fun routeKey(host: Host): String =
        "${host.pin}|${host.port}|${host.addresses.filter(Host::lan).joinToString(",")}"

    fun lookupLan(host: Host, writing: Boolean, nowMonoMs: Long = monoNowMs()): Lookup {
        val key = routeKey(host)
        val entry = routes[key] ?: return Lookup.Miss
        val age = (nowMonoMs - entry.recordedMonoMs).coerceAtLeast(0L)
        val ip = entry.ip
        if (ip != null) {
            val ttl = if (writing) POSITIVE_WRITE_TTL_MS else POSITIVE_READ_TTL_MS
            if (age <= ttl) return Lookup.Hit(ip)
        } else if (age <= NEGATIVE_TTL_MS) {
            return Lookup.Unreachable
        }
        routes.remove(key, entry)
        return Lookup.Miss
    }

    fun recordLan(host: Host, ip: String?, nowMonoMs: Long = monoNowMs()) {
        routes[routeKey(host)] = RouteEntry(ip, nowMonoMs)
    }

    fun invalidateLan(host: Host) {
        routes.remove(routeKey(host))
    }

    fun recordTransport(
        host: Host,
        kind: ActiveTransport.Kind,
        endpoint: String,
        rttMs: Int,
        nowMonoMs: Long = monoNowMs(),
        isLightweightProbe: Boolean = false,
    ) {
        val prev = transports[host.pin]
        val prevStamp = transportStamps[host.pin]
        val sameRoute = prev != null && prev.kind == kind && prev.endpoint == endpoint
        val hasFreshProbeRtt =
            sameRoute &&
                prevStamp != null &&
                prevStamp.probeRttMonoMs > 0L &&
                (nowMonoMs - prevStamp.probeRttMonoMs) in 0L..PROBE_RTT_HOLD_MS

        val effectiveRtt =
            if (!isLightweightProbe && hasFreshProbeRtt) {
                prev!!.rttMs
            } else {
                rttMs.coerceAtLeast(0)
            }
        val nextProbeMono =
            when {
                isLightweightProbe -> nowMonoMs
                hasFreshProbeRtt -> prevStamp!!.probeRttMonoMs
                else -> 0L
            }

        transports[host.pin] =
            ActiveTransport(
                kind = kind,
                endpoint = endpoint,
                rttMs = effectiveRtt,
                recordedAt = System.currentTimeMillis(),
            )
        transportStamps[host.pin] =
            TransportStamp(
                kind = kind,
                endpoint = endpoint,
                recordedMonoMs = nowMonoMs,
                probeRttMonoMs = nextProbeMono,
            )
    }

    fun lastTransport(host: Host): ActiveTransport? = transports[host.pin]

    fun wasRecentlyOnLan(
        host: Host,
        windowMs: Long = LanProbePolicy.RECENT_LAN_WINDOW_MS,
        nowMonoMs: Long = monoNowMs(),
    ): Boolean {
        val stamp = transportStamps[host.pin] ?: return false
        if (stamp.kind != ActiveTransport.Kind.LAN) return false
        val age = nowMonoMs - stamp.recordedMonoMs
        return age in 0L..windowMs
    }

    fun clearAllRoutes() {
        routes.clear()
    }

    fun invalidatePin(pin: String) {
        val prefix = "$pin|"
        routes.keys.removeAll { it.startsWith(prefix) }
        transports.remove(pin)
        transportStamps.remove(pin)
    }
}

private const val MAX_PAYLOAD = 65L * 1024 * 1024
private const val MAX_CUSTOM_PAYLOAD = 257L * 1024 * 1024

private fun effectiveMaxPayloadBytes(hostOrUrl: String? = null): Long {
    if (!hostOrUrl.isNullOrBlank() && RelayPoolResolver.isOfficialRelayHost(hostOrUrl)) {
        return MAX_PAYLOAD
    }
    val relayMB = AttachmentRules.configuredRelayMaxUploadMB
    return minOf(MAX_CUSTOM_PAYLOAD, maxOf(MAX_PAYLOAD, (relayMB + 1L) * 1024L * 1024L))
}

class Gateway
private constructor(
    private val host: Host,
    private val token: String?,
    private val deviceId: String?,
    private val initialE2eeKey: String?,
) {
    constructor(device: Device) : this(device.host, device.token, device.id, device.e2eeKey)

    private val isDemo: Boolean = DemoGateway.isDemoDevice(deviceId)
    private val http: OkHttpClient by lazy { pinned(host) }
    // Stale connections can be replaced for reads, never for a mutation.
    private val reads: OkHttpClient by lazy {
        http.newBuilder().retryOnConnectionFailure(true).build()
    }
    private val lanStreamClient: OkHttpClient by lazy {
        reads
            .newBuilder()
            .callTimeout(0, TimeUnit.MILLISECONDS)
            .readTimeout(45, TimeUnit.SECONDS)
            .build()
    }
    // Derive probe clients from `reads` so stale keep-alive sockets are replaced automatically on
    // idempotent HEAD /v1/state probes instead of poisoning the negative route cache.
    internal val lanProbeClient: OkHttpClient by lazy {
        reads
            .newBuilder()
            .connectTimeout(LanProbePolicy.CONNECT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .readTimeout(LanProbePolicy.READ_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .writeTimeout(LanProbePolicy.READ_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .build()
    }
    private val lanProbeRetryClient: OkHttpClient by lazy {
        reads
            .newBuilder()
            .connectTimeout(LanProbePolicy.RETRY_CONNECT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .readTimeout(LanProbePolicy.RETRY_READ_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .writeTimeout(LanProbePolicy.RETRY_READ_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .build()
    }
    @Volatile private var last: String? = host.addresses.firstOrNull()

    internal fun candidates(mergedHost: Host = currentRelayState().first): List<String> {
        val valid = mergedHost.addresses.filter(Host::lan).distinct()
        val preferred = last?.takeIf { it in valid }
        return if (preferred != null) {
            listOf(preferred) + valid.filterNot { it == preferred }
        } else {
            valid
        }
    }

    private fun currentRelayState(): Triple<Host, String?, ByteArray?> {
        val (mergedHost, mergedKeyB64) = ModexE2EE.latestState(deviceId, host, initialE2eeKey)
        val keyBytes =
            mergedKeyB64?.let { ModexE2EE.decodeBase64Flexible(it) }?.takeIf { it.size == 32 }
        return Triple(mergedHost, mergedHost.relayUrl?.takeIf { it.isNotBlank() }, keyBytes)
    }

    internal fun buildLanUrl(
        ip: String,
        path: String,
        query: Map<String, String>,
        port: Int = currentRelayState().first.port,
    ): HttpUrl {
        val clean = normalizeGatewayPath(path)
        val url = HttpUrl.Builder().scheme("https").host(ip).port(port).addPathSegment("v1")
        if (clean.isNotEmpty()) url.addPathSegments(clean)
        query.forEach { (k, v) -> url.addQueryParameter(k, v) }
        return url.build()
    }

    internal fun buildInnerPath(path: String, params: Map<String, String>): String {
        val clean = normalizeGatewayPath(path)
        val b = HttpUrl.Builder().scheme("https").host("localhost").addPathSegment("v1")
        if (clean.isNotEmpty()) b.addPathSegments(clean)
        params.forEach { (k, v) -> b.addQueryParameter(k, v) }
        val built = b.build()
        val q = built.encodedQuery
        return if (q.isNullOrEmpty()) built.encodedPath else "${built.encodedPath}?$q"
    }

    private fun request(
        ip: String,
        path: String,
        query: Map<String, String>,
        grant: String,
        method: String = "GET",
        body: ByteArray? = null,
        contentType: String = "application/json",
        extraHeaders: Map<String, String> = emptyMap(),
    ): Request {
        val upper = method.uppercase()
        val reqBody =
            when {
                upper == "GET" || upper == "HEAD" -> null
                upper == "DELETE" -> body?.let { Once(it, contentType) }
                else -> Once(body ?: ByteArray(0), contentType)
            }
        val req = Request.Builder().url(buildLanUrl(ip, path, query)).method(upper, reqBody)
        if (upper != "HEAD") {
            extraHeaders.forEach { (k, v) -> if (k.isNotBlank() && v.isNotBlank()) req.header(k, v) }
            token?.let { req.header("Authorization", "Bearer " + it) }
            if (grant.isNotBlank()) req.header("X-Modex-Grant", grant)
        }
        return req.build()
    }

    private suspend fun probeLanReachable(mergedHost: Host = currentRelayState().first): String? {
        val probeRtts = ConcurrentHashMap<String, Int>()
        val winner =
            LanProbePolicy.probeCandidates(
                candidates = candidates(mergedHost),
                preferRetryOnTimeout = ModexRouteCache.wasRecentlyOnLan(mergedHost),
            ) { ip, isRetry ->
                currentCoroutineContext().ensureActive()
                val probeClient = if (isRetry) lanProbeRetryClient else lanProbeClient
                val probeCallTimeoutMs =
                    if (isRetry) LanProbePolicy.RETRY_CALL_TIMEOUT_MS
                    else LanProbePolicy.CALL_TIMEOUT_MS
                try {
                    val startedNs = System.nanoTime()
                    val (code, _) =
                        exchangeRaw(
                            request(ip, "state", emptyMap(), "", "HEAD"),
                            probe = true,
                            clientOverride = probeClient,
                            probeTimeoutMs = probeCallTimeoutMs,
                        )
                    if (code == 401) {
                        val ms = ((System.nanoTime() - startedNs) / 1_000_000L).toInt().coerceAtLeast(1)
                        probeRtts[ip] = ms
                        LanProbeOutcome.REACHABLE
                    } else LanProbeOutcome.DEFINITE_UNREACHABLE
                } catch (e: CancellationException) {
                    throw e
                } catch (e: IOException) {
                    LanProbePolicy.classifyFailure(e)
                }
            }
        if (winner != null) {
            last = winner
            probeRtts[winner]?.let { rttMs ->
                ModexRouteCache.recordTransport(
                    mergedHost,
                    ActiveTransport.Kind.LAN,
                    winner,
                    rttMs,
                    isLightweightProbe = true,
                )
            }
        }
        return winner
    }

    private fun applyCloudHeader(rawHeader: String?, mergedHost: Host, keyB64: String?) {
        applyHotResponseHeaders(rawHeader, null, mergedHost, keyB64)
    }

    private fun applyHotResponseHeaders(
        rawCloudHeader: String?,
        rawLanHeader: String?,
        mergedHost: Host,
        keyB64: String?,
    ) {
        val id = deviceId ?: return
        val (latestHost, _, latestKeyBytes) = currentRelayState()
        val effectiveKeyB64 = keyB64 ?: latestKeyBytes?.let(ModexE2EE::base64UrlEncode)
        var nextRelay = latestHost.relayUrl
        var nextAddresses = latestHost.addresses
        var changed = false

        val cleanCloud = rawCloudHeader?.trim()?.trimEnd('/').orEmpty()
        if (
            cleanCloud.isNotEmpty() &&
                RelayPoolResolver.isValidRelayUrl(cleanCloud) &&
                !cleanCloud.equals(latestHost.relayUrl.orEmpty(), ignoreCase = true)
        ) {
            nextRelay = cleanCloud
            changed = true
        }

        val parsedLan = ModexE2EE.parseLanAddressesHeader(rawLanHeader)
        if (parsedLan.isNotEmpty() && parsedLan != latestHost.addresses) {
            val updatedHost = latestHost.copy(addresses = parsedLan)
            ModexRouteCache.invalidateLan(latestHost)
            ModexRouteCache.invalidateLan(mergedHost)
            ModexRouteCache.invalidateLan(updatedHost)
            if (last !in parsedLan) last = null
            nextAddresses = parsedLan
            changed = true
        }

        if (!changed) return
        ModexE2EE.updateState(
            id,
            ModexE2EE.RuntimeRelayState(
                pin = latestHost.pin,
                relayUrl = nextRelay,
                e2eePub = latestHost.e2eePub,
                gatewayId = latestHost.gatewayId,
                e2eeKey = effectiveKeyB64,
                addresses = nextAddresses,
                port = latestHost.port,
            ),
        )
    }

    private fun maybeSilentUpgradeOnLan(ip: String, mergedHost: Host) {
        val id = deviceId ?: return
        val tok = token ?: return
        if (!ModexE2EE.shouldAttemptSilentUpgrade(id)) return
        backgroundUpgradeScope.launch {
            withTimeoutOrNull(12_000L) {
                try {
                    val (kp, clientPub) = ModexE2EE.generateEphemeralKeyPair()
                    val reqBody = fields("client_pub" to clientPub).toString().encodeToByteArray()
                    val req = request(ip, "e2ee/upgrade", emptyMap(), "", "POST", reqBody)
                    val call = http.newCall(req)
                    call.timeout().timeout(10L, TimeUnit.SECONDS)
                    val cancelHandle = currentCoroutineContext().job.invokeOnCompletion { call.cancel() }
                    try {
                        call.execute().use { r ->
                            if (r.code != 200) return@use
                            val obj =
                                Json.parseToJsonElement(
                                        readBoundedUtf8(r.body, MAX_META_BODY_BYTES)
                                    )
                                    .jsonObject
                            if (obj.str("device_id") != id) return@use
                            val gwPub = obj.str("gateway_pub")
                            val saltB64 = obj.str("e2ee_salt")
                            val salt = ModexE2EE.decodeBase64Flexible(saltB64) ?: return@use
                            if (gwPub.isBlank() || salt.isEmpty()) return@use
                            val shared = ModexE2EE.sharedSecret(kp.private, gwPub)
                            val devKey = ModexE2EE.deriveDeviceKey(shared, salt, id)
                            val relayUrl =
                                obj.str("relay_url").trim().trimEnd('/').takeIf {
                                    it.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(it)
                                } ?: mergedHost.relayUrl
                            ModexE2EE.updateState(
                                id,
                                ModexE2EE.RuntimeRelayState(
                                    pin = mergedHost.pin,
                                    relayUrl = relayUrl,
                                    e2eePub = gwPub,
                                    gatewayId =
                                        obj.str("gateway_id").ifBlank { ModexE2EE.deriveGatewayId(gwPub) },
                                    e2eeKey = ModexE2EE.base64UrlEncode(devKey),
                                    addresses = currentRelayState().first.addresses,
                                    port = currentRelayState().first.port,
                                ),
                            )
                        }
                    } finally {
                        cancelHandle.dispose()
                    }
                } catch (ce: CancellationException) {
                    throw ce
                } catch (_: Exception) {
                    // Silent upgrade is best-effort; retries on next LAN session.
                    tok.length
                }
            }
        }
    }

    private suspend fun exchangeRaw(
        req: Request,
        probe: Boolean = false,
        clientOverride: OkHttpClient? = null,
        timeoutSec: Long? = null,
        probeTimeoutMs: Long? = null,
        onHotHeaders: ((cloudUrl: String?, lanAddresses: String?) -> Unit)? = null,
    ): Pair<Int, ByteArray> = suspendCancellableCoroutine { cont ->
        val baseClient =
            clientOverride ?: (if (req.method == "GET" || req.method == "HEAD") reads else http)
        val effectiveTimeout = if (probe) 4L else (timeoutSec?.coerceAtLeast(3L) ?: 26L)
        val client =
            if (!probe && clientOverride == null && effectiveTimeout > 26L) {
                baseClient
                    .newBuilder()
                    .readTimeout(effectiveTimeout + 2L, TimeUnit.SECONDS)
                    .writeTimeout(maxOf(15L, effectiveTimeout), TimeUnit.SECONDS)
                    .build()
            } else baseClient
        val call = client.newCall(req)
        if (probe) {
            val effectiveProbeMs =
                (probeTimeoutMs ?: LanProbePolicy.CALL_TIMEOUT_MS).coerceAtLeast(1_000L)
            call.timeout().timeout(effectiveProbeMs, TimeUnit.MILLISECONDS)
        } else {
            call.timeout().timeout(effectiveTimeout, TimeUnit.SECONDS)
        }
        cont.invokeOnCancellation { call.cancel() }
        val writing = req.method != "GET" && req.method != "HEAD"
        val pairing = req.url.pathSegments.lastOrNull() == "pair"
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    val result = runCatching {
                        response.use { r ->
                            if (probe) return@use r.code to ByteArray(0)
                            val cloudHdr = r.header(ModexE2EE.HEADER_CLOUD_URL)
                            val lanHdr = r.header(ModexE2EE.HEADER_LAN_ADDRESSES)
                            if (cloudHdr != null || lanHdr != null) {
                                onHotHeaders?.invoke(cloudHdr, lanHdr)
                            }
                            val source = r.body?.source()
                            val payloadCap = effectiveMaxPayloadBytes(req.url.host)
                            val bytes =
                                if (source == null) {
                                    ByteArray(0)
                                } else {
                                    if (source.request(payloadCap + 1)) fail(Fault.INVALID)
                                    source.readByteArray()
                                }
                            if (r.code !in listOf(200, 204)) {
                                val detail = extractServerError(bytes)
                                fail(
                                    statusError(r.code, writing, pairing),
                                    detail = detail,
                                    httpCode = r.code,
                                )
                            }
                            if (r.code == 204) r.code to ByteArray(0) else r.code to bytes
                        }
                    }
                    cont.resumeWith(result)
                }
            }
        )
    }

    private class RawRelayResponse(
        val code: Int,
        val body: ByteArray,
        val capsHeader: String?,
    )

    private suspend fun executeRaw(
        client: OkHttpClient,
        req: Request,
        timeoutSec: Long? = null,
    ): RawRelayResponse = suspendCancellableCoroutine { cont ->
        val effectiveTimeout = timeoutSec?.coerceAtLeast(3L) ?: 28L
        val effectiveClient =
            if (effectiveTimeout > 28L) {
                client
                    .newBuilder()
                    .readTimeout(effectiveTimeout + 2L, TimeUnit.SECONDS)
                    .writeTimeout(maxOf(20L, effectiveTimeout), TimeUnit.SECONDS)
                    .build()
            } else client
        val call = effectiveClient.newCall(req)
        call.timeout().timeout(effectiveTimeout, TimeUnit.SECONDS)
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    val res = runCatching {
                        response.use { r ->
                            val capsHeader = r.header(ModexE2EE.HEADER_CAPS)
                            val source =
                                r.body?.source()
                                    ?: return@use RawRelayResponse(r.code, ByteArray(0), capsHeader)
                            val payloadCap = effectiveMaxPayloadBytes(req.url.host)
                            if (source.request(payloadCap + 1)) fail(Fault.INVALID)
                            RawRelayResponse(r.code, source.readByteArray(), capsHeader)
                        }
                    }
                    cont.resumeWith(res)
                }
            }
        )
    }

    private fun isGatewayOffline(code: Int, body: ByteArray): Boolean {
        if (code == 530) return true
        if (code != 502 && code != 503) return false
        val text = body.copyOf(minOf(body.size, 256)).decodeToString().lowercase()
        return "gateway_offline" in text || "gateway_unreachable" in text
    }

    private fun isPreDispatchConnectFailure(e: IOException): Boolean =
        e is ConnectException || e is NoRouteToHostException || e is UnknownHostException

    private suspend fun calibrateClockViaAuthenticatedPing(
        relayBaseUrl: String,
        gatewayId: String?,
        devId: String,
        devKey: ByteArray,
        tok: String,
        candidateServerTsMs: Long,
    ): Boolean {
        if (!ModexE2EE.isValidClockSkewCandidate(candidateServerTsMs)) return false
        val cleanBase = relayBaseUrl.trim().trimEnd('/')
        val useBind1 = ModexE2EE.supportsBind1(cleanBase, gatewayId)
        val reqId = ModexE2EE.generateRequestId()
        val encBody =
            ModexE2EE.encryptRpcRequest(
                relayBaseUrl = cleanBase,
                deviceId = devId,
                key = devKey,
                token = tok,
                innerPath = "/v1/ping",
                method = "GET",
                grant = "",
                body = null,
                timestampOverrideMs = candidateServerTsMs,
                requestId = reqId,
            )
        val pingReq =
            Request.Builder()
                .url("$cleanBase/v1/e2ee/rpc")
                .header(ModexE2EE.HEADER_DEVICE_ID, devId)
                .header(ModexE2EE.HEADER_ACCEPT_ENC, ModexE2EE.rpcAcceptEncHeader(useBind1))
                .post(Once(encBody, "application/octet-stream"))
                .build()
        val resp =
            try {
                executeRaw(relayHttpReads, pingReq, timeoutSec = 8L)
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Exception) {
                return false
            }
        if (resp.code != 200) return false
        val decrypted =
            try {
                ModexE2EE.decryptRpcResponse(
                    resp.body,
                    devId,
                    devKey,
                    boundReqId = if (useBind1) reqId else null,
                    maxInflateBytes = effectiveMaxPayloadBytes(cleanBase).toInt(),
                )
            } catch (_: Exception) {
                return false
            }
        val authServerTs =
            ModexE2EE.validateAuthenticatedPingTimestamp(decrypted, candidateServerTsMs)
                ?: return false
        ModexE2EE.recordCapabilities(cleanBase, gatewayId, resp.capsHeader)
        return ModexE2EE.recordClockSkew(pingReq.url.host, authServerTs)
    }

    internal suspend fun sendViaRelayRaw(
        mergedHost: Host,
        relayUrl: String,
        devId: String,
        devKey: ByteArray,
        tok: String,
        path: String,
        params: Map<String, String>,
        grant: String,
        method: String,
        bodyBytes: ByteArray?,
        contentType: String = "application/json",
        extraHeaders: Map<String, String> = emptyMap(),
        timeoutSec: Long? = null,
        allowClockRetry: Boolean = true,
        allowFailover: Boolean = true,
    ): ByteArray {
        val upper = method.uppercase()
        val writing = upper != "GET" && upper != "HEAD"
        val cleanBase = relayUrl.trim().trimEnd('/')
        val gatewayId = mergedHost.expectedGatewayId
        val innerPath = buildInnerPath(path, params)
        val useBind1 = ModexE2EE.supportsBind1(cleanBase, gatewayId)
        val reqId = ModexE2EE.generateRequestId()
        val encBody =
            ModexE2EE.encryptRpcRequest(
                relayBaseUrl = cleanBase,
                deviceId = devId,
                key = devKey,
                token = tok,
                innerPath = innerPath,
                method = upper,
                grant = grant,
                body = bodyBytes,
                contentType = contentType,
                extraHeaders = extraHeaders,
                requestId = reqId,
            )
        val req =
            Request.Builder()
                .url("$cleanBase/v1/e2ee/rpc")
                .header(ModexE2EE.HEADER_DEVICE_ID, devId)
                .header(ModexE2EE.HEADER_ACCEPT_ENC, ModexE2EE.rpcAcceptEncHeader(useBind1))
                .post(Once(encBody, "application/octet-stream"))
                .build()

        val startedNs = System.nanoTime()
        val rawResp =
            try {
                executeRaw(
                    if (writing) relayHttpBase else relayHttpReads,
                    req,
                    timeoutSec = timeoutSec,
                )
            } catch (e: CancellationException) {
                throw e
            } catch (_: IOException) {
                if (!writing && allowFailover) {
                    val migrated =
                        RelayPoolResolver.resolveActiveRelayUrl(
                            cleanBase,
                            mergedHost.expectedGatewayId,
                        )
                    if (migrated != null) {
                        applyCloudHeader(migrated, mergedHost, ModexE2EE.base64UrlEncode(devKey))
                        return sendViaRelayRaw(
                            mergedHost.copy(relayUrl = migrated),
                            migrated,
                            devId,
                            devKey,
                            tok,
                            path,
                            params,
                            grant,
                            upper,
                            bodyBytes,
                            contentType,
                            extraHeaders,
                            timeoutSec,
                            allowClockRetry,
                            allowFailover = false,
                        )
                    }
                }
                fail(if (writing) Fault.UNKNOWN else Fault.OFFLINE)
            }
        val outerCode = rawResp.code
        val outerBytes = rawResp.body

        if (outerCode == 401) {
            val snippet = outerBytes.copyOf(minOf(outerBytes.size, 4096)).decodeToString()
            val serverTs = ModexE2EE.parseClockSkewServerTs(401, snippet)
            if (serverTs != null) {
                if (allowClockRetry) {
                    val calibrated =
                        calibrateClockViaAuthenticatedPing(
                            cleanBase,
                            gatewayId,
                            devId,
                            devKey,
                            tok,
                            serverTs,
                        )
                    if (calibrated && ModexE2EE.shouldAutoRetryClockSkew(writing)) {
                        return sendViaRelayRaw(
                            mergedHost,
                            cleanBase,
                            devId,
                            devKey,
                            tok,
                            path,
                            params,
                            grant,
                            upper,
                            bodyBytes,
                            contentType,
                            extraHeaders,
                            timeoutSec,
                            allowClockRetry = false,
                            allowFailover = allowFailover,
                        )
                    }
                }
                fail(if (writing) Fault.UNKNOWN else Fault.REJECTED, httpCode = 401)
            }
            fail(Fault.REVOKED, httpCode = 401)
        }

        if (isGatewayOffline(outerCode, outerBytes)) {
            if (allowFailover) {
                val migrated =
                    RelayPoolResolver.resolveActiveRelayUrl(
                        cleanBase,
                        mergedHost.expectedGatewayId,
                    )
                if (migrated != null) {
                    applyCloudHeader(migrated, mergedHost, ModexE2EE.base64UrlEncode(devKey))
                    return sendViaRelayRaw(
                        mergedHost.copy(relayUrl = migrated),
                        migrated,
                        devId,
                        devKey,
                        tok,
                        path,
                        params,
                        grant,
                        upper,
                        bodyBytes,
                        contentType,
                        extraHeaders,
                        timeoutSec,
                        allowClockRetry,
                        allowFailover = false,
                    )
                }
            }
            fail(Fault.OFFLINE, httpCode = outerCode)
        }

        if (outerCode != 200) {
            fail(
                if (writing) Fault.UNKNOWN else Fault.REJECTED,
                detail = extractServerError(outerBytes),
                httpCode = outerCode,
            )
        }

        val decrypted =
            try {
                ModexE2EE.decryptRpcResponse(
                    outerBytes,
                    devId,
                    devKey,
                    boundReqId = if (useBind1) reqId else null,
                    maxInflateBytes = effectiveMaxPayloadBytes(relayUrl).toInt(),
                )
            } catch (_: Exception) {
                fail(if (writing) Fault.UNKNOWN else Fault.INVALID)
            }
        ModexE2EE.recordCapabilities(cleanBase, gatewayId, rawResp.capsHeader)
        val cloudHdr =
            decrypted.headers.entries
                .firstOrNull { it.key.equals(ModexE2EE.HEADER_CLOUD_URL, ignoreCase = true) }
                ?.value
        val lanHdr =
            decrypted.headers.entries
                .firstOrNull { it.key.equals(ModexE2EE.HEADER_LAN_ADDRESSES, ignoreCase = true) }
                ?.value
        if (cloudHdr != null || lanHdr != null) {
            applyHotResponseHeaders(cloudHdr, lanHdr, mergedHost, ModexE2EE.base64UrlEncode(devKey))
            val cleanCloud = cloudHdr?.trim()?.trimEnd('/').orEmpty()
            if (cleanCloud.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(cleanCloud)) {
                if (ModexE2EE.supportsBind1(cleanBase, gatewayId)) {
                    ModexE2EE.recordCapabilities(cleanCloud, gatewayId, ModexE2EE.CAP_BIND_V1)
                } else {
                    ModexE2EE.recordCapabilities(cleanCloud, gatewayId, rawResp.capsHeader)
                }
            }
        }

        if (decrypted.status !in listOf(200, 204)) {
            val detail = extractServerError(decrypted.body)
            fail(
                statusError(decrypted.status, writing),
                detail = detail,
                httpCode = decrypted.status,
            )
        }
        val rttMs = ((System.nanoTime() - startedNs) / 1_000_000L).toInt()
        ModexRouteCache.recordTransport(
            mergedHost,
            ActiveTransport.Kind.RELAY,
            cleanBase,
            rttMs,
            isLightweightProbe = normalizeGatewayPath(path) == "ping",
        )
        return if (decrypted.status == 204) ByteArray(0) else decrypted.body
    }

    private suspend fun sendRaw(
        path: String,
        params: Map<String, String>,
        grant: String,
        method: String = "GET",
        bodyBytes: ByteArray? = null,
        contentType: String = "application/json",
        extraHeaders: Map<String, String> = emptyMap(),
        timeoutSec: Long? = null,
    ): ByteArray {
        val upper = method.uppercase()
        val writing = upper != "GET" && upper != "HEAD"
        val cleanPath = normalizeGatewayPath(path)
        val unknown = if (cleanPath == "pair") Fault.PAIR_UNKNOWN else Fault.UNKNOWN
        val outgoingBytes =
            when {
                !writing -> null
                upper == "DELETE" -> bodyBytes
                else -> bodyBytes ?: ByteArray(0)
            }
        val (mergedHost, relayUrl, devKey) = currentRelayState()
        val hasRelay =
            relayUrl != null &&
                devKey != null &&
                !deviceId.isNullOrBlank() &&
                !token.isNullOrBlank()

        var certError = false
        val allLanCandidates = candidates(mergedHost)
        var usedCachedLanHit = false
        val lanCandidates =
            when {
                allLanCandidates.isEmpty() -> emptyList()
                hasRelay ->
                    when (val cached = ModexRouteCache.lookupLan(mergedHost, writing)) {
                        is ModexRouteCache.Lookup.Hit -> {
                            usedCachedLanHit = true
                            listOf(cached.ip)
                        }
                        ModexRouteCache.Lookup.Unreachable -> emptyList()
                        ModexRouteCache.Lookup.Miss -> {
                            val probed = probeLanReachable(mergedHost)
                            ModexRouteCache.recordLan(mergedHost, probed)
                            listOfNotNull(probed)
                        }
                    }
                else -> allLanCandidates
            }

        for (ip in lanCandidates) {
            currentCoroutineContext().ensureActive()
            if (writing && lanCandidates.size > 1) {
                // Choose a live, verified route before committing the only write.
                try {
                    val (code, _) =
                        exchangeRaw(request(ip, "state", emptyMap(), "", "HEAD"), probe = true)
                    if (code != 401) continue
                } catch (e: IOException) {
                    if (e is SSLException) certError = true
                    continue
                }
            }
            currentCoroutineContext().ensureActive()
            try {
                val startedNs = System.nanoTime()
                val (_, bytes) =
                    exchangeRaw(
                        request(
                            ip,
                            cleanPath,
                            params,
                            grant,
                            upper,
                            outgoingBytes,
                            contentType,
                            extraHeaders,
                        ),
                        timeoutSec = timeoutSec,
                    ) { cloudHdr, lanHdr ->
                        applyHotResponseHeaders(
                            cloudHdr,
                            lanHdr,
                            mergedHost,
                            devKey?.let(ModexE2EE::base64UrlEncode),
                        )
                    }
                val rttMs = ((System.nanoTime() - startedNs) / 1_000_000L).toInt()
                last = ip
                ModexRouteCache.recordLan(mergedHost, ip)
                ModexRouteCache.recordTransport(
                    mergedHost,
                    ActiveTransport.Kind.LAN,
                    ip,
                    rttMs,
                    isLightweightProbe = cleanPath == "ping",
                )
                if (devKey == null && cleanPath != "pair") maybeSilentUpgradeOnLan(ip, mergedHost)
                return bytes
            } catch (e: GatewayException) {
                if (writing && e.fault == Fault.INVALID) {
                    fail(unknown, detail = e.detail, httpCode = e.httpCode)
                }
                throw e
            } catch (e: CancellationException) {
                throw e
            } catch (e: SSLException) {
                if (writing) {
                    fail(
                        if (
                            e is javax.net.ssl.SSLHandshakeException ||
                                e is javax.net.ssl.SSLPeerUnverifiedException
                        )
                            Fault.CERTIFICATE
                        else unknown
                    )
                }
                certError = true
            } catch (e: IOException) {
                if (usedCachedLanHit) {
                    ModexRouteCache.invalidateLan(mergedHost)
                }
                if (writing) {
                    // Only allow falling back to relay on an unambiguous pre-dispatch connect error.
                    if (hasRelay && isPreDispatchConnectFailure(e)) {
                        break
                    }
                    fail(unknown)
                }
            } catch (_: IllegalArgumentException) {
                fail(if (writing) unknown else Fault.INVALID)
            }
        }

        if (hasRelay && !certError) {
            return sendViaRelayRaw(
                mergedHost = mergedHost,
                relayUrl = relayUrl!!,
                devId = deviceId!!,
                devKey = devKey!!,
                tok = token!!,
                path = cleanPath,
                params = params,
                grant = grant,
                method = upper,
                bodyBytes = outgoingBytes,
                contentType = contentType,
                extraHeaders = extraHeaders,
                timeoutSec = timeoutSec,
            )
        }
        fail(if (certError) Fault.CERTIFICATE else Fault.OFFLINE)
    }

    private fun parseJsonValue(bytes: ByteArray, writing: Boolean): Value {
        if (bytes.isEmpty()) return Empty
        return try {
            Json.parseToJsonElement(bytes.decodeToString())
        } catch (_: Exception) {
            fail(if (writing) Fault.UNKNOWN else Fault.INVALID)
        }
    }

    private suspend fun send(
        path: String,
        params: Map<String, String>,
        grant: String,
        method: String = "GET",
        body: Obj? = null,
        extraHeaders: Map<String, String> = emptyMap(),
        timeoutSec: Long? = null,
    ): Value {
        val upper = method.uppercase()
        val writing = upper != "GET" && upper != "HEAD"
        val bytes = body?.toString()?.encodeToByteArray()
        val replyBytes =
            sendRaw(path, params, grant, upper, bytes, "application/json", extraHeaders, timeoutSec)
        return parseJsonValue(replyBytes, writing)
    }

    suspend fun requestRaw(
        grant: String,
        path: String,
        method: String = "GET",
        params: Map<String, String> = emptyMap(),
        body: ByteArray? = null,
        contentType: String = "application/json",
        timeoutSec: Long? = null,
    ): ByteArray {
        if (isDemo) return DemoGateway.requestRaw(path, method, params, body, contentType)
        return sendRaw(path, params, grant, method, body, contentType, emptyMap(), timeoutSec)
    }

    suspend fun requestJson(
        grant: String,
        path: String,
        method: String = "GET",
        params: Map<String, String> = emptyMap(),
        body: Obj? = null,
        timeoutSec: Long? = null,
    ): Value {
        if (isDemo) return DemoGateway.requestJson(path, method, params, body)
        return send(path, params, grant, method, body, emptyMap(), timeoutSec)
    }

    fun isRelayUploadActive(): Boolean {
        if (isDemo) return false
        val active = ModexRouteCache.lastTransport(host)
        if (active != null) return active.isRelay
        val (mergedHost, relayUrl, devKey) = currentRelayState()
        val hasRelay = relayUrl != null && devKey != null && !deviceId.isNullOrBlank()
        return candidates(mergedHost).isEmpty() && hasRelay
    }

    suspend fun uploadAttachment(
        grant: String,
        file: File,
        displayName: String,
        onProgress: (Float) -> Unit = {},
    ): UploadedAttachment {
        if (isDemo) {
            onProgress(0.5f)
            val uploaded = DemoGateway.uploadAttachment(file, displayName)
            onProgress(1f)
            return uploaded
        }
        val totalBytes = file.length()
        if (totalBytes <= 0L) fail(Fault.REJECTED, detail = "文件为空：%s".loc(displayName))
        val encodedName =
            URLEncoder.encode(displayName, "UTF-8").replace("+", "%20")
        val timeoutSec = if (totalBytes > 100L * 1024 * 1024) 300L else 120L

        val (mergedHost, relayUrl, devKey) = currentRelayState()
        val hasRelay =
            relayUrl != null &&
                devKey != null &&
                !deviceId.isNullOrBlank() &&
                !token.isNullOrBlank()

        val allLan = candidates(mergedHost)
        val lanIp: String? =
            when {
                allLan.isEmpty() -> null
                hasRelay ->
                    when (val cached = ModexRouteCache.lookupLan(mergedHost, writing = true)) {
                        is ModexRouteCache.Lookup.Hit -> cached.ip
                        ModexRouteCache.Lookup.Unreachable -> null
                        ModexRouteCache.Lookup.Miss -> {
                            val probed = probeLanReachable(mergedHost)
                            ModexRouteCache.recordLan(mergedHost, probed)
                            probed
                        }
                    }
                else -> probeLanReachable(mergedHost) ?: allLan.firstOrNull()
            }

        if (lanIp != null) {
            val streamBody =
                object : RequestBody() {
                    override fun isOneShot() = true
                    override fun contentType() = "application/octet-stream".toMediaType()
                    override fun contentLength() = totalBytes
                    override fun writeTo(sink: BufferedSink) {
                        FileInputStream(file).use { input ->
                            val buf = ByteArray(32 * 1024)
                            var sent = 0L
                            var lastPct = -1
                            while (true) {
                                val n = input.read(buf)
                                if (n <= 0) break
                                sink.write(buf, 0, n)
                                sent += n
                                val frac = (sent.toDouble() / totalBytes.toDouble() * 0.95).toFloat().coerceIn(0f, 0.95f)
                                val pct = (frac * 100f).toInt()
                                if (pct > lastPct) {
                                    lastPct = pct
                                    onProgress(frac)
                                }
                            }
                        }
                    }
                }
            val reqBuilder =
                Request.Builder()
                    .url(buildLanUrl(lanIp, "attachments", emptyMap()))
                    .header("X-File-Name", encodedName)
                    .post(streamBody)
            token?.let { reqBuilder.header("Authorization", "Bearer $it") }
            if (grant.isNotBlank()) reqBuilder.header("X-Modex-Grant", grant)
            try {
                val (_, bytes) =
                    exchangeRaw(reqBuilder.build(), timeoutSec = timeoutSec) { cloudHdr, lanHdr ->
                        applyHotResponseHeaders(
                            cloudHdr,
                            lanHdr,
                            mergedHost,
                            devKey?.let(ModexE2EE::base64UrlEncode),
                        )
                    }
                last = lanIp
                ModexRouteCache.recordLan(mergedHost, lanIp)
                ModexRouteCache.recordTransport(mergedHost, ActiveTransport.Kind.LAN, lanIp, 1)
                onProgress(1f)
                return UploadedAttachment.fromObj(parseJsonValue(bytes, writing = true).obj())
            } catch (e: IOException) {
                if (hasRelay && isPreDispatchConnectFailure(e)) {
                    ModexRouteCache.invalidateLan(mergedHost)
                } else {
                    throw e
                }
            }
        }

        if (!hasRelay) fail(Fault.OFFLINE)
        val relayCap = AttachmentRules.maxFileBytes(isRelay = true)
        if (totalBytes > relayCap) {
            val capMB = relayCap / 1024L / 1024L
            fail(
                Fault.REJECTED,
                detail =
                    "当前通过中继连接，单文件上限 %1\$dMB（局域网直连最高 %2\$dMB）：%3\$s".loc(
                        capMB,
                        AttachmentRules.configuredMaxUploadMB,
                        displayName,
                    ),
                httpCode = 413,
            )
        }
        val rawBytes = withContext(Dispatchers.IO) { file.readBytes() }
        onProgress(0.15f)
        val respBytes =
            sendViaRelayRaw(
                mergedHost = mergedHost,
                relayUrl = relayUrl!!,
                devId = deviceId!!,
                devKey = devKey!!,
                tok = token!!,
                path = "attachments",
                params = emptyMap(),
                grant = grant,
                method = "POST",
                bodyBytes = rawBytes,
                contentType = "application/octet-stream",
                extraHeaders = mapOf("X-File-Name" to encodedName),
                timeoutSec =
                    maxOf(
                            timeoutSec,
                            180L,
                            ((totalBytes / (64L * 1024L * 1024L)) + 1L) * 180L,
                        )
                        .coerceAtMost(720L),
            )
        onProgress(1f)
        return UploadedAttachment.fromObj(parseJsonValue(respBytes, writing = true).obj())
    }

    suspend fun downloadAttachment(grant: String, attachmentId: String): ByteArray {
        val safeId = AttachmentRules.requireValidAttachmentId(attachmentId)
        return requestRaw(grant, "attachments/$safeId", method = "GET", timeoutSec = 120L)
    }

    suspend fun fetchWeChatArchive(grant: String, attachmentId: String): Obj {
        val safeId = AttachmentRules.requireValidAttachmentId(attachmentId)
        return requestJson(
                grant,
                "attachments/$safeId/wechat-archive",
                method = "GET",
                timeoutSec = 60L,
            )
            .obj()
    }

    suspend fun fetchWeChatArchiveEntry(
        grant: String,
        attachmentId: String,
        entryPath: String,
    ): ByteArray {
        val safeId = AttachmentRules.requireValidAttachmentId(attachmentId)
        return requestRaw(
            grant,
            "attachments/$safeId/wechat-archive/entry",
            method = "GET",
            params = mapOf("entry" to entryPath),
            timeoutSec = 90L,
        )
    }

    /**
     * Lightweight gateway link probe (`GET /v1/ping`) that bypasses Codex App Server state queries.
     * Returns pure transport RTT in milliseconds, or `null` when connected to an older gateway that
     * does not implement `/v1/ping` (HTTP 404).
     */
    suspend fun ping(): Int? {
        if (isDemo) return 1
        val startedNs = System.nanoTime()
        return try {
            sendRaw("ping", emptyMap(), "", method = "GET", timeoutSec = 8L)
            ((System.nanoTime() - startedNs) / 1_000_000L).toInt().coerceAtLeast(1)
        } catch (e: GatewayException) {
            if (e.httpCode == 404 || (e.httpCode == null && e.fault == Fault.REJECTED)) {
                null
            } else {
                throw e
            }
        }
    }

    suspend fun state(): Snapshot {
        if (isDemo) return DemoGateway.snapshot()
        return Snapshot(send("state", emptyMap(), "").obj())
    }

    suspend fun revoke() {
        if (isDemo) return
        sendRaw("device", emptyMap(), "", "DELETE")
    }

    fun lastActiveTransport(): ActiveTransport? {
        if (isDemo) return DemoGateway.demoTransport()
        return ModexRouteCache.lastTransport(host)
    }

    fun clearRouteCache() {
        if (isDemo) return
        val (mergedHost, _, _) = currentRelayState()
        ModexRouteCache.invalidateLan(host)
        ModexRouteCache.invalidateLan(mergedHost)
    }

    // The gateway accepts a single workspace scan at a time. Share this
    // queue across previews, search, and newly restored chat subscribers.
    private val workspace = Mutex()

    suspend fun read(
        grant: String,
        path: String,
        params: Map<String, String>,
        timeoutSec: Long? = null,
    ): Value {
        if (isDemo) return DemoGateway.read(path, params)
        val cleanPath = normalizeGatewayPath(path)
        if (cleanPath != "workspace") return send(cleanPath, params, grant, timeoutSec = timeoutSec)
        return workspace.withLock { send(cleanPath, params, grant, timeoutSec = timeoutSec) }
    }

    suspend fun write(grant: String, change: Obj, timeoutSec: Long? = null): Obj {
        if (grant.isBlank()) fail(Fault.DENIED)
        if (isDemo) return checkReceipt(change, DemoGateway.write(change))
        val langTag = L10n.currentLang.assetCode ?: "zh-Hans"
        val reply =
            send(
                    "action",
                    emptyMap(),
                    grant,
                    "POST",
                    change,
                    extraHeaders = mapOf("X-Modex-Lang" to langTag),
                    timeoutSec = timeoutSec,
                )
                .obj()
        return checkReceipt(change, reply)
    }

    private fun lanEventStream(
        ip: String,
        path: String,
        query: Map<String, String>,
        version: String,
        allowSsePrefix: Boolean,
    ) = callbackFlow {
        val call = lanStreamClient.newCall(request(ip, path, query, version))
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    close(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        response.use { r ->
                            if (r.code != 200) {
                                val errBytes =
                                    runCatching {
                                            readBoundedBytes(
                                                r.body,
                                                MAX_ERROR_BODY_BYTES,
                                                failOnOverflow = false,
                                            )
                                        }
                                        .getOrNull() ?: ByteArray(0)
                                fail(
                                    statusError(r.code, false),
                                    detail = extractServerError(errBytes),
                                    httpCode = r.code,
                                )
                            }
                            val src = r.body?.source() ?: fail(Fault.INVALID)
                            while (!call.isCanceled() && !src.exhausted()) {
                                val rawLine = src.readUtf8LineStrict(MAX_PAYLOAD).trim()
                                if (rawLine.isEmpty()) continue
                                if (allowSsePrefix && rawLine.startsWith(":")) continue
                                val jsonText =
                                    if (allowSsePrefix && rawLine.startsWith("data:")) {
                                        rawLine.removePrefix("data:").trim()
                                    } else {
                                        rawLine
                                    }
                                if (jsonText.isEmpty()) continue
                                val obj = Json.parseToJsonElement(jsonText).jsonObject
                                if (trySendBlocking(obj).isFailure) break
                            }
                        }
                        close()
                    } catch (err: Exception) {
                        close(err)
                    }
                }
            }
        )
        awaitClose { call.cancel() }
    }

    private class RelayStreamRetry(
        val migratedUrl: String? = null,
        val clockSkewCandidateTs: Long? = null,
    ) : IOException()

    internal fun relayEventStream(
        relayUrl: String,
        gatewayId: String?,
        devId: String,
        devKey: ByteArray,
        tok: String,
        thread: String,
        session: String?,
        path: String?,
        version: String,
        sync: StreamSyncParams? = null,
    ) = callbackFlow {
        val cleanBase = relayUrl.trim().trimEnd('/')
        val useBind1 = ModexE2EE.supportsBind1(cleanBase, gatewayId)
        val reqId = ModexE2EE.generateRequestId()
        val encOpen =
            ModexE2EE.encryptStreamOpen(
                relayBaseUrl = cleanBase,
                deviceId = devId,
                key = devKey,
                token = tok,
                thread = thread,
                grant = version,
                session = session,
                path = path,
                sync = sync,
                requestId = reqId,
            )
        val req =
            Request.Builder()
                .url("$cleanBase/v1/e2ee/stream")
                .header(ModexE2EE.HEADER_DEVICE_ID, devId)
                .header(ModexE2EE.HEADER_ACCEPT_ENC, ModexE2EE.streamAcceptEncHeader(useBind1))
                .post(Once(encOpen, "application/octet-stream"))
                .build()
        val call = relayHttpStream.newCall(req)
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    close(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        response.use { r ->
                            if (r.code != 200) {
                                val errBytes =
                                    runCatching {
                                            readBoundedBytes(
                                                r.body,
                                                MAX_ERROR_BODY_BYTES,
                                                failOnOverflow = false,
                                            )
                                        }
                                        .getOrNull() ?: ByteArray(0)
                                if (r.code == 401) {
                                    val ts =
                                        ModexE2EE.parseClockSkewServerTs(
                                            401,
                                            errBytes.decodeToString(),
                                        )
                                    if (ts != null) {
                                        throw RelayStreamRetry(clockSkewCandidateTs = ts)
                                    }
                                    fail(Fault.REVOKED, httpCode = 401)
                                }
                                if (isGatewayOffline(r.code, errBytes)) {
                                    throw RelayStreamRetry()
                                }
                                fail(
                                    statusError(r.code, false),
                                    detail = extractServerError(errBytes),
                                    httpCode = r.code,
                                )
                            }
                            val capsHeader = r.header(ModexE2EE.HEADER_CAPS)
                            var capsRecorded = false
                            val boundReqId = if (useBind1) reqId else null
                            val src = r.body?.source() ?: fail(Fault.INVALID)
                            var seq = 0L
                            while (!call.isCanceled() && !src.exhausted()) {
                                val line = src.readUtf8LineStrict(MAX_PAYLOAD)
                                if (!line.startsWith("data: ")) continue
                                val b64 = line.removePrefix("data: ").trim()
                                if (b64.isEmpty()) continue
                                val jsonStr =
                                    try {
                                        ModexE2EE.decryptStreamEventLine(
                                            b64Frame = b64,
                                            deviceId = devId,
                                            key = devKey,
                                            seq = seq,
                                            boundReqId = boundReqId,
                                        )
                                    } catch (_: Exception) {
                                        fail(Fault.INVALID)
                                    }
                                if (!capsRecorded) {
                                    ModexE2EE.recordCapabilities(cleanBase, gatewayId, capsHeader)
                                    capsRecorded = true
                                }
                                seq++
                                val obj = Json.parseToJsonElement(jsonStr).jsonObject
                                if (obj.str("kind") == "_http_error") {
                                    val st = obj.int("status")?.toInt() ?: 500
                                    fail(
                                        statusError(st, false),
                                        detail = obj.str("error").ifBlank { null },
                                        httpCode = st,
                                    )
                                }
                                if (trySendBlocking(obj).isFailure) break
                            }
                        }
                        close()
                    } catch (err: Exception) {
                        close(err)
                    }
                }
            }
        )
        awaitClose { call.cancel() }
    }

    private fun openEventFlow(
        lanPath: String,
        lanQuery: Map<String, String>,
        relayThread: String,
        relaySession: String?,
        relayStreamPath: String?,
        version: String,
        allowSsePrefix: Boolean,
        sync: StreamSyncParams? = null,
    ): Flow<Obj> = flow {
        val (mergedHost, initialRelay, devKey) = currentRelayState()
        val hasRelay =
            initialRelay != null &&
                devKey != null &&
                !deviceId.isNullOrBlank() &&
                !token.isNullOrBlank()

        var problem: Fault = Fault.OFFLINE
        val allLan = candidates(mergedHost)
        var usedCachedLanHit = false
        val lanList =
            when {
                allLan.isEmpty() -> emptyList()
                hasRelay ->
                    when (val cached = ModexRouteCache.lookupLan(mergedHost, writing = false)) {
                        is ModexRouteCache.Lookup.Hit -> {
                            usedCachedLanHit = true
                            listOf(cached.ip)
                        }
                        ModexRouteCache.Lookup.Unreachable -> emptyList()
                        ModexRouteCache.Lookup.Miss -> {
                            val probed = probeLanReachable(mergedHost)
                            ModexRouteCache.recordLan(mergedHost, probed)
                            listOfNotNull(probed)
                        }
                    }
                else -> allLan
            }

        for (ip in lanList) {
            var received = false
            try {
                lanEventStream(ip, lanPath, lanQuery, version, allowSsePrefix).collect {
                    last = ip
                    ModexRouteCache.recordLan(mergedHost, ip)
                    received = true
                    emit(it)
                }
                if (received) return@flow
            } catch (e: GatewayException) {
                throw e
            } catch (e: IOException) {
                if (usedCachedLanHit || received) ModexRouteCache.invalidateLan(mergedHost)
                if (e is SSLException) problem = Fault.CERTIFICATE
                if (received) fail(classifyMidStreamError(e))
            }
        }

        if (hasRelay && problem != Fault.CERTIFICATE) {
            var activeRelay = initialRelay!!
            var allowClock = true
            var allowFailover = true
            while (true) {
                var received = false
                try {
                    relayEventStream(
                            relayUrl = activeRelay,
                            gatewayId = mergedHost.expectedGatewayId,
                            devId = deviceId!!,
                            devKey = devKey!!,
                            tok = token!!,
                            thread = relayThread,
                            session = relaySession,
                            path = relayStreamPath,
                            version = version,
                            sync = sync,
                        )
                        .collect {
                            received = true
                            emit(it)
                        }
                    return@flow
                } catch (e: GatewayException) {
                    throw e
                } catch (e: RelayStreamRetry) {
                    if (received) fail(Fault.OFFLINE)
                    val candidateTs = e.clockSkewCandidateTs
                    if (candidateTs != null) {
                        if (allowClock) {
                            allowClock = false
                            val calibrated =
                                calibrateClockViaAuthenticatedPing(
                                    activeRelay,
                                    mergedHost.expectedGatewayId,
                                    deviceId!!,
                                    devKey!!,
                                    token!!,
                                    candidateTs,
                                )
                            if (calibrated) continue
                        }
                        fail(Fault.REJECTED, httpCode = 401)
                    }
                    if (allowFailover) {
                        allowFailover = false
                        val migrated =
                            RelayPoolResolver.resolveActiveRelayUrl(
                                activeRelay,
                                mergedHost.expectedGatewayId,
                            )
                        if (migrated != null) {
                            applyCloudHeader(
                                migrated,
                                mergedHost,
                                ModexE2EE.base64UrlEncode(devKey!!),
                            )
                            activeRelay = migrated
                            continue
                        }
                    }
                    fail(Fault.OFFLINE)
                } catch (e: IOException) {
                    if (received) fail(classifyMidStreamError(e))
                    if (allowFailover) {
                        allowFailover = false
                        val migrated =
                            RelayPoolResolver.resolveActiveRelayUrl(
                                activeRelay,
                                mergedHost.expectedGatewayId,
                            )
                        if (migrated != null) {
                            applyCloudHeader(
                                migrated,
                                mergedHost,
                                ModexE2EE.base64UrlEncode(devKey!!),
                            )
                            activeRelay = migrated
                            continue
                        }
                    }
                    fail(Fault.OFFLINE)
                }
            }
        }
        fail(problem)
    }

    fun events(thread: String, version: String, sync: StreamSyncParams? = null): Flow<Obj> {
        if (thread.isBlank() || version.isBlank()) return flow { fail(Fault.DENIED) }
        if (isDemo) return DemoGateway.events(thread)
        val query = LinkedHashMap<String, String>()
        query["thread"] = thread
        if (sync != null) {
            if (sync.itemWindow > 0) query["itemWindow"] = sync.itemWindow.toString()
            sync.sinceRev?.takeIf { it.isNotBlank() }?.let { query["sinceRev"] = it }
            sync.anchorTurn?.takeIf { it.isNotBlank() }?.let { query["anchorTurn"] = it }
            sync.anchorItem?.takeIf { it.isNotBlank() }?.let { query["anchorItem"] = it }
        }
        return openEventFlow(
            lanPath = "events",
            lanQuery = query,
            relayThread = thread,
            relaySession = null,
            relayStreamPath = null,
            version = version,
            allowSsePrefix = false,
            sync = sync,
        )
    }

    fun realtimeEvents(sessionId: String, version: String): Flow<Obj> {
        if (sessionId.isBlank() || version.isBlank()) return flow { fail(Fault.DENIED) }
        if (isDemo) return DemoGateway.realtimeEvents(sessionId)
        return openEventFlow(
            lanPath = "realtime/events",
            lanQuery = mapOf("session" to sessionId),
            relayThread = "",
            relaySession = sessionId,
            relayStreamPath = "/v1/realtime/events",
            version = version,
            allowSsePrefix = true,
        )
    }

    companion object {
        private val backgroundUpgradeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        data class LanVerifyResult(
            val verifiedIp: String,
            val syncedAddresses: List<String>,
            val relayUrl: String?,
        )

        fun clearAllRouteCaches() {
            ModexRouteCache.clearAllRoutes()
        }

        fun invalidatePin(pin: String) {
            ModexRouteCache.invalidatePin(pin)
            evictPinnedClient(pin)
        }

        /**
         * Authenticates an existing device token against candidate LAN addresses under the pinned
         * TLS 1.3 leaf certificate before accepting an in-place LAN address refresh.
         */
        suspend fun verifyLanAddresses(probeHost: Host, token: String): LanVerifyResult {
            val validLan = probeHost.addresses.filter(Host::lan).distinct().take(6)
            if (validLan.isEmpty()) fail(Fault.OFFLINE)
            val lanOnly = Host(validLan, probeHost.port, probeHost.pin)
            val transport = Gateway(lanOnly, token, null, null)
            var certError = false
            for (ip in validLan) {
                currentCoroutineContext().ensureActive()
                var cloudHdr: String? = null
                var lanHdr: String? = null
                try {
                    transport.exchangeRaw(
                        transport.request(ip, "ping", emptyMap(), "", "GET"),
                        timeoutSec = 6L,
                    ) { c, l ->
                        cloudHdr = c
                        lanHdr = l
                    }
                    val synced = ModexE2EE.parseLanAddressesHeader(lanHdr)
                    val cleanRelay =
                        cloudHdr?.trim()?.trimEnd('/')?.takeIf {
                            it.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(it)
                        }
                    return LanVerifyResult(ip, synced, cleanRelay)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: GatewayException) {
                    if (e.fault == Fault.REVOKED || e.fault == Fault.DENIED) throw e
                    if (e.httpCode == 404 || (e.httpCode == null && e.fault == Fault.REJECTED)) {
                        // Legacy gateway without /v1/ping: fall back to authenticated GET /v1/state.
                        // Both 200 and 503 (Fault.SERVICE) occur strictly after Bearer + peerEntry auth.
                        try {
                            transport.exchangeRaw(
                                transport.request(ip, "state", emptyMap(), "", "GET"),
                                timeoutSec = 6L,
                            ) { c, l ->
                                cloudHdr = c
                                lanHdr = l
                            }
                            val synced = ModexE2EE.parseLanAddressesHeader(lanHdr)
                            val cleanRelay =
                                cloudHdr?.trim()?.trimEnd('/')?.takeIf {
                                    it.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(it)
                                }
                            return LanVerifyResult(ip, synced, cleanRelay)
                        } catch (se: GatewayException) {
                            if (se.fault == Fault.SERVICE) {
                                val synced = ModexE2EE.parseLanAddressesHeader(lanHdr)
                                val cleanRelay =
                                    cloudHdr?.trim()?.trimEnd('/')?.takeIf {
                                        it.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(it)
                                    }
                                return LanVerifyResult(ip, synced, cleanRelay)
                            }
                            if (se.fault == Fault.REVOKED || se.fault == Fault.DENIED) throw se
                        } catch (se: SSLException) {
                            certError = true
                        } catch (_: IOException) {
                        }
                    }
                } catch (_: SSLException) {
                    certError = true
                } catch (_: IOException) {
                }
            }
            fail(if (certError) Fault.CERTIFICATE else Fault.OFFLINE)
        }

        private suspend fun pairViaRelay(
            invite: Invitation,
            relayUrl: String,
            gwPub: String,
            name: String,
            allowFailover: Boolean,
        ): Device {
            val cleanBase = relayUrl.trim().trimEnd('/')
            val (kp, clientPub, envJson) = ModexE2EE.encryptPairEnvelope(invite.code, name, gwPub)
            val req =
                Request.Builder()
                    .url("$cleanBase/v1/e2ee/pair")
                    .post(Once(envJson.encodeToByteArray(), "application/json"))
                    .build()
            val rawPairResp =
                try {
                    suspendCancellableCoroutine<RawRelayResponse> { cont ->
                        val call = relayHttpBase.newCall(req)
                        call.timeout().timeout(24L, TimeUnit.SECONDS)
                        cont.invokeOnCancellation { call.cancel() }
                        call.enqueue(
                            object : Callback {
                                override fun onFailure(call: Call, e: IOException) {
                                    cont.resumeWithException(e)
                                }

                                override fun onResponse(call: Call, response: Response) {
                                    val r = runCatching {
                                        response.use {
                                            RawRelayResponse(
                                                code = it.code,
                                                body = readBoundedBytes(it.body, MAX_PAIR_BODY_BYTES),
                                                capsHeader = it.header(ModexE2EE.HEADER_CAPS),
                                            )
                                        }
                                    }
                                    cont.resumeWith(r)
                                }
                            }
                        )
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: IOException) {
                    fail(Fault.OFFLINE)
                }
            val code = rawPairResp.code
            val bytes = rawPairResp.body
            val pairCapsHeader = rawPairResp.capsHeader

            val text = bytes.decodeToString()
            if (
                code == 530 ||
                    ((code == 502 || code == 503) &&
                        ("gateway_offline" in text.lowercase() ||
                            "gateway_unreachable" in text.lowercase()))
            ) {
                if (allowFailover) {
                    val migrated =
                        RelayPoolResolver.resolveActiveRelayUrl(
                            cleanBase,
                            invite.host.expectedGatewayId,
                        )
                    if (migrated != null) {
                        return pairViaRelay(invite, migrated, gwPub, name, allowFailover = false)
                    }
                }
                fail(Fault.OFFLINE)
            }
            if (code != 200) fail(Fault.PAIR_UNKNOWN)

            val (innerStatus, reply) =
                try {
                    ModexE2EE.decryptPairEnvelope(text, kp.private, clientPub, gwPub)
                } catch (_: Exception) {
                    fail(Fault.PAIR_UNKNOWN)
                }
            if (innerStatus != 200) fail(statusError(innerStatus, true, pairing = true))
            val salt =
                ModexE2EE.decodeBase64Flexible(reply.str("e2ee_salt")) ?: fail(Fault.PAIR_UNKNOWN)
            if (salt.isEmpty() || reply.id.isBlank()) fail(Fault.PAIR_UNKNOWN)
            val shared = ModexE2EE.sharedSecret(kp.private, gwPub)
            val devKey = ModexE2EE.deriveDeviceKey(shared, salt, reply.id)
            val effectiveRelay =
                reply.str("relay_url").trim().trimEnd('/').takeIf {
                    it.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(it)
                } ?: cleanBase
            val resolvedGatewayId =
                reply.str("gateway_id").ifBlank { ModexE2EE.deriveGatewayId(gwPub) }
            ModexE2EE.recordCapabilities(
                relayBaseUrl = effectiveRelay,
                gatewayId = resolvedGatewayId,
                capsHeader = pairCapsHeader,
            )
            if (!effectiveRelay.equals(cleanBase, ignoreCase = true)) {
                ModexE2EE.recordCapabilities(
                    relayBaseUrl = cleanBase,
                    gatewayId = resolvedGatewayId,
                    capsHeader = pairCapsHeader,
                )
            }
            val host =
                invite.host.copy(
                    relayUrl = effectiveRelay,
                    e2eePub = gwPub,
                    gatewayId = resolvedGatewayId,
                )
            return try {
                Device(
                    reply.id,
                    host,
                    reply.str("token"),
                    reply.str("host"),
                    e2eeKey = ModexE2EE.base64UrlEncode(devKey),
                )
            } catch (_: GatewayException) {
                fail(Fault.PAIR_UNKNOWN)
            }
        }

        suspend fun pair(invite: Invitation, name: String): Device {
            val hasRelay = !invite.host.relayUrl.isNullOrBlank() && !invite.host.e2eePub.isNullOrBlank()
            val transport = Gateway(invite.host, null, null, null)
            var tryLan = invite.host.addresses.isNotEmpty()
            if (tryLan && hasRelay) {
                tryLan = transport.probeLanReachable() != null
            }
            if (tryLan) {
                val (kp, clientPub) = ModexE2EE.generateEphemeralKeyPair()
                val body = fields("name" to name, "code" to invite.code, "client_pub" to clientPub)
                val result = transport.send("pair", emptyMap(), "", "POST", body).obj()
                var host = invite.host.copy(addresses = transport.candidates())
                var e2eeKeyB64: String? = null
                val gwPub = result.str("gateway_pub").ifBlank { invite.host.e2eePub.orEmpty() }
                val salt = ModexE2EE.decodeBase64Flexible(result.str("e2ee_salt"))
                if (gwPub.isNotBlank() && salt != null && salt.isNotEmpty() && result.id.isNotBlank()) {
                    val shared = ModexE2EE.sharedSecret(kp.private, gwPub)
                    val devKey = ModexE2EE.deriveDeviceKey(shared, salt, result.id)
                    e2eeKeyB64 = ModexE2EE.base64UrlEncode(devKey)
                    val relayUrl =
                        result.str("relay_url").trim().trimEnd('/').takeIf {
                            it.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(it)
                        } ?: host.relayUrl
                    host =
                        host.copy(
                            relayUrl = relayUrl,
                            e2eePub = gwPub,
                            gatewayId =
                                result.str("gateway_id").ifBlank { ModexE2EE.deriveGatewayId(gwPub) },
                        )
                }
                return try {
                    Device(
                        result.id,
                        host,
                        result.str("token"),
                        result.str("host"),
                        e2eeKey = e2eeKeyB64,
                    )
                } catch (_: GatewayException) {
                    fail(Fault.PAIR_UNKNOWN)
                }
            }
            if (hasRelay) {
                return pairViaRelay(
                    invite,
                    invite.host.relayUrl!!,
                    invite.host.e2eePub!!,
                    name,
                    allowFailover = true,
                )
            }
            fail(Fault.OFFLINE)
        }
    }
}
