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

internal class Once(private val data: ByteArray) : RequestBody() {
    override fun isOneShot() = true

    override fun contentType() = "application/json".toMediaType()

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

class Gateway private constructor(private val host: Host, private val token: String?) {
    constructor(device: Device) : this(device.host, device.token)

    private val http = pinned(host)
    // Stale connections can be replaced for reads, never for a mutation.
    private val reads = http.newBuilder().retryOnConnectionFailure(true).build()
    @Volatile private var last = host.addresses.first()

    private fun candidates() = (listOf(last) + host.addresses).distinct()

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
        val req = Request.Builder().url(url.build()).method(method, body?.let(::Once))
        if (method != "HEAD") {
            token?.let { req.header("Authorization", "Bearer " + it) }
            if (grant.isNotBlank()) req.header("X-Modex-Grant", grant)
        }
        return req.build()
    }

    private suspend fun exchange(req: Request, probe: Boolean = false): Value =
        suspendCancellableCoroutine { cont ->
            val call =
                (if (req.method == "GET" || req.method == "HEAD") reads else http).newCall(req)
            call.timeout().timeout(if (probe) 3L else 26L, TimeUnit.SECONDS)
            cont.invokeOnCancellation { call.cancel() }
            val writing = req.body != null
            val pairing = req.url.pathSegments.last() == "pair"
            call.enqueue(
                object : Callback {
                    override fun onFailure(call: Call, e: IOException) {
                        cont.resumeWithException(e)
                    }

                    override fun onResponse(call: Call, response: Response) {
                        val result = runCatching {
                            response.use { r ->
                                if (probe) return@use JsonPrimitive(r.code)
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
        var certError = false
        for (ip in candidates()) {
            currentCoroutineContext().ensureActive()
            if (writing && host.addresses.size > 1) {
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
                val result = exchange(request(ip, path, params, grant, method, bytes))
                last = ip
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

    fun events(thread: String, version: String): Flow<Obj> = flow {
        if (thread.isBlank() || version.isBlank()) fail(Fault.DENIED)
        var problem: Fault = Fault.OFFLINE
        for (ip in candidates()) {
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
                if (received) break
            }
        }
        fail(problem)
    }

    companion object {
        suspend fun pair(invite: Invitation, name: String): Device {
            val transport = Gateway(invite.host, null)
            val body = fields("name" to name, "code" to invite.code)
            val result = transport.send("pair", emptyMap(), "", "POST", body).obj()
            val host = invite.host.copy(addresses = transport.candidates())
            return try {
                Device(result.id, host, result.str("token"), result.str("host"))
            } catch (_: GatewayException) {
                fail(Fault.PAIR_UNKNOWN)
            }
        }
    }
}
