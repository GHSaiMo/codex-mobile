package page.modex.app

import java.io.IOException
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.SSLException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch

/**
 * Consecutive-failure debouncer for background `/v1/state` polling.
 *
 * When a session is already established and no issue banner is currently displayed, a single
 * transient connectivity failure (`Fault.OFFLINE`) is suppressed and re-checked quickly
 * (`confirmDelayMs`) before surfacing the orange offline banner. Initial connections, manual
 * refreshes/reconnects, and non-transient faults (revoked/denied/certificate/server errors)
 * always surface immediately.
 */
internal class OfflinePollDebouncer(
    private val threshold: Int = DEFAULT_THRESHOLD,
    private val normalDelayMs: Long = DEFAULT_NORMAL_DELAY_MS,
    private val confirmDelayMs: Long = DEFAULT_CONFIRM_DELAY_MS,
    private val errorDelayMs: Long = DEFAULT_ERROR_DELAY_MS,
) {
    init {
        require(threshold >= 1) { "threshold must be >= 1" }
    }

    var consecutiveOfflineFailures: Int = 0
        private set

    val isPendingConfirmation: Boolean
        get() = consecutiveOfflineFailures in 1 until threshold

    fun recordSuccess() {
        consecutiveOfflineFailures = 0
    }

    fun reset() {
        consecutiveOfflineFailures = 0
    }

    /**
     * Records a poll failure and returns `true` if the UI should surface `issue` immediately, or
     * `false` if this transient offline error is being debounced pending quick confirmation.
     */
    fun recordFailure(
        isTransientOffline: Boolean,
        hasActiveSession: Boolean,
        currentlyShowingIssue: Boolean,
        manual: Boolean,
    ): Boolean {
        if (!isTransientOffline) {
            consecutiveOfflineFailures = 0
            return true
        }
        if (manual || !hasActiveSession || currentlyShowingIssue) {
            consecutiveOfflineFailures = maxOf(consecutiveOfflineFailures + 1, threshold)
            return true
        }
        consecutiveOfflineFailures++
        return consecutiveOfflineFailures >= threshold
    }

    fun nextPollDelayMs(hasIssue: Boolean): Long =
        when {
            hasIssue -> errorDelayMs
            isPendingConfirmation -> confirmDelayMs
            else -> normalDelayMs
        }

    companion object {
        const val DEFAULT_THRESHOLD = 2
        const val DEFAULT_NORMAL_DELAY_MS = 10_000L
        const val DEFAULT_CONFIRM_DELAY_MS = 2_000L
        const val DEFAULT_ERROR_DELAY_MS = 3_800L
    }
}

internal enum class LanProbeOutcome {
    REACHABLE,
    TIMEOUT,
    TRANSIENT_ERROR,
    DEFINITE_UNREACHABLE,
    CERTIFICATE_ERROR,
}

/**
 * High-jitter resilient LAN reachability probe orchestration.
 *
 * A cold TLS 1.3 + HTTP HEAD `/v1/state` probe requires 3 RTTs (TCP + TLS 1.3 + HEAD). Under
 * congested Wi-Fi or VPN TUN jitter (~1 s RTT), a 1.8 s timeout falsely poisons the negative route
 * cache. Probing candidates concurrently with a 2.6 s connect/read budget (4.0 s total call cap)
 * absorbs ~1 s RTT jitter while keeping blackholed offline fallback <= 2.6 s across all IPs. A
 * single lightweight retry runs only on transient socket errors or when a recently active LAN
 * route timed out, never delaying remote cellular/relay failover.
 */
internal object LanProbePolicy {
    const val CONNECT_TIMEOUT_MS = 2_600L
    const val READ_TIMEOUT_MS = 2_600L
    const val CALL_TIMEOUT_MS = 4_000L

    const val RETRY_CONNECT_TIMEOUT_MS = 1_800L
    const val RETRY_READ_TIMEOUT_MS = 1_800L
    const val RETRY_CALL_TIMEOUT_MS = 2_800L

    const val RETRY_BACKOFF_MS = 150L
    const val RECENT_LAN_WINDOW_MS = 60_000L

    fun classifyFailure(error: IOException): LanProbeOutcome =
        when (error) {
            is SSLException -> LanProbeOutcome.CERTIFICATE_ERROR
            is SocketTimeoutException,
            is InterruptedIOException -> LanProbeOutcome.TIMEOUT
            is NoRouteToHostException,
            is UnknownHostException,
            is ConnectException -> LanProbeOutcome.DEFINITE_UNREACHABLE
            else -> LanProbeOutcome.TRANSIENT_ERROR
        }

    suspend fun probeCandidates(
        candidates: List<String>,
        preferRetryOnTimeout: Boolean,
        retryBackoffMs: Long = RETRY_BACKOFF_MS,
        probeAttempt: suspend (ip: String, isRetry: Boolean) -> LanProbeOutcome,
    ): String? {
        if (candidates.isEmpty()) return null

        val (firstWinner, firstOutcomes) = runPass(candidates, isRetry = false, probeAttempt)
        if (firstWinner != null) return firstWinner

        val transientIps = candidates.filter { firstOutcomes[it] == LanProbeOutcome.TRANSIENT_ERROR }
        val timeoutIps = candidates.filter { firstOutcomes[it] == LanProbeOutcome.TIMEOUT }
        val retryTargets =
            when {
                transientIps.isNotEmpty() -> transientIps
                preferRetryOnTimeout && timeoutIps.isNotEmpty() -> timeoutIps
                else -> emptyList()
            }
        if (retryTargets.isEmpty()) return null

        if (retryBackoffMs > 0L) delay(retryBackoffMs)
        val (retryWinner, _) = runPass(retryTargets, isRetry = true, probeAttempt)
        return retryWinner
    }

    private suspend fun runPass(
        candidates: List<String>,
        isRetry: Boolean,
        probeAttempt: suspend (ip: String, isRetry: Boolean) -> LanProbeOutcome,
    ): Pair<String?, Map<String, LanProbeOutcome>> {
        if (candidates.size == 1) {
            val ip = candidates[0]
            val outcome = probeAttempt(ip, isRetry)
            return (if (outcome == LanProbeOutcome.REACHABLE) ip else null) to mapOf(ip to outcome)
        }

        val outcomes = ConcurrentHashMap<String, LanProbeOutcome>()
        var winner: String? = null
        coroutineScope {
            val winnerSignal = CompletableDeferred<String?>()
            val jobs = ArrayList<Job>(candidates.size)
            for (ip in candidates) {
                jobs +=
                    launch {
                        val outcome = probeAttempt(ip, isRetry)
                        outcomes[ip] = outcome
                        if (outcome == LanProbeOutcome.REACHABLE) {
                            winnerSignal.complete(ip)
                        }
                    }
            }
            val watcher =
                launch {
                    jobs.joinAll()
                    winnerSignal.complete(null)
                }
            winner = winnerSignal.await()
            watcher.cancel()
            if (winner != null) {
                jobs.forEach { it.cancel() }
            }
            jobs.joinAll()
        }
        return winner to outcomes.toMap()
    }
}
