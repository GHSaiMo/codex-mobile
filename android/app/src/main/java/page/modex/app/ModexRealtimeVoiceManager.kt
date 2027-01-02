package page.modex.app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.SystemClock
import android.util.Base64
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Experimental Codex Realtime Voice full-duplex audio & SSE/NDJSON bridge manager.
 *
 * - Captures 24kHz mono PCM16 (`VOICE_COMMUNICATION` + hardware `AcousticEchoCanceler` &
 *   `NoiseSuppressor`) and streams 250ms chunks (12,000 bytes) to `POST /v1/realtime/audio`.
 * - Subscribes to `gateway.realtimeEvents(sessionId, grant)` (supporting both LAN TLS and E2EE
 *   relay) and plays incoming PCM16 via an `AudioTrack` sharing `audioRecord.audioSessionId` with
 *   a 100ms jitter buffer and linear resampler when sample rate differs from 24kHz.
 * - Sends `POST /v1/realtime/stop` on hangup or dispose.
 */
class ModexRealtimeVoiceManager(context: Context) {
    private val appContext: Context = context.applicationContext ?: context

    sealed class CallState {
        data object Idle : CallState()
        data object Connecting : CallState()
        data object Listening : CallState()
        data class Failed(val message: String) : CallState()
    }

    enum class TranscriptRole {
        AI,
        USER,
    }

    companion object {
        private const val SAMPLE_RATE = 24000
        internal const val MIN_SAMPLE_RATE = 8000
        internal const val MAX_SAMPLE_RATE = 96000
        internal const val MAX_RESAMPLED_BYTES = 2 * 1024 * 1024
        private const val CHUNK_SAMPLES = 6000 // 250ms @ 24kHz mono
        private const val CHUNK_BYTES = CHUNK_SAMPLES * 2 // 12,000 bytes
        private const val MIN_JITTER_BYTES = 4800 // 100ms @ 24kHz PCM16

        private val stopNotifyScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        fun hasRecordPermission(context: Context): Boolean =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED

        internal fun normalizeSampleRate(raw: Int?): Int {
            if (raw == null || raw <= 0) return SAMPLE_RATE
            return raw.coerceIn(MIN_SAMPLE_RATE, MAX_SAMPLE_RATE)
        }

        internal fun resamplePcm16Mono(src: ByteArray, fromRate: Int, toRate: Int): ByteArray {
            val inSamples = src.size / 2
            if (inSamples <= 1) return src
            val clampedFrom = fromRate.coerceIn(MIN_SAMPLE_RATE, MAX_SAMPLE_RATE)
            val clampedTo = toRate.coerceIn(MIN_SAMPLE_RATE, MAX_SAMPLE_RATE)
            if (clampedFrom == clampedTo) return src
            val ratio = clampedFrom.toDouble() / clampedTo.toDouble()
            val maxOutSamples = MAX_RESAMPLED_BYTES / 2
            val outSamples =
                (inSamples / ratio)
                    .roundToInt()
                    .coerceIn(1, maxOutSamples)
            val out = ByteArray(outSamples * 2)
            for (i in 0 until outSamples) {
                val pos = i * ratio
                val idx0 = pos.toInt().coerceIn(0, inSamples - 1)
                val idx1 = (idx0 + 1).coerceAtMost(inSamples - 1)
                val frac = (pos - idx0).toFloat()
                val s0 =
                    ((src[idx0 * 2 + 1].toInt() shl 8) or (src[idx0 * 2].toInt() and 0xFF))
                        .toShort()
                val s1 =
                    ((src[idx1 * 2 + 1].toInt() shl 8) or (src[idx1 * 2].toInt() and 0xFF))
                        .toShort()
                val interpolated = (s0 + (s1 - s0) * frac).roundToInt().coerceIn(-32768, 32767)
                out[i * 2] = (interpolated and 0xFF).toByte()
                out[i * 2 + 1] = ((interpolated shr 8) and 0xFF).toByte()
            }
            return out
        }
    }

