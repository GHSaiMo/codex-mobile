package page.modex.app

import java.io.IOException
import java.net.URI
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/**
 * Stateless auto-discovery for Modex's multi-VPS relay pool (`dispatcher.modex.page`).
 * Expands `r-{sid}.*` templates, concurrently probes `/healthz`, and verifies `gateway_id`
 * matches the pinned gateway E2EE public key before migrating.
 */
object RelayPoolResolver {
    private const val POOL_URL = "https://dispatcher.modex.page/api/relay/pool"
    private const val CACHE_TTL_MS = 15 * 60_000L
    private const val FORCE_COOLDOWN_MS = 5 * 60_000L
    private const val MAX_POOL_BODY_BYTES = 256L * 1024L
    private const val MAX_HEALTHZ_BODY_BYTES = 64L * 1024L

    private val DNS_LABEL = Regex("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
    private val PUBLIC_TLD = Regex("^(?:[a-z]{2,24}|xn--[a-z0-9-]{2,59})$")
    private val DISALLOWED_TLDS = setOf("local", "localhost", "internal", "lan", "arpa", "home", "invalid", "test")

    private fun parseCanonicalIPv4(host: String): IntArray? {
        val parts = host.split('.')
        if (parts.size != 4) return null
        val octets = IntArray(4)
        for (i in 0 until 4) {
            val part = parts[i]
            val v = part.toIntOrNull() ?: return null
            if (v !in 0..255 || v.toString() != part) return null
            octets[i] = v
        }
        return octets
    }

    internal fun isPublicIPv4(host: String): Boolean {
        val o = parseCanonicalIPv4(host) ?: return false
        val a = o[0]
        val b = o[1]
        val c = o[2]
        if (a == 0 || a == 10 || a == 127 || a >= 224) return false
        if (a == 100 && b in 64..127) return false
        if (a == 169 && b == 254) return false
        if (a == 172 && b in 16..31) return false
        if (a == 192 && b == 0 && (c == 0 || c == 2)) return false
        if (a == 192 && b == 168) return false
        if (a == 198 && (b == 18 || b == 19)) return false
        if (a == 198 && b == 51 && c == 100) return false
        if (a == 203 && b == 0 && c == 113) return false
        return true
    }

    data class PoolNode(val id: String, val region: String, val priority: Int, val hostTemplate: String)

    @Volatile private var cachedNodes: List<PoolNode> = emptyList()
    @Volatile private var cachedAtMs: Long = 0L

    private val probeHttp: OkHttpClient by lazy {
        sharedOkHttpBase
            .newBuilder()
            .connectTimeout(3500, TimeUnit.MILLISECONDS)
            .readTimeout(3500, TimeUnit.MILLISECONDS)
            .writeTimeout(3500, TimeUnit.MILLISECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
    }

    fun isValidRelayUrl(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.length > 256) return false
        val uri = try {
            URI(trimmed)
        } catch (_: Exception) {
            return false
        }
        if (!uri.scheme.equals("https", ignoreCase = true)) return false
        if (uri.userInfo != null || uri.rawQuery != null || uri.rawFragment != null) return false
        if (uri.port != -1 && uri.port !in 1..65535) return false
        val path = uri.rawPath.orEmpty()
        if (path.isNotEmpty() && path != "/") return false
        val host = uri.host?.lowercase() ?: return false
        if (host.isEmpty() || Host.lan(host) || host == "localhost" || host.endsWith(".local")) return false
        if (parseCanonicalIPv4(host) != null) {
            return isPublicIPv4(host)
        }
        val labels = host.split('.')
        if (labels.size < 2 || labels.any { !DNS_LABEL.matches(it) }) return false
        val tld = labels.last()
        return PUBLIC_TLD.matches(tld) && tld !in DISALLOWED_TLDS
    }

    fun isOfficialRelayHost(raw: String): Boolean {
        val host =
            try {
                val u = if ("://" in raw) URI(raw) else URI("https://$raw")
                u.host?.lowercase().orEmpty()
            } catch (_: Exception) {
                ""
            }
        return host == "modex.page" || host.endsWith(".modex.page")
    }

    fun extractSid(relayUrl: String?): String? {
        val raw = relayUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val host =
            try {
                URI(if ("://" in raw) raw else "https://$raw").host?.lowercase().orEmpty()
            } catch (_: Exception) {
                return null
            }
        val first = host.substringBefore('.')
        val cand = if (first.startsWith("r-")) first.removePrefix("r-") else first
        if (cand.length !in 6..16) return null
        if (!cand.all { it in '0'..'9' || it in 'a'..'f' }) return null
        return cand
    }

    internal fun isValidTemplate(raw: String): Boolean {
        val t = raw.trim().lowercase()
        if ("{sid}" !in t || t.any { it in setOf('/', '\\', ':', '@', '?', '#', '*') }) return false
        val sample = "https://" + t.replace("{sid}", "a1b2c3d4")
        return isValidRelayUrl(sample) && isOfficialRelayHost(sample)
    }

    private suspend fun Call.await(): Response = suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { cancel() }
        enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (!cont.isCancelled) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    if (cont.isCancelled) response.close() else cont.resume(response)
                }
            }
        )
    }

    suspend fun fetchPoolNodes(forceRefresh: Boolean = false): List<PoolNode> {
        val now = System.currentTimeMillis()
        val ttl = if (forceRefresh) FORCE_COOLDOWN_MS else CACHE_TTL_MS
        if (cachedNodes.isNotEmpty() && now - cachedAtMs < ttl) return cachedNodes
        try {
            val req = Request.Builder().url(POOL_URL).get().build()
            probeHttp.newCall(req).await().use { resp ->
                if (!resp.isSuccessful) return cachedNodes
                val parsed =
                    withContext(Dispatchers.IO) {
                        val bodyText = readBoundedUtf8(resp.body, MAX_POOL_BODY_BYTES)
                        val root = Json.parseToJsonElement(bodyText).jsonObject
                        root["nodes"].rows().mapNotNull { o ->
                            val id = o.str("id")
                            val tmpl = o.str("host_template").lowercase()
                            if (id.isBlank() || !isValidTemplate(tmpl)) null
                            else PoolNode(id, o.str("region"), o.int("priority")?.toInt() ?: 100, tmpl)
                        }
                    }
                if (parsed.isNotEmpty()) {
                    cachedNodes = parsed
                    cachedAtMs = now
                }
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Exception) {
        }
        return cachedNodes
    }

    suspend fun resolveActiveRelayUrl(failedUrl: String, expectedGatewayId: String?): String? {
        if (!isOfficialRelayHost(failedUrl)) return null
        if (expectedGatewayId.isNullOrBlank()) return null
        val sid = extractSid(failedUrl) ?: return null
        val failedClean = failedUrl.trim().trimEnd('/').lowercase()
        val seen = linkedSetOf(failedClean)

        val firstWave = expand(fetchPoolNodes(false), sid, seen)
        probeFastest(firstWave, expectedGatewayId)?.let { return it }

        val secondWave = expand(fetchPoolNodes(true), sid, seen)
        return probeFastest(secondWave, expectedGatewayId)
    }

    private fun expand(nodes: List<PoolNode>, sid: String, seen: MutableSet<String>): List<String> =
        nodes.mapNotNull { n ->
            val cand = "https://" + n.hostTemplate.replace("{sid}", sid).lowercase()
            if (isValidRelayUrl(cand) && seen.add(cand)) cand else null
        }

    internal suspend fun <T> raceFirstNonNull(tasks: List<suspend () -> T?>): T? = coroutineScope {
        if (tasks.isEmpty()) return@coroutineScope null
        val winner = CompletableDeferred<T?>()
        val remaining = AtomicInteger(tasks.size)
        val jobs =
            tasks.map { task ->
                launch {
                    try {
                        val res = task()
                        if (res != null) {
                            winner.complete(res)
                        }
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (_: Exception) {
                    } finally {
                        if (remaining.decrementAndGet() == 0 && !winner.isCompleted) {
                            winner.complete(null)
                        }
                    }
                }
            }
        try {
            winner.await()
        } finally {
            jobs.forEach { it.cancel() }
        }
    }

    internal fun verifyAndRecordHealthz(
        base: String,
        pinnedGatewayId: String,
        capsHeader: String?,
        healthzObj: Obj,
    ): Boolean {
        val matched =
            healthzObj.str("status") == "ok" &&
                healthzObj.flag("e2ee") &&
                healthzObj.str("gateway_id") == pinnedGatewayId
        if (!matched) return false
        ModexE2EE.recordHealthzCapabilities(
            relayBaseUrl = base,
            gatewayId = pinnedGatewayId,
            capsHeader = capsHeader,
            healthzObj = healthzObj,
        )
        return true
    }

    private suspend fun probeFastest(candidates: List<String>, expectedGatewayId: String?): String? {
        val pinnedGatewayId = expectedGatewayId?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        if (candidates.isEmpty()) return null
        return raceFirstNonNull(
            candidates.map { base ->
                suspend {
                    val req = Request.Builder().url("$base/healthz").get().build()
                    probeHttp.newCall(req).await().use { r ->
                        if (r.code != 200) return@use null
                        val capsHeader = r.header(ModexE2EE.HEADER_CAPS)
                        val obj =
                            withContext(Dispatchers.IO) {
                                val bodyText = readBoundedUtf8(r.body, MAX_HEALTHZ_BODY_BYTES)
                                Json.parseToJsonElement(bodyText).jsonObject
                            }
                        if (verifyAndRecordHealthz(base, pinnedGatewayId, capsHeader, obj)) base
                        else null
                    }
                }
            }
        )
    }
}
