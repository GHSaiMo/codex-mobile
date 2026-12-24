package page.modex.app

import java.io.IOException
import java.net.Proxy
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.X509TrustManager
import kotlin.coroutines.resume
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
import okio.BufferedSink

/** The QR code pins the complete self-signed leaf. OkHttp still verifies the address SAN. */
internal class LeafTrust(private val pin: String) : X509TrustManager {
    override fun checkClientTrusted(chain: Array<X509Certificate>, type: String): Unit =
        throw CertificateException()

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

    override fun checkServerTrusted(chain: Array<X509Certificate>, type: String) {
        val leaf = chain.firstOrNull() ?: throw CertificateException()
        val hash =
            MessageDigest.getInstance("SHA-256").digest(leaf.encoded).joinToString("") {
                "%02x".format(it)
            }
        if (hash != pin) throw CertificateException()
        leaf.checkValidity()
        leaf.verify(leaf.publicKey)
    }
}

internal fun pinned(host: Host): OkHttpClient {
    if (!host.valid()) fail(Fault.LINK)
    val trust = LeafTrust(host.pin)
    val tls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
    val spec =
        ConnectionSpec.Builder(ConnectionSpec.MODERN_TLS).tlsVersions(TlsVersion.TLS_1_3).build()
    return OkHttpClient.Builder()
        .sslSocketFactory(tls.socketFactory, trust)
        .connectionSpecs(listOf(spec))
        .proxy(Proxy.NO_PROXY)
        // Expire idle sockets before the gateway's 28 s idle timeout.
        .connectionPool(ConnectionPool(5, 18, TimeUnit.SECONDS))
        .retryOnConnectionFailure(false)
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(4, TimeUnit.SECONDS)
        .writeTimeout(15, TimeUnit.SECONDS)
        .readTimeout(28, TimeUnit.SECONDS)
        .build()
}