    var callState by mutableStateOf<CallState>(CallState.Idle)
        private set
    var isInCall by mutableStateOf(false)
        private set
    var sessionId by mutableStateOf("")
        private set
    var isMicMuted by mutableStateOf(false)
        private set
    var isSpeakerMuted by mutableStateOf(false)
        private set
    var isAgentSpeaking by mutableStateOf(false)
        private set
    var liveTranscriptText by mutableStateOf("")
        private set
    var liveTranscriptRole by mutableStateOf(TranscriptRole.AI)
        private set
    var durationSeconds by mutableIntStateOf(0)
        private set
    var soundLevels by mutableStateOf(List(16) { 0.14f })
        private set

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val audioMutex = Mutex()
    private var activeSession: Session? = null
    @Volatile private var callGeneration = 0L

    private var lifecycleJob: Job? = null
    private var captureJob: Job? = null
    private var uploadJob: Job? = null
    private var playbackJob: Job? = null
    private var eventsJob: Job? = null
    private var durationJob: Job? = null
    private var transcriptClearJob: Job? = null
    private var speakingDecayJob: Job? = null
    private var chunkChannel: Channel<ByteArray>? = null
    private var playbackChannel: Channel<ByteArray>? = null

    @Volatile private var audioRunning = false
    @Volatile private var audioOwnerGen = 0L
    @Volatile private var audioRecord: AudioRecord? = null
    @Volatile private var audioTrack: AudioTrack? = null
    private var aec: AcousticEchoCanceler? = null
    private var ns: NoiseSuppressor? = null
    private var prevAudioMode: Int? = null
    private var prevSpeakerphoneOn: Boolean? = null

    private val jitterBuffer = ByteArrayOutputStream()
    private var jitterBuffering = true

    fun dismissFailure() {
        if (callState is CallState.Failed) callState = CallState.Idle
    }