private val relayHttpBase: OkHttpClient by lazy {
    OkHttpClient.Builder()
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

private const val MAX_PAYLOAD = 20L * 1024 * 1024

class Gateway
private constructor(
    private val host: Host,
    private val token: String?,
    private val deviceId: String?,
    private val initialE2eeKey: String?,
) {
    constructor(device: Device) : this(device.host, device.token, device.id, device.e2eeKey)

    private val http = pinned(host)
    // Stale connections can be replaced for reads, never for a mutation.
    private val reads = http.newBuilder().retryOnConnectionFailure(true).build()
    private val lanProbeClient =
        http.newBuilder().connectTimeout(1800, TimeUnit.MILLISECONDS).readTimeout(1800, TimeUnit.MILLISECONDS).build()
    @Volatile private var last: String? = host.addresses.firstOrNull()

    private fun candidates(): List<String> =
        listOfNotNull(last).plus(host.addresses).distinct().filter(Host::lan)

    private fun currentRelayState(): Triple<Host, String?, ByteArray?> {
        val (mergedHost, mergedKeyB64) = ModexE2EE.latestState(deviceId, host, initialE2eeKey)
        val keyBytes =
            mergedKeyB64?.let { ModexE2EE.decodeBase64Flexible(it) }?.takeIf { it.size == 32 }
        return Triple(mergedHost, mergedHost.relayUrl?.takeIf { it.isNotBlank() }, keyBytes)
    }

    private fun request(
        ip: String,
        path: String,
        query: Map<String, String>,
        grant: String,
        method: String = "GET",
        body: ByteArray? = null,
    ): Request {
        val url =
            HttpUrl.Builder()
                .scheme("https")
                .host(ip)
                .port(host.port)
                .addPathSegment("v1")
                .addPathSegment(path)
        query.forEach { (k, v) -> url.addQueryParameter(k, v) }
        val req = Request.Builder().url(url.build()).method(method, body?.let { Once(it) })
        if (method != "HEAD") {
            token?.let { req.header("Authorization", "Bearer " + it) }
            if (grant.isNotBlank()) req.header("X-Modex-Grant", grant)
        }
        return req.build()
    }

    private fun buildInnerPath(path: String, params: Map<String, String>): String {
        val b = HttpUrl.Builder().scheme("https").host("localhost").addPathSegment("v1").addPathSegment(path)
        params.forEach { (k, v) -> b.addQueryParameter(k, v) }
        val built = b.build()
        val q = built.encodedQuery
        return if (q.isNullOrEmpty()) built.encodedPath else "${built.encodedPath}?$q"
    }

    private suspend fun probeLanReachable(): String? {
        for (ip in candidates()) {
            currentCoroutineContext().ensureActive()
            try {
                val code = exchange(request(ip, "state", emptyMap(), "", "HEAD"), probe = true, clientOverride = lanProbeClient)
                if (code.jsonPrimitive.intOrNull == 401) {
                    last = ip
                    return ip
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: IOException) {
            }
        }
        return null
    }

    private fun applyCloudHeader(rawHeader: String?, mergedHost: Host, keyB64: String?) {
        val id = deviceId ?: return
        val clean = rawHeader?.trim()?.trimEnd('/').orEmpty()
        if (clean.isEmpty() || !RelayPoolResolver.isValidRelayUrl(clean)) return
        if (clean.equals(mergedHost.relayUrl.orEmpty(), ignoreCase = true)) return
        ModexE2EE.updateState(
            id,
            ModexE2EE.RuntimeRelayState(
                pin = mergedHost.pin,
                relayUrl = clean,
                e2eePub = mergedHost.e2eePub,
                gatewayId = mergedHost.gatewayId,
                e2eeKey = keyB64,
            ),
        )
    }

    private fun maybeSilentUpgradeOnLan(ip: String, mergedHost: Host) {
        val id = deviceId ?: return
        val tok = token ?: return
        if (!ModexE2EE.shouldAttemptSilentUpgrade(id)) return
        CoroutineScope(Dispatchers.IO).launch {
            try {
                val (kp, clientPub) = ModexE2EE.generateEphemeralKeyPair()
                val reqBody = fields("client_pub" to clientPub).toString().encodeToByteArray()
                val req = request(ip, "e2ee/upgrade", emptyMap(), "", "POST", reqBody)
                http.newCall(req).execute().use { r ->
                    if (r.code != 200) return@use
                    val obj = Json.parseToJsonElement(r.body?.string().orEmpty()).jsonObject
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
                            gatewayId = obj.str("gateway_id").ifBlank { ModexE2EE.deriveGatewayId(gwPub) },
                            e2eeKey = ModexE2EE.base64UrlEncode(devKey),
                        ),
                    )
                }
            } catch (_: Exception) {
                // Silent upgrade is best-effort; retries on next LAN session.
                tok.length // retain non-null reference
            }
        }
    }

    private suspend fun exchange(
        req: Request,
        probe: Boolean = false,
        clientOverride: OkHttpClient? = null,
        onCloudUrl: ((String) -> Unit)? = null,
    ): Value = suspendCancellableCoroutine { cont ->
        val client = clientOverride ?: (if (req.method == "GET" || req.method == "HEAD") reads else http)
        val call = client.newCall(req)
        call.timeout().timeout(if (probe) 3L else 26L, TimeUnit.SECONDS)
        cont.invokeOnCancellation { call.cancel() }
        val writing = req.body != null
        val pairing = req.url.pathSegments.lastOrNull() == "pair"
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    val result = runCatching {
                        response.use { r ->
                            if (probe) return@use JsonPrimitive(r.code)
                            r.header(ModexE2EE.HEADER_CLOUD_URL)?.let { onCloudUrl?.invoke(it) }
                            if (r.code !in listOf(200, 204))
                                fail(statusError(r.code, writing, pairing))
                            if (r.code == 204) return@use Empty
                            val source = r.body?.source() ?: fail(Fault.INVALID)
                            if (source.request(MAX_PAYLOAD + 1)) fail(Fault.INVALID)
                            Json.parseToJsonElement(source.readUtf8())
                        }
                    }
                    cont.resumeWith(result)
                }
            }
        )
    }

    private suspend fun executeRaw(client: OkHttpClient, req: Request): Pair<Int, ByteArray> =
        suspendCancellableCoroutine { cont ->
            val call = client.newCall(req)
            call.timeout().timeout(28L, TimeUnit.SECONDS)
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(
                object : Callback {
                    override fun onFailure(call: Call, e: IOException) {
                        cont.resumeWithException(e)
                    }

                    override fun onResponse(call: Call, response: Response) {
                        val res = runCatching {
                            response.use { r ->
                                val source = r.body?.source() ?: return@use r.code to ByteArray(0)
                                if (source.request(MAX_PAYLOAD + 1)) fail(Fault.INVALID)
                                r.code to source.readByteArray()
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

    private suspend fun sendViaRelay(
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
        allowClockRetry: Boolean = true,
        allowFailover: Boolean = true,
    ): Value {
        val writing = method != "GET"
        val cleanBase = relayUrl.trim().trimEnd('/')
        val innerPath = buildInnerPath(path, params)
        val encBody =
            ModexE2EE.encryptRpcRequest(cleanBase, devId, devKey, tok, innerPath, method, grant, bodyBytes)
        val req =
            Request.Builder()
                .url("$cleanBase/v1/e2ee/rpc")
                .header(ModexE2EE.HEADER_DEVICE_ID, devId)
                .header(ModexE2EE.HEADER_ACCEPT_ENC, ModexE2EE.SUPPORTED_ENC)
                .post(Once(encBody, "application/octet-stream"))
                .build()

        val (outerCode, outerBytes) =
            try {
                executeRaw(if (writing) relayHttpBase else relayHttpReads, req)
            } catch (e: CancellationException) {
                throw e
            } catch (_: IOException) {
                if (!writing && allowFailover) {
                    val migrated =
                        RelayPoolResolver.resolveActiveRelayUrl(cleanBase, mergedHost.expectedGatewayId)
                    if (migrated != null) {
                        applyCloudHeader(migrated, mergedHost, ModexE2EE.base64UrlEncode(devKey))
                        return sendViaRelay(
                            mergedHost.copy(relayUrl = migrated),
                            migrated,
                            devId,
                            devKey,
                            tok,
                            path,
                            params,
                            grant,
                            method,
                            bodyBytes,
                            allowClockRetry,
                            allowFailover = false,
                        )
                    }
                }
                fail(if (writing) Fault.UNKNOWN else Fault.OFFLINE)
            }

        if (outerCode == 401) {
            if (allowClockRetry) {
                val serverTs = ModexE2EE.parseClockSkewServerTs(401, outerBytes.decodeToString())
                if (serverTs != null) {
                    ModexE2EE.recordClockSkew(req.url.host, serverTs)
                    return sendViaRelay(
                        mergedHost,
                        cleanBase,
                        devId,
                        devKey,
                        tok,
                        path,
                        params,
                        grant,
                        method,
                        bodyBytes,
                        allowClockRetry = false,
                        allowFailover = allowFailover,
                    )
                }
            }
            fail(Fault.REVOKED)
        }

        if (isGatewayOffline(outerCode, outerBytes)) {
            if (allowFailover) {
                val migrated =
                    RelayPoolResolver.resolveActiveRelayUrl(cleanBase, mergedHost.expectedGatewayId)
                if (migrated != null) {
                    applyCloudHeader(migrated, mergedHost, ModexE2EE.base64UrlEncode(devKey))
                    return sendViaRelay(
                        mergedHost.copy(relayUrl = migrated),
                        migrated,
                        devId,
                        devKey,
                        tok,
                        path,
                        params,
                        grant,
                        method,
                        bodyBytes,
                        allowClockRetry,
                        allowFailover = false,
                    )
                }
            }
            fail(Fault.OFFLINE)
        }

        if (outerCode != 200) fail(if (writing) Fault.UNKNOWN else Fault.REJECTED)

        val decrypted =
            try {
                ModexE2EE.decryptRpcResponse(outerBytes, devId, devKey)
            } catch (_: Exception) {
                fail(if (writing) Fault.UNKNOWN else Fault.INVALID)
            }
        decrypted.headers.entries
            .firstOrNull { it.key.equals(ModexE2EE.HEADER_CLOUD_URL, ignoreCase = true) }
            ?.value
            ?.let { applyCloudHeader(it, mergedHost, ModexE2EE.base64UrlEncode(devKey)) }

        if (decrypted.status !in listOf(200, 204)) fail(statusError(decrypted.status, writing))
        if (decrypted.status == 204 || decrypted.body.isEmpty()) return Empty
        return try {
            Json.parseToJsonElement(decrypted.body.decodeToString())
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
    ): Value {
        val writing = method != "GET"
        val unknown = if (path == "pair") Fault.PAIR_UNKNOWN else Fault.UNKNOWN
        val bytes = if (writing) body?.toString()?.encodeToByteArray() ?: ByteArray(0) else null
        val (mergedHost, relayUrl, devKey) = currentRelayState()
        val hasRelay = relayUrl != null && devKey != null && !deviceId.isNullOrBlank() && !token.isNullOrBlank()

        var certError = false
        val lanCandidates =
            if (candidates().isEmpty()) emptyList()
            else if (hasRelay) listOfNotNull(probeLanReachable())
            else candidates()

        for (ip in lanCandidates) {
            currentCoroutineContext().ensureActive()
            if (writing && lanCandidates.size > 1) {
                // Choose a live, verified route before committing the only write.
                try {
                    val code = exchange(request(ip, "state", emptyMap(), "", "HEAD"), probe = true)
                    if (code.jsonPrimitive.intOrNull != 401) continue
                } catch (e: IOException) {
                    if (e is SSLException) certError = true
                    continue
                }
            }
            currentCoroutineContext().ensureActive()
            try {
                val result =
                    exchange(request(ip, path, params, grant, method, bytes)) { cloudHdr ->
                        applyCloudHeader(
                            cloudHdr,
                            mergedHost,
                            devKey?.let(ModexE2EE::base64UrlEncode),
                        )
                    }
                last = ip
                if (devKey == null && path != "pair") maybeSilentUpgradeOnLan(ip, mergedHost)
                return result
            } catch (e: GatewayException) {
                if (writing && e.fault == Fault.INVALID) fail(unknown)
                throw e
            } catch (e: CancellationException) {
                throw e
            } catch (e: SSLException) {
                if (writing)
                    fail(
                        if (
                            e is javax.net.ssl.SSLHandshakeException ||
                                e is javax.net.ssl.SSLPeerUnverifiedException
                        )
                            Fault.CERTIFICATE
                        else unknown
                    )
                certError = true
            } catch (_: IOException) {
                if (writing) fail(unknown)
            } catch (_: IllegalArgumentException) {
                fail(if (writing) unknown else Fault.INVALID)
            }
        }

        if (hasRelay && !certError) {
            return sendViaRelay(
                mergedHost,
                relayUrl!!,
                deviceId!!,
                devKey!!,
                token!!,
                path,
                params,
                grant,
                method,
                bytes,
            )
        }
        fail(if (certError) Fault.CERTIFICATE else Fault.OFFLINE)
    }

    suspend fun state() = Snapshot(send("state", emptyMap(), "").obj())

    suspend fun revoke() {
        send("device", emptyMap(), "", "DELETE")
    }

    // The gateway accepts a single workspace scan at a time. Share this
    // queue across previews, search, and newly restored chat subscribers.
    private val workspace = Mutex()

    suspend fun read(grant: String, path: String, params: Map<String, String>): Value {
        if (path != "workspace") return send(path, params, grant)
        return workspace.withLock { send(path, params, grant) }
    }

    suspend fun write(grant: String, change: Obj): Obj {
        if (grant.isBlank()) fail(Fault.DENIED)
        val reply = send("action", emptyMap(), grant, "POST", change).obj()
        return checkReceipt(change, reply)
    }

    private fun stream(ip: String, thread: String, version: String) = callbackFlow {
        val call = reads.newCall(request(ip, "events", mapOf("thread" to thread), version))
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    close(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        response.use { r ->
                            if (r.code != 200) fail(statusError(r.code, false))
                            val src = r.body?.source() ?: fail(Fault.INVALID)
                            while (!call.isCanceled() && !src.exhausted()) {
                                val line = src.readUtf8LineStrict(MAX_PAYLOAD)
                                if (
                                    line.isNotBlank() &&
                                        trySendBlocking(Json.parseToJsonElement(line).jsonObject)
                                            .isFailure
                                )
                                    break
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

    private class RelayStreamRetry(val migratedUrl: String? = null, val clockCalibrated: Boolean = false) :
        IOException()

    private fun relayStream(
        relayUrl: String,
        devId: String,
        devKey: ByteArray,
        tok: String,
        thread: String,
        version: String,
    ) = callbackFlow {
        val cleanBase = relayUrl.trim().trimEnd('/')
        val encOpen = ModexE2EE.encryptStreamOpen(cleanBase, devId, devKey, tok, thread, version)
        val req =
            Request.Builder()
                .url("$cleanBase/v1/e2ee/stream")
                .header(ModexE2EE.HEADER_DEVICE_ID, devId)
                .header(ModexE2EE.HEADER_ACCEPT_ENC, "flate")
                .post(Once(encOpen, "application/octet-stream"))
                .build()
        val call = relayHttpReads.newCall(req)
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    close(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        response.use { r ->
                            if (r.code != 200) {
                                val errBytes = r.body?.bytes() ?: ByteArray(0)
                                if (r.code == 401) {
                                    val ts = ModexE2EE.parseClockSkewServerTs(401, errBytes.decodeToString())
                                    if (ts != null) {
                                        ModexE2EE.recordClockSkew(req.url.host, ts)
                                        throw RelayStreamRetry(clockCalibrated = true)
                                    }
                                    fail(Fault.REVOKED)
                                }
                                if (isGatewayOffline(r.code, errBytes)) {
                                    throw RelayStreamRetry()
                                }
                                fail(statusError(r.code, false))
                            }
                            val src = r.body?.source() ?: fail(Fault.INVALID)
                            var seq = 0L
                            while (!call.isCanceled() && !src.exhausted()) {
                                val line = src.readUtf8LineStrict(MAX_PAYLOAD)
                                if (!line.startsWith("data: ")) continue
                                val b64 = line.removePrefix("data: ").trim()
                                if (b64.isEmpty()) continue
                                val jsonStr = ModexE2EE.decryptStreamEventLine(b64, devId, devKey, seq)
                                seq++
                                val obj = Json.parseToJsonElement(jsonStr).jsonObject
                                if (obj.str("kind") == "_http_error") {
                                    val st = obj.int("status")?.toInt() ?: 500
                                    fail(statusError(st, false))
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

    fun events(thread: String, version: String): Flow<Obj> = flow {
        if (thread.isBlank() || version.isBlank()) fail(Fault.DENIED)
        val (mergedHost, initialRelay, devKey) = currentRelayState()
        val hasRelay = initialRelay != null && devKey != null && !deviceId.isNullOrBlank() && !token.isNullOrBlank()

        var problem: Fault = Fault.OFFLINE
        val lanList =
            if (candidates().isEmpty()) emptyList()
            else if (hasRelay) listOfNotNull(probeLanReachable())
            else candidates()

        for (ip in lanList) {
            var received = false
            try {
                stream(ip, thread, version).collect {
                    last = ip
                    received = true
                    emit(it)
                }
                if (received) return@flow
            } catch (e: GatewayException) {
                throw e
            } catch (e: IOException) {
                if (e is SSLException) problem = Fault.CERTIFICATE
                if (received) return@flow
            }
        }

        if (hasRelay && problem != Fault.CERTIFICATE) {
            var activeRelay = initialRelay!!
            var allowClock = true
            var allowFailover = true
            while (true) {
                var received = false
                try {
                    relayStream(activeRelay, deviceId!!, devKey!!, token!!, thread, version).collect {
                        received = true
                        emit(it)
                    }
                    return@flow
                } catch (e: GatewayException) {
                    throw e
                } catch (e: RelayStreamRetry) {
                    if (received) return@flow
                    if (e.clockCalibrated && allowClock) {
                        allowClock = false
                        continue
                    }
                    if (allowFailover) {
                        allowFailover = false
                        val migrated =
                            RelayPoolResolver.resolveActiveRelayUrl(activeRelay, mergedHost.expectedGatewayId)
                        if (migrated != null) {
                            applyCloudHeader(migrated, mergedHost, ModexE2EE.base64UrlEncode(devKey!!))
                            activeRelay = migrated
                            continue
                        }
                    }
                    fail(Fault.OFFLINE)
                } catch (_: IOException) {
                    if (received) return@flow
                    if (allowFailover) {
                        allowFailover = false
                        val migrated =
                            RelayPoolResolver.resolveActiveRelayUrl(activeRelay, mergedHost.expectedGatewayId)
                        if (migrated != null) {
                            applyCloudHeader(migrated, mergedHost, ModexE2EE.base64UrlEncode(devKey!!))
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

    companion object {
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
            val (code, bytes) =
                try {
                    suspendCancellableCoroutine<Pair<Int, ByteArray>> { cont ->
                        val call = relayHttpBase.newCall(req)
                        call.timeout().timeout(24L, TimeUnit.SECONDS)
                        cont.invokeOnCancellation { call.cancel() }
                        call.enqueue(
                            object : Callback {
                                override fun onFailure(call: Call, e: IOException) {
                                    cont.resumeWithException(e)
                                }

                                override fun onResponse(call: Call, response: Response) {
                                    val r = runCatching { response.use { it.code to (it.body?.bytes() ?: ByteArray(0)) } }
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

            val text = bytes.decodeToString()
            if (code == 530 || ((code == 502 || code == 503) && ("gateway_offline" in text.lowercase() || "gateway_unreachable" in text.lowercase()))) {
                if (allowFailover) {
                    val migrated = RelayPoolResolver.resolveActiveRelayUrl(cleanBase, invite.host.expectedGatewayId)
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
            val salt = ModexE2EE.decodeBase64Flexible(reply.str("e2ee_salt")) ?: fail(Fault.PAIR_UNKNOWN)
            if (salt.isEmpty() || reply.id.isBlank()) fail(Fault.PAIR_UNKNOWN)
            val shared = ModexE2EE.sharedSecret(kp.private, gwPub)
            val devKey = ModexE2EE.deriveDeviceKey(shared, salt, reply.id)
            val effectiveRelay =
                reply.str("relay_url").trim().trimEnd('/').takeIf {
                    it.isNotEmpty() && RelayPoolResolver.isValidRelayUrl(it)
                } ?: cleanBase
            val host =
                invite.host.copy(
                    relayUrl = effectiveRelay,
                    e2eePub = gwPub,
                    gatewayId = reply.str("gateway_id").ifBlank { ModexE2EE.deriveGatewayId(gwPub) },
                )
            return try {
                Device(reply.id, host, reply.str("token"), reply.str("host"), e2eeKey = ModexE2EE.base64UrlEncode(devKey))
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
                            gatewayId = result.str("gateway_id").ifBlank { ModexE2EE.deriveGatewayId(gwPub) },
                        )
                }
                return try {
                    Device(result.id, host, result.str("token"), result.str("host"), e2eeKey = e2eeKeyB64)
                } catch (_: GatewayException) {
                    fail(Fault.PAIR_UNKNOWN)
                }
            }
            if (hasRelay) {
                return pairViaRelay(invite, invite.host.relayUrl!!, invite.host.e2eePub!!, name, allowFailover = true)
            }
            fail(Fault.OFFLINE)
        }
    }
}