    fun startCall(session: Session, threadId: String) {
        val cleanThread = threadId.trim()
        if (cleanThread.isEmpty()) {
            callState = CallState.Failed("请先发送首条消息创建会话，再使用实时语音。".loc)
            return
        }
        if (isInCall) return
        if (!hasRecordPermission(appContext)) {
            callState = CallState.Failed("麦克风权限未开启，请在系统设置中允许 Modex 访问麦克风。".loc)
            return
        }

        val gen = ++callGeneration
        activeSession = session
        sessionId = ""
        isMicMuted = false
        isSpeakerMuted = false
        isAgentSpeaking = false
        liveTranscriptText = ""
        liveTranscriptRole = TranscriptRole.AI
        durationSeconds = 0
        soundLevels = List(16) { 0.14f }
        callState = CallState.Connecting
        isInCall = true
        jitterBuffer.reset()
        jitterBuffering = true

        lifecycleJob?.cancel()
        lifecycleJob =
            scope.launch {
                val sid =
                    try {
                        val reply =
                            session.requestJson(
                                path = "realtime/start",
                                method = "POST",
                                body =
                                    fields(
                                        "thread" to cleanThread,
                                        "outputModality" to "audio",
                                    ),
                                timeoutSec = 20L,
                            ).obj()
                        val err = reply.str("error").trim()
                        if (err.isNotEmpty()) {
                            failAndEnd(gen, err)
                            return@launch
                        }
                        val resolved =
                            reply.str("sessionId").ifBlank { reply.str("session_id") }.trim()
                        if (resolved.isEmpty()) {
                            failAndEnd(gen, "实时语音启动失败：网关未返回会话标识。".loc)
                            return@launch
                        }
                        resolved
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (e: GatewayException) {
                        val msg =
                            when (e.fault) {
                                Fault.REJECTED ->
                                    e.detail?.takeIf { it.isNotBlank() }
                                        ?: "当前电脑端 Codex 或网关暂不支持实验性实时语音。".loc
                                Fault.CHANGED -> "已有进行中的实时语音会话，请稍后重试。".loc
                                Fault.OFFLINE -> "无法连接电脑网关，请检查网络后重试。".loc
                                else -> e.notice().loc
                            }
                        failAndEnd(gen, msg)
                        return@launch
                    } catch (_: Exception) {
                        failAndEnd(gen, "实时语音启动失败，请稍后重试。".loc)
                        return@launch
                    }

                if (callGeneration != gen || !isInCall) return@launch
                sessionId = sid

                val audioOk =
                    try {
                        withContext(Dispatchers.IO) {
                            audioMutex.withLock {
                                if (callGeneration != gen || !isInCall) {
                                    false
                                } else {
                                    setupFullDuplexAudioLocked(gen)
                                }
                            }
                        }
                    } catch (ce: CancellationException) {
                        stopNotifyScope.launch {
                            audioMutex.withLock {
                                if (audioOwnerGen == gen || !audioRunning) {
                                    releaseAudioResourcesLocked()
                                }
                            }
                        }
                        throw ce
                    }
                if (callGeneration != gen || !isInCall) {
                    stopNotifyScope.launch {
                        audioMutex.withLock {
                            if (audioOwnerGen == gen || !audioRunning) {
                                releaseAudioResourcesLocked()
                            }
                        }
                    }
                    return@launch
                }
                if (!audioOk) {
                    failAndEnd(gen, "麦克风或实时音频引擎初始化失败。".loc)
                    return@launch
                }

                startDurationTimer(gen)
                val ch = Channel<ByteArray>(capacity = 4, onBufferOverflow = BufferOverflow.DROP_OLDEST)
                chunkChannel = ch
                val playCh = Channel<ByteArray>(capacity = 64, onBufferOverflow = BufferOverflow.DROP_OLDEST)
                playbackChannel = playCh
                startCaptureLoop(gen, ch)
                startPlaybackLoop(gen, playCh)
                startUploadLoop(gen, session, sid, ch)
                startEventStream(gen, session, sid)
            }
    }

    private fun failAndEnd(gen: Long, message: String) {
        if (callGeneration != gen) return
        callState = CallState.Failed(message)
        endCall(preserveFailure = true)
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun setupFullDuplexAudioLocked(gen: Long): Boolean {
        releaseAudioResourcesLocked()
        if (callGeneration != gen || !isInCall) return false
        val am = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (am != null) {
            prevAudioMode = am.mode
            prevSpeakerphoneOn = am.isSpeakerphoneOn
            runCatching {
                am.mode = AudioManager.MODE_IN_COMMUNICATION
                am.isSpeakerphoneOn = true
            }
        }

        val minRec =
            AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
        if (minRec <= 0) {
            releaseAudioResourcesLocked()
            return false
        }
        val recBuf = maxOf(minRec * 2, CHUNK_BYTES)

        val record =
            runCatching {
                    AudioRecord(
                        MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                        SAMPLE_RATE,
                        AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        recBuf,
                    )
                }
                .getOrNull()
                ?.takeIf { it.state == AudioRecord.STATE_INITIALIZED }
        if (record == null) {
            releaseAudioResourcesLocked()
            return false
        }

        val sharedSessionId = record.audioSessionId
        if (AcousticEchoCanceler.isAvailable()) {
            runCatching {
                aec = AcousticEchoCanceler.create(sharedSessionId)?.apply { enabled = true }
            }
        }
        if (NoiseSuppressor.isAvailable()) {
            runCatching {
                ns = NoiseSuppressor.create(sharedSessionId)?.apply { enabled = true }
            }
        }

        val minPlay =
            AudioTrack.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
        if (minPlay <= 0) {
            runCatching { record.release() }
            releaseAudioResourcesLocked()
            return false
        }
        val playBuf = maxOf(minPlay * 3, CHUNK_BYTES * 2)
        val track =
            runCatching {
                    AudioTrack.Builder()
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build()
                        )
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(SAMPLE_RATE)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                                .build()
                        )
                        .setBufferSizeInBytes(playBuf)
                        .setTransferMode(AudioTrack.MODE_STREAM)
                        .setSessionId(sharedSessionId)
                        .build()
                }
                .getOrNull()
                ?.takeIf { it.state == AudioTrack.STATE_INITIALIZED }
        if (track == null) {
            runCatching { record.release() }
            releaseAudioResourcesLocked()
            return false
        }

        if (callGeneration != gen || !isInCall) {
            runCatching { record.release() }
            runCatching { track.release() }
            releaseAudioResourcesLocked()
            return false
        }

        return try {
            record.startRecording()
            track.play()
            audioOwnerGen = gen
            audioRecord = record
            audioTrack = track
            audioRunning = true
            true
        } catch (_: Exception) {
            runCatching { record.release() }
            runCatching { track.release() }
            releaseAudioResourcesLocked()
            false
        }
    }

    private fun startDurationTimer(gen: Long) {
        val startedAt = SystemClock.elapsedRealtime()
        durationJob?.cancel()
        durationJob =
            scope.launch {
                while (isActive && callGeneration == gen && isInCall) {
                    durationSeconds = ((SystemClock.elapsedRealtime() - startedAt) / 1000L).toInt()
                    delay(500)
                }
            }
    }

    private fun startCaptureLoop(gen: Long, channel: Channel<ByteArray>) {
        captureJob?.cancel()
        captureJob =
            scope.launch(Dispatchers.IO) {
                val rec = audioRecord ?: return@launch
                val accum = ByteArrayOutputStream(CHUNK_BYTES)
                val tmp = ByteArray(2400) // 50ms reads
                var lastMeterMs = 0L
                while (isActive && audioRunning && callGeneration == gen) {
                    val read =
                        try {
                            rec.read(tmp, 0, tmp.size)
                        } catch (_: Exception) {
                            break
                        }
                    if (read <= 0) continue

                    if (isMicMuted) {
                        accum.write(ByteArray(read))
                    } else {
                        accum.write(tmp, 0, read)
                    }

                    val nowMs = SystemClock.elapsedRealtime()
                    if (nowMs - lastMeterMs >= 65L && !isAgentSpeaking) {
                        lastMeterMs = nowMs
                        val lvl = if (isMicMuted) 0.08f else pcmLevel(tmp, read)
                        withContext(Dispatchers.Main.immediate) {
                            if (callGeneration == gen && isInCall && !isAgentSpeaking) {
                                soundLevels = soundLevels.drop(1) + lvl
                            }
                        }
                    }

                    if (accum.size() >= CHUNK_BYTES) {
                        val all = accum.toByteArray()
                        accum.reset()
                        channel.trySend(all.copyOfRange(0, CHUNK_BYTES))
                        if (all.size > CHUNK_BYTES) {
                            accum.write(all, CHUNK_BYTES, all.size - CHUNK_BYTES)
                        }
                    }
                }
            }
    }

    private fun startPlaybackLoop(gen: Long, channel: Channel<ByteArray>) {
        playbackJob?.cancel()
        playbackJob =
            scope.launch(Dispatchers.IO) {
                val track = audioTrack ?: return@launch
                for (chunk in channel) {
                    if (!isActive || !audioRunning || callGeneration != gen) break
                    if (!isSpeakerMuted) {
                        runCatching { track.write(chunk, 0, chunk.size) }
                    }
                }
            }
    }

    private fun startUploadLoop(
        gen: Long,
        session: Session,
        sid: String,
        channel: Channel<ByteArray>,
    ) {
        uploadJob?.cancel()
        uploadJob =
            scope.launch(Dispatchers.IO) {
                for (chunk in channel) {
                    if (!isActive || callGeneration != gen) break
                    val b64 = Base64.encodeToString(chunk, Base64.NO_WRAP)
                    try {
                        session.requestJson(
                            path = "realtime/audio",
                            method = "POST",
                            body =
                                fields(
                                    "sessionId" to sid,
                                    "data" to b64,
                                    "sampleRate" to SAMPLE_RATE,
                                    "numChannels" to 1,
                                    "samplesPerChannel" to chunk.size / 2,
                                ),
                            timeoutSec = 10L,
                        )
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (e: GatewayException) {
                        if (e.fault in setOf(Fault.REJECTED, Fault.REVOKED, Fault.DENIED)) {
                            withContext(Dispatchers.Main.immediate) {
                                failAndEnd(gen, "实时语音连接已失效。".loc)
                            }
                            break
                        }
                    } catch (_: Exception) {
                        // Drop single transient audio frame while stream stays healthy
                    }
                }
            }
    }

    private fun startEventStream(gen: Long, session: Session, sid: String) {
        eventsJob?.cancel()
        eventsJob =
            scope.launch {
                try {
                    session.api.realtimeEvents(sid, session.access.version).collect { event ->
                        ensureActive()
                        if (callGeneration != gen || !isInCall) throw CancellationException()
                        handleEvent(event, gen)
                    }
                    if (callGeneration == gen && isInCall) endCall()
                } catch (ce: CancellationException) {
                    throw ce
                } catch (e: Exception) {
                    if (callGeneration == gen && isInCall) {
                        failAndEnd(gen, "实时语音流已断开：%s".loc(e.notice().loc))
                    }
                }
            }
    }

    private fun handleEvent(event: Obj, gen: Long) {
        val kind = event.str("kind").ifBlank { event.str("type") }.trim()
        when (kind) {
            "started" -> callState = CallState.Listening
            "ping", "keepalive", "" -> Unit
            "transcriptDelta" -> {
                if (callState is CallState.Connecting) callState = CallState.Listening
                val role =
                    if (event.str("role").equals("user", ignoreCase = true)) TranscriptRole.USER
                    else TranscriptRole.AI
                val delta = event.str("delta").ifEmpty { event.str("text") }
                if (delta.isEmpty()) return
                if (liveTranscriptRole != role) {
                    liveTranscriptRole = role
                    liveTranscriptText = delta
                } else {
                    liveTranscriptText = (liveTranscriptText + delta).takeLast(260)
                }
                scheduleTranscriptClear(gen)
            }
            "transcriptDone" -> {
                if (callState is CallState.Connecting) callState = CallState.Listening
                val role =
                    if (event.str("role").equals("user", ignoreCase = true)) TranscriptRole.USER
                    else TranscriptRole.AI
                val text = event.str("text").ifEmpty { event.str("delta") }.trim()
                if (text.isEmpty()) return
                liveTranscriptRole = role
                liveTranscriptText = text
                scheduleTranscriptClear(gen)
            }
            "outputAudio", "outputAudioDelta" -> {
                if (callState is CallState.Connecting) callState = CallState.Listening
                val audioObj = event["audio"].obj()
                val b64 = audioObj.str("data").ifBlank { event.str("data") }
                if (b64.isEmpty()) return
                val rawPcm = runCatching { Base64.decode(b64, Base64.DEFAULT) }.getOrNull() ?: return
                val rawSr =
                    (audioObj.int("sampleRate") ?: event.int("sampleRate"))?.toInt()
                val sr = normalizeSampleRate(rawSr)
                val pcm24k = if (sr != SAMPLE_RATE) resamplePcm16Mono(rawPcm, sr, SAMPLE_RATE) else rawPcm
                enqueuePlayback(pcm24k, gen)
            }
            "error" -> {
                val msg = event.str("message").trim().ifEmpty { "实时语音发生错误".loc }
                failAndEnd(gen, msg)
            }
            "closed" -> {
                val reason = event.str("reason").trim()
                if (reason.isNotEmpty() && reason !in setOf("requested", "normal", "client_closed")) {
                    failAndEnd(gen, "实时语音已结束：%s".loc(reason))
                } else {
                    endCall()
                }
            }
        }
    }

    private fun enqueuePlayback(pcm: ByteArray, gen: Long) {
        if (pcm.isEmpty() || !audioRunning) return
        val level = pcmLevel(pcm, pcm.size)
        isAgentSpeaking = true
        soundLevels = soundLevels.drop(1) + level
        speakingDecayJob?.cancel()
        speakingDecayJob =
            scope.launch {
                delay(420)
                if (callGeneration == gen) isAgentSpeaking = false
            }
        jitterBuffer.write(pcm)
        if (jitterBuffering && jitterBuffer.size() < MIN_JITTER_BYTES) return
        jitterBuffering = false
        val toWrite = jitterBuffer.toByteArray()
        jitterBuffer.reset()
        playbackChannel?.trySend(toWrite)
    }

    private fun scheduleTranscriptClear(gen: Long) {
        transcriptClearJob?.cancel()
        transcriptClearJob =
            scope.launch {
                delay(4000)
                if (callGeneration == gen) liveTranscriptText = ""
            }
    }

    fun toggleMicMute() {
        isMicMuted = !isMicMuted
    }

    fun toggleSpeakerMute() {
        isSpeakerMuted = !isSpeakerMuted
        runCatching { audioTrack?.setVolume(if (isSpeakerMuted) 0f else 1f) }
    }

    fun sendText(text: String) {
        val clean = text.trim()
        val sid = sessionId
        val session = activeSession
        if (!isInCall || sid.isEmpty() || session == null || clean.isEmpty()) return
        scope.launch(Dispatchers.IO) {
            runCatching {
                session.requestJson(
                    path = "realtime/text",
                    method = "POST",
                    body = fields("sessionId" to sid, "text" to clean, "role" to "user"),
                    timeoutSec = 12L,
                )
            }
        }
    }

    fun endCall(preserveFailure: Boolean = false) {
        val prevSid = sessionId
        val prevSession = activeSession
        val stoppingGen = callGeneration
        callGeneration = stoppingGen + 1L
        audioRunning = false

        lifecycleJob?.cancel()
        lifecycleJob = null
        val oldCapture = captureJob
        captureJob = null
        oldCapture?.cancel()
        uploadJob?.cancel()
        uploadJob = null
        val oldPlayback = playbackJob
        playbackJob = null
        oldPlayback?.cancel()
        eventsJob?.cancel()
        eventsJob = null
        durationJob?.cancel()
        durationJob = null
        transcriptClearJob?.cancel()
        transcriptClearJob = null
        speakingDecayJob?.cancel()
        speakingDecayJob = null
        chunkChannel?.close()
        chunkChannel = null
        playbackChannel?.close()
        playbackChannel = null

        // Signal native blocking read/write calls to unblock immediately, then release strictly
        // after capture/playback coroutines finish on Dispatchers.IO under audioMutex.
        runCatching { audioRecord?.stop() }
        runCatching {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.stop()
        }
        jitterBuffer.reset()
        jitterBuffering = true
        stopNotifyScope.launch {
            withTimeoutOrNull(1_500L) {
                oldCapture?.join()
                oldPlayback?.join()
            }
            audioMutex.withLock {
                if (audioOwnerGen == stoppingGen || !audioRunning) {
                    releaseAudioResourcesLocked()
                }
            }
        }

        isInCall = false
        isAgentSpeaking = false
        sessionId = ""
        activeSession = null
        liveTranscriptText = ""
        durationSeconds = 0
        soundLevels = List(16) { 0.14f }
        if (!preserveFailure) callState = CallState.Idle

        if (prevSid.isNotEmpty() && prevSession != null) {
            stopNotifyScope.launch {
                withTimeoutOrNull(10_000L) {
                    runCatching {
                        prevSession.requestJson(
                            path = "realtime/stop",
                            method = "POST",
                            body = fields("sessionId" to prevSid),
                            timeoutSec = 8L,
                        )
                    }
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun releaseAudioResourcesLocked() {
        audioRunning = false
        audioOwnerGen = 0L
        runCatching { aec?.release() }
        aec = null
        runCatching { ns?.release() }
        ns = null
        val rec = audioRecord
        audioRecord = null
        if (rec != null) {
            runCatching { rec.stop() }
            runCatching { rec.release() }
        }
        val track = audioTrack
        audioTrack = null
        if (track != null) {
            runCatching { track.pause() }
            runCatching { track.flush() }
            runCatching { track.stop() }
            runCatching { track.release() }
        }
        val am = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (am != null) {
            prevModeReset(am)
        }
    }

    @Suppress("DEPRECATION")
    private fun prevModeReset(am: AudioManager) {
        prevSpeakerphoneOn?.let { runCatching { am.isSpeakerphoneOn = it } }
        prevAudioMode?.let { runCatching { am.mode = it } }
        prevSpeakerphoneOn = null
        prevAudioMode = null
    }

    fun dispose() {
        endCall()
        scope.cancel()
    }

    private fun pcmLevel(bytes: ByteArray, len: Int): Float {
        val samples = len / 2
        if (samples <= 0) return 0.10f
        var sumSq = 0.0
        var peak = 0f
        for (i in 0 until samples) {
            val lo = bytes[i * 2].toInt() and 0xFF
            val hi = bytes[i * 2 + 1].toInt()
            val norm = ((hi shl 8) or lo) / 32768f
            val a = abs(norm)
            if (a > peak) peak = a
            sumSq += (norm * norm).toDouble()
        }
        val rms = sqrt(sumSq / samples).toFloat()
        val combined = maxOf(rms * 1.4f, peak * 0.55f).coerceAtLeast(1e-5f)
        val db = 20f * log10(combined)
        return ((db + 54f) / 44f).coerceIn(0.10f, 1.0f)
    }
}

// ============================================================================
// Realtime Voice Button & Floating Transcript Overlay Card (Zero Magenta)
// ============================================================================

@Composable
fun ModexVoiceModeButton(
    isInCall: Boolean,
    isDictating: Boolean,
    enabled: Boolean,
    size: Dp = 40.dp,
    onTapRealtime: () -> Unit,
    onHoldDictation: () -> Unit,
) {
    val haptic = LocalHapticFeedback.current
    val latestEnabled by rememberUpdatedState(enabled)
    val latestTap by rememberUpdatedState(onTapRealtime)
    val latestHold by rememberUpdatedState(onHoldDictation)
    val latestInCall by rememberUpdatedState(isInCall)
    val latestDictating by rememberUpdatedState(isDictating)

    val bg by
        animateColorAsState(
            targetValue =
                when {
                    isInCall || isDictating -> paint.red
                    !enabled -> paint.soft
                    else -> paint.accent.copy(alpha = if (paint.dark) 0.22f else 0.14f)
                },
            label = "voice_btn_bg",
        )
    val iconColor =
        when {
            isInCall || isDictating -> Color.White
            !enabled -> paint.muted
            else -> paint.accent
        }

    Box(
        Modifier.size(size)
            .clip(CircleShape)
            .background(bg)
            .border(
                0.8.dp,
                if (isInCall || isDictating) paint.red else paint.accent.copy(0.28f),
                CircleShape,
            )
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    if (!latestEnabled) return@awaitEachGesture
                    down.consume()
                    if (latestInCall || latestDictating) {
                        val up = waitForUpOrCancellation()
                        if (up != null) {
                            up.consume()
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            latestTap()
                        }
                        return@awaitEachGesture
                    }
                    val up = withTimeoutOrNull(350L) { waitForUpOrCancellation() }
                    if (up != null) {
                        up.consume()
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        latestTap()
                    } else {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        latestHold()
                        waitForUpOrCancellation()
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Glyph(
            when {
                isInCall -> RI.CallEnd
                isDictating -> RI.Stop
                else -> RI.GraphicEq
            },
            iconColor,
            21,
            when {
                isInCall -> "结束实时语音".loc
                isDictating -> "停止听写".loc
                else -> "实时语音对话".loc
            },
        )
    }
}

@Composable
fun ModexRealtimeVoiceCard(
    manager: ModexRealtimeVoiceManager,
    modifier: Modifier = Modifier,
) {
    val state = manager.callState
    if (!manager.isInCall && state !is ModexRealtimeVoiceManager.CallState.Failed) return

    val cardShape = RoundedCornerShape(20.dp)
    if (state is ModexRealtimeVoiceManager.CallState.Failed) {
        Row(
            modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 6.dp)
                .clip(cardShape)
                .background(paint.red.copy(alpha = 0.10f))
                .border(0.8.dp, paint.red.copy(alpha = 0.35f), cardShape)
                .padding(horizontal = 13.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Glyph(RI.ErrorOutline, paint.red, 18)
            Label(state.message, 13, paint.ink, modifier = Modifier.weight(1f), lines = 3)
            IconButton(onClick = { manager.dismissFailure() }, modifier = Modifier.size(28.dp)) {
                Glyph(RI.Close, paint.sub, 16, "关闭".loc)
            }
        }
        return
    }

    val mm = manager.durationSeconds / 60
    val ss = manager.durationSeconds % 60
    val statusText =
        when {
            state is ModexRealtimeVoiceManager.CallState.Connecting -> "正在连接实时语音…".loc
            manager.isAgentSpeaking -> "Codex 正在回复".loc
            manager.isMicMuted -> "麦克风已静音".loc
            else -> "实时语音聆听中".loc
        }
    val waveColor = if (manager.isAgentSpeaking) paint.teal else paint.accent

    Column(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .shadow(8.dp, cardShape, ambientColor = Color.Black.copy(0.20f))
            .clip(cardShape)
            .background(paint.card)
            .border(0.9.dp, waveColor.copy(0.38f), cardShape)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (state is ModexRealtimeVoiceManager.CallState.Connecting) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = paint.accent)
            } else {
                Box(Modifier.size(8.dp).clip(CircleShape).background(waveColor))
            }
            Label(statusText, 13, paint.ink, bold = true, modifier = Modifier.weight(1f))
            Label("%02d:%02d".format(mm, ss), 12, paint.sub, mono = true)
        }

        // Animated 16-bar audio waveform
        Row(
            Modifier.fillMaxWidth().height(26.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
        ) {
            manager.soundLevels.forEach { lvl ->
                Box(
                    Modifier.width(3.dp)
                        .height((5f + 21f * lvl).dp)
                        .clip(CircleShape)
                        .background(waveColor)
                )
            }
        }

        if (manager.liveTranscriptText.isNotBlank()) {
            val isUser = manager.liveTranscriptRole == ModexRealtimeVoiceManager.TranscriptRole.USER
            Row(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(paint.soft)
                    .padding(horizontal = 10.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Pill(
                    if (isUser) "你".loc else "Codex",
                    color = if (isUser) paint.accent else paint.teal,
                )
                Label(manager.liveTranscriptText, 13, paint.ink, modifier = Modifier.weight(1f), lines = 3)
            }
        }

        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceEvenly,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RoundButton(
                if (manager.isMicMuted) RI.MicOff else RI.Mic,
                if (manager.isMicMuted) "取消静音".loc else "静音麦克风".loc,
                if (manager.isMicMuted) paint.orange else paint.ink,
                40,
            ) {
                manager.toggleMicMute()
            }
            Box(
                Modifier.height(40.dp)
                    .clip(CircleShape)
                    .background(paint.red)
                    .clickable { manager.endCall() }
                    .padding(horizontal = 20.dp),
                contentAlignment = Alignment.Center,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Glyph(RI.CallEnd, Color.White, 18)
                    Label("挂断".loc, 14, Color.White, bold = true)
                }
            }
            RoundButton(
                if (manager.isSpeakerMuted) Icons.AutoMirrored.Rounded.VolumeOff
                else Icons.AutoMirrored.Rounded.VolumeUp,
                if (manager.isSpeakerMuted) "开启声音".loc else "静音扬声器".loc,
                if (manager.isSpeakerMuted) paint.orange else paint.ink,
                40,
            ) {
                manager.toggleSpeakerMute()
            }
        }
    }
}
