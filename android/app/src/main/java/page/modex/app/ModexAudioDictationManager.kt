package page.modex.app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.SystemClock
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.sqrt
import kotlinx.coroutines.*
import kotlinx.serialization.json.Json

// ============================================================================
// Pure-Kotlin Dictation Punctuation & Transcript Assembler (JVM Unit-Testable)
// ============================================================================

object DictationPunctuation {
    private val strippableTrailingChars =
        setOf('。', '，', '、', '；', '：', '？', '！', '.', ',', ';', ':', '?', '!')

    private val existingBoundaryOrPrefixChars =
        setOf(
            '。', '，', '、', '；', '：', '？', '！',
            '.', ',', ';', ':', '?', '!',
            '…', '—', '–', '-', '~', '～',
            '(', '（', '[', '【', '{', '“', '‘', '「', '『', '《', '<',
            '/', '\\', '@', '#', '>', '|',
        )

    private val leadingSeparatorChars =
        setOf('。', '，', '、', '；', '：', '？', '！', '.', ',', ';', ':', '?', '!', '…')

    private val asciiPunctuationChars = setOf('.', ',', ';', ':', '?', '!')

    private val openingOrPrefixTokens =
        setOf('(', '（', '[', '【', '{', '“', '‘', '「', '『', '《', '<', '/', '\\', '@', '#', '>', '|')

    data class StripResult(val body: String, val stripped: String)

    fun stripTrailingPunctuation(text: String): StripResult {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return StripResult("", "")
        if (trimmed.endsWith("..")) return StripResult(trimmed, "")
        var idx = trimmed.length
        while (idx > 0) {
            val ch = trimmed[idx - 1]
            if (ch !in strippableTrailingChars) break
            if (ch == '.' && idx >= 2 && trimmed[idx - 2] == '.') break
            idx--
        }
        if (idx == trimmed.length) return StripResult(trimmed, "")
        val rawBody = trimmed.substring(0, idx).trim()
        val stripped = trimmed.substring(idx)
        return StripResult(rawBody, stripped)
    }

    fun joinSegments(
        base: String,
        append: String,
        restoredBasePunctuation: String = "",
    ): String {
        val trimmedAppend = append.trim()
        val trimmedBase = base.trim()
        if (trimmedBase.isEmpty()) return trimmedAppend
        if (trimmedAppend.isEmpty()) return trimmedBase

        if (
            base.endsWith(" ") ||
                base.endsWith("\t") ||
                base.endsWith("\n") ||
                append.startsWith(" ") ||
                append.startsWith("\n")
        ) {
            return base + append
        }

        if (isBareSlashCommand(trimmedBase)) {
            return "$trimmedBase $trimmedAppend"
        }

        val lastB = trimmedBase.last()
        val firstA = trimmedAppend.first()

        if (firstA in leadingSeparatorChars) {
            return "$trimmedBase$trimmedAppend"
        }

        if (lastB in existingBoundaryOrPrefixChars) {
            if (lastB in asciiPunctuationChars && !isCJK(firstA)) {
                return "$trimmedBase $trimmedAppend"
            }
            if (isCJK(lastB) || isCJK(firstA) || lastB in openingOrPrefixTokens) {
                return "$trimmedBase$trimmedAppend"
            }
            return "$trimmedBase $trimmedAppend"
        }

        val restored = restoredBasePunctuation.trim()
        if (restored.isNotEmpty()) {
            val needsSpace = restored.last() in asciiPunctuationChars && !isCJK(firstA)
            return if (needsSpace) "$trimmedBase$restored $trimmedAppend"
            else "$trimmedBase$restored$trimmedAppend"
        }

        return if (containsCJK(trimmedBase) || containsCJK(trimmedAppend)) {
            "$trimmedBase。$trimmedAppend"
        } else {
            "$trimmedBase. $trimmedAppend"
        }
    }

    private fun isBareSlashCommand(text: String): Boolean {
        if (!text.startsWith("/") || text.length <= 1) return false
        for (i in 1 until text.length) {
            val ch = text[i]
            if (ch.isWhitespace()) return false
            val asciiOk =
                ch.code < 128 &&
                    (ch.isLetterOrDigit() || ch == '.' || ch == '_' || ch == '-' || ch == ':')
            if (!asciiOk) return false
        }
        return true
    }

    fun containsCJK(text: String): Boolean = text.any(::isCJK)

    fun isCJK(c: Char): Boolean {
        val v = c.code
        return (v in 0x4E00..0x9FFF) ||
            (v in 0x3400..0x4DBF) ||
            (v in 0x3000..0x303F) ||
            (v in 0x3040..0x309F) ||
            (v in 0x30A0..0x30FF) ||
            (v in 0xFF00..0xFFEF)
    }
}

class DictationTranscriptAssembler {
    var initialRawText: String = ""
        private set
    var recognizedNewSpeech: Boolean = false
        private set

    private var committedRawText: String = ""
    private var pendingRestoredBasePunctuation: String = ""
    private var lastStrippedDisplayText: String = ""
    private var lastStrippedPunctuation: String = ""

    fun beginSession(initialText: String) {
        initialRawText = initialText
        recognizedNewSpeech = false
        val trimmed = initialText.trim()
        if (trimmed.isEmpty()) {
            committedRawText = ""
            pendingRestoredBasePunctuation = ""
        } else if (initialText == lastStrippedDisplayText && lastStrippedPunctuation.isNotEmpty()) {
            committedRawText = initialText
            pendingRestoredBasePunctuation = lastStrippedPunctuation
        } else {
            committedRawText = initialText
            pendingRestoredBasePunctuation = ""
        }
    }

    fun applyFinal(text: String, keepTrailingPunctuation: Boolean): String? {
        val clean = text.trim()
        if (clean.isEmpty()) return null
        if (
            !keepTrailingPunctuation &&
                committedRawText.trim().isEmpty() &&
                DictationPunctuation.stripTrailingPunctuation(clean).body.isEmpty()
        ) {
            return null
        }
        recognizedNewSpeech = true
        committedRawText =
            DictationPunctuation.joinSegments(
                base = committedRawText,
                append = clean,
                restoredBasePunctuation = pendingRestoredBasePunctuation,
            )
        pendingRestoredBasePunctuation = ""
        return if (keepTrailingPunctuation) {
            lastStrippedDisplayText = ""
            lastStrippedPunctuation = ""
            committedRawText
        } else {
            val stripped = DictationPunctuation.stripTrailingPunctuation(committedRawText)
            lastStrippedDisplayText = stripped.body
            lastStrippedPunctuation = stripped.stripped
            stripped.body
        }
    }

    fun cancelSession(): String {
        recognizedNewSpeech = false
        committedRawText = if (initialRawText.trim().isEmpty()) "" else initialRawText
        pendingRestoredBasePunctuation = ""
        return initialRawText
    }
}

data class DictationFlushResult(
    val text: String,
    val recognizedNewSpeech: Boolean,
    val failed: Boolean,
    val completedCleanly: Boolean,
    val userEditedManually: Boolean,
) {
    /** Strict auto-send guard: never auto-send on error, cancel, silence, empty text, or manual edit. */
    val canAutoSend: Boolean
        get() =
            !failed &&
                completedCleanly &&
                !userEditedManually &&
                recognizedNewSpeech &&
                text.trim().isNotEmpty()
}

enum class DictationTriggerSource {
    NONE,
    INLINE_MIC,
    WECHAT_HOLD,
    VOICE_HOLD,
}

enum class DictationState {
    IDLE,
    RECORDING,
    TRANSCRIBING,
}

// ============================================================================
// Android 16kHz Mono PCM16 Dictation Manager -> POST /v1/audio/dictate
// ============================================================================

class ModexAudioDictationManager(context: Context) {
    private val appContext: Context = context.applicationContext ?: context

    companion object {
        private const val SAMPLE_RATE = 16000
        private const val MAX_PCM_BYTES = 9_500_000 // ~300s @ 16kHz mono PCM16
        private const val MIN_PCM_BYTES = 4_800 // 150ms minimum speech clip

        fun hasRecordPermission(context: Context): Boolean =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED

        internal fun normalizedMeterLevel(rms: Float, peak: Float): Float {
            val combined = maxOf(rms * 1.4f, peak * 0.55f).coerceAtLeast(1e-5f)
            val db = 20f * log10(combined)
            return ((db + 54f) / 44f).coerceIn(0.08f, 1.0f)
        }
    }

    var state by mutableStateOf(DictationState.IDLE)
        private set
    var triggerSource by mutableStateOf(DictationTriggerSource.NONE)
        private set
    var elapsedSeconds by mutableIntStateOf(0)
        private set
    var soundLevels by mutableStateOf(List(16) { 0.12f })
        private set
    var errorMessage by mutableStateOf<String?>(null)

    val isRecording: Boolean
        get() = state == DictationState.RECORDING
    val isTranscribing: Boolean
        get() = state == DictationState.TRANSCRIBING
    val isActive: Boolean
        get() = state != DictationState.IDLE

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val assembler = DictationTranscriptAssembler()
    private val pcmLock = Any()
    private var pcmBuffer = ByteArrayOutputStream()

    @Volatile private var recordingActive = false
    @Volatile private var userEditedManually = false
    private var captureJob: Job? = null
    private var timerJob: Job? = null
    private var transcribeJob: Job? = null
    private var audioRecord: AudioRecord? = null

    fun markManualEdit() {
        if (isActive) userEditedManually = true
    }

    fun dismissError() {
        errorMessage = null
    }

    @SuppressLint("MissingPermission")
    fun start(
        initialDraft: String,
        source: DictationTriggerSource,
    ): Boolean {
        if (!hasRecordPermission(appContext)) {
            errorMessage = "麦克风权限未开启，请在系统设置中允许 Modex 访问麦克风。".loc
            return false
        }
        if (state != DictationState.IDLE) return false

        errorMessage = null
        userEditedManually = false
        assembler.beginSession(initialDraft)
        synchronized(pcmLock) { pcmBuffer = ByteArrayOutputStream(32_000) }
        elapsedSeconds = 0
        soundLevels = List(16) { 0.12f }
        triggerSource = source
        state = DictationState.RECORDING
        recordingActive = true

        val minBuf =
            AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
        if (minBuf <= 0) {
            failStart("当前设备不支持 16kHz 音频采集。".loc)
            return false
        }
        val bufBytes = maxOf(minBuf * 2, 4096)
        val record =
            createAudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, bufBytes)
                ?: createAudioRecord(MediaRecorder.AudioSource.MIC, bufBytes)
        if (record == null) {
            failStart("无法初始化麦克风，请检查是否被其他应用占用。".loc)
            return false
        }
        audioRecord = record
        try {
            record.startRecording()
        } catch (_: Exception) {
            releaseAudioRecord()
            failStart("麦克风启动失败，请稍后重试。".loc)
            return false
        }

        val startedMs = SystemClock.elapsedRealtime()
        timerJob?.cancel()
        timerJob =
            scope.launch {
                while (isActive && recordingActive) {
                    elapsedSeconds = ((SystemClock.elapsedRealtime() - startedMs) / 1000L).toInt()
                    delay(250)
                }
            }

        captureJob?.cancel()
        captureJob =
            scope.launch(Dispatchers.IO) {
                val chunk = ByteArray(2048)
                var lastMeterMs = 0L
                try {
                    while (isActive && recordingActive) {
                        val read =
                            try {
                                record.read(chunk, 0, chunk.size)
                            } catch (_: Exception) {
                                break
                            }
                        if (read <= 0) continue

                        synchronized(pcmLock) {
                            val remaining = MAX_PCM_BYTES - pcmBuffer.size()
                            if (remaining > 0) {
                                pcmBuffer.write(chunk, 0, minOf(read, remaining))
                            }
                        }

                        val nowMs = SystemClock.elapsedRealtime()
                        if (nowMs - lastMeterMs >= 55L) { // ~18Hz metering
                            lastMeterMs = nowMs
                            val samples = read / 2
                            if (samples > 0) {
                                var sumSq = 0.0
                                var peak = 0f
                                for (i in 0 until samples) {
                                    val lo = chunk[i * 2].toInt() and 0xFF
                                    val hi = chunk[i * 2 + 1].toInt()
                                    val s16 = (hi shl 8) or lo
                                    val norm = s16 / 32768f
                                    val a = abs(norm)
                                    if (a > peak) peak = a
                                    sumSq += (norm * norm).toDouble()
                                }
                                val rms = sqrt(sumSq / samples).toFloat()
                                val level = normalizedMeterLevel(rms, peak)
                                withContext(Dispatchers.Main.immediate) {
                                    if (recordingActive) {
                                        soundLevels = soundLevels.drop(1) + level
                                    }
                                }
                            }
                        }
                    }
                } finally {
                    // Release strictly after record.read() has exited on Dispatchers.IO.
                    runCatching { record.stop() }
                    runCatching { record.release() }
                    if (audioRecord === record) {
                        audioRecord = null
                    }
                }
            }
        return true
    }

    @SuppressLint("MissingPermission")
    private fun createAudioRecord(source: Int, bufBytes: Int): AudioRecord? =
        runCatching {
                val rec =
                    AudioRecord(
                        source,
                        SAMPLE_RATE,
                        AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        bufBytes,
                    )
                if (rec.state == AudioRecord.STATE_INITIALIZED) rec
                else {
                    runCatching { rec.release() }
                    null
                }
            }
            .getOrNull()

    private fun failStart(msg: String) {
        recordingActive = false
        state = DictationState.IDLE
        triggerSource = DictationTriggerSource.NONE
        errorMessage = msg
    }

    private fun stopRecorderAndDrain(): ByteArray {
        recordingActive = false
        timerJob?.cancel()
        timerJob = null
        val job = captureJob
        captureJob = null
        job?.cancel()
        val rec = audioRecord
        audioRecord = null
        if (rec != null) {
            // Stop unblocks record.read(); release() happens in captureJob's finally on IO.
            runCatching { rec.stop() }
            if (job == null) {
                runCatching { rec.release() }
            }
        }
        return synchronized(pcmLock) {
            val bytes = pcmBuffer.toByteArray()
            pcmBuffer = ByteArrayOutputStream()
            bytes
        }
    }

    private fun releaseAudioRecord() {
        val rec = audioRecord
        audioRecord = null
        if (rec != null) {
            runCatching { rec.stop() }
            runCatching { rec.release() }
        }
    }

    fun cancel(): String {
        transcribeJob?.cancel()
        transcribeJob = null
        stopRecorderAndDrain()
        state = DictationState.IDLE
        triggerSource = DictationTriggerSource.NONE
        elapsedSeconds = 0
        soundLevels = List(16) { 0.12f }
        return assembler.cancelSession()
    }

    fun stopAndTranscribe(
        session: Session,
        onFinished: (DictationFlushResult) -> Unit,
    ) {
        if (state != DictationState.RECORDING) {
            onFinished(
                DictationFlushResult(
                    text = assembler.initialRawText,
                    recognizedNewSpeech = false,
                    failed = false,
                    completedCleanly = false,
                    userEditedManually = userEditedManually,
                )
            )
            return
        }
        val pcmBytes = stopRecorderAndDrain()
        if (pcmBytes.size < MIN_PCM_BYTES) {
            state = DictationState.IDLE
            triggerSource = DictationTriggerSource.NONE
            errorMessage = "说话时间太短".loc
            onFinished(
                DictationFlushResult(
                    text = assembler.initialRawText,
                    recognizedNewSpeech = false,
                    failed = true,
                    completedCleanly = false,
                    userEditedManually = userEditedManually,
                )
            )
            return
        }

        state = DictationState.TRANSCRIBING
        val keepPunctuation = session.prefs.voiceTrailingPunctuation
        transcribeJob?.cancel()
        transcribeJob =
            scope.launch {
                val result =
                    try {
                        val raw =
                            session.requestRaw(
                                path = "audio/dictate",
                                method = "POST",
                                body = pcmBytes,
                                contentType = "audio/pcm;rate=16000",
                                timeoutSec = 45L,
                            )
                        val obj =
                            runCatching { Json.parseToJsonElement(raw.decodeToString()).obj() }
                                .getOrDefault(Empty)
                        val silent = obj.flag("silent")
                        val recognized = obj.str("text").trim()
                        if (silent || recognized.isEmpty()) {
                            errorMessage = "未识别到有效语音".loc
                            DictationFlushResult(
                                text = assembler.initialRawText,
                                recognizedNewSpeech = false,
                                failed = false,
                                completedCleanly = true,
                                userEditedManually = userEditedManually,
                            )
                        } else {
                            val combined =
                                assembler.applyFinal(recognized, keepPunctuation)
                                    ?: assembler.initialRawText
                            DictationFlushResult(
                                text = combined,
                                recognizedNewSpeech = assembler.recognizedNewSpeech,
                                failed = false,
                                completedCleanly = true,
                                userEditedManually = userEditedManually,
                            )
                        }
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (e: Exception) {
                        errorMessage = e.notice().loc
                        DictationFlushResult(
                            text = assembler.initialRawText,
                            recognizedNewSpeech = false,
                            failed = true,
                            completedCleanly = false,
                            userEditedManually = userEditedManually,
                        )
                    } finally {
                        state = DictationState.IDLE
                        triggerSource = DictationTriggerSource.NONE
                        elapsedSeconds = 0
                        soundLevels = List(16) { 0.12f }
                    }
                onFinished(result)
            }
    }

    fun dispose() {
        cancel()
        scope.cancel()
    }
}

// ============================================================================
// Dictation UI Components (Zero Magenta)
// ============================================================================

@Composable
fun ModexDictationActiveBar(
    manager: ModexAudioDictationManager,
    onCancel: () -> Unit,
    onDone: () -> Unit,
) {
    val recording = manager.isRecording
    val mm = manager.elapsedSeconds / 60
    val ss = manager.elapsedSeconds % 60
    val timer = "%02d:%02d".format(mm, ss)

    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(paint.accent.copy(alpha = if (paint.dark) 0.16f else 0.10f))
            .border(0.8.dp, paint.accent.copy(alpha = 0.30f), RoundedCornerShape(16.dp))
            .padding(horizontal = 12.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (recording) {
            Box(Modifier.size(8.dp).clip(CircleShape).background(paint.red))
        } else {
            CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = paint.accent)
        }
        Label(
            if (recording) "正在听写".loc else "正在识别…".loc,
            13,
            paint.ink,
            bold = true,
        )
        if (recording) {
            Row(
                Modifier.weight(1f).height(20.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.5.dp, Alignment.CenterHorizontally),
            ) {
                manager.soundLevels.forEach { lvl ->
                    Box(
                        Modifier.width(2.5.dp)
                            .height((4f + 16f * lvl).dp)
                            .clip(CircleShape)
                            .background(paint.accent)
                    )
                }
            }
            Label(timer, 12, paint.sub, mono = true)
        } else {
            Spacer(Modifier.weight(1f))
        }
        Pill("取消".loc, color = paint.sub, click = onCancel)
        if (recording) {
            Pill("完成".loc, selected = true, click = onDone)
        }
    }
}

@Composable
fun InlineMicDictationButton(
    isRecording: Boolean,
    isTranscribing: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val bg by
        animateColorAsState(
            targetValue =
                when {
                    isRecording -> paint.red.copy(0.16f)
                    isTranscribing -> paint.accent.copy(0.14f)
                    else -> Color.Transparent
                },
            label = "inline_mic_bg",
        )
    Box(
        Modifier.size(34.dp)
            .clip(CircleShape)
            .background(bg)
            .clickable(enabled = enabled && !isTranscribing, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        when {
            isTranscribing ->
                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = paint.accent)
            isRecording -> Glyph(RI.StopCircle, paint.red, 20, "停止听写".loc)
            else -> Glyph(RI.MicNone, if (enabled) paint.sub else paint.muted.copy(0.45f), 20, "语音输入".loc)
        }
    }
}

@Composable
fun WeChatVoiceToggleButton(
    voiceModeActive: Boolean,
    enabled: Boolean,
    onToggle: () -> Unit,
) {
    Box(
        Modifier.size(34.dp)
            .clip(CircleShape)
            .background(if (voiceModeActive) paint.accent.copy(0.14f) else paint.soft)
            .border(
                0.7.dp,
                if (voiceModeActive) paint.accent.copy(0.35f) else paint.line,
                CircleShape,
            )
            .clickable(enabled = enabled, onClick = onToggle),
        contentAlignment = Alignment.Center,
    ) {
        Glyph(
            if (voiceModeActive) RI.Keyboard else RI.GraphicEq,
            if (!enabled) paint.muted else if (voiceModeActive) paint.accent else paint.ink,
            18,
            if (voiceModeActive) "切回键盘输入".loc else "按住说话模式".loc,
        )
    }
}

@Composable
fun WeChatHoldToTalkBar(
    manager: ModexAudioDictationManager,
    enabled: Boolean,
    autoSendOnRelease: Boolean,
    onStart: () -> Boolean,
    onReleaseFinish: () -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current
    val cancelThresholdPx = with(density) { 44.dp.toPx() }
    var pressing by remember { mutableStateOf(false) }
    var cancelZone by remember { mutableStateOf(false) }

    val latestEnabled by rememberUpdatedState(enabled)
    val latestOnStart by rememberUpdatedState(onStart)
    val latestOnFinish by rememberUpdatedState(onReleaseFinish)
    val latestOnCancel by rememberUpdatedState(onCancel)

    val bgColor =
        when {
            manager.isTranscribing -> paint.accent.copy(0.14f)
            pressing && cancelZone -> paint.red.copy(0.18f)
            pressing -> paint.accent.copy(0.18f)
            else -> paint.soft
        }
    val borderColor =
        when {
            pressing && cancelZone -> paint.red.copy(0.55f)
            pressing -> paint.accent.copy(0.55f)
            else -> paint.line
        }
    val textColor =
        when {
            !enabled -> paint.muted
            pressing && cancelZone -> paint.red
            pressing -> paint.accent
            else -> paint.ink
        }

    Box(
        modifier
            .height(44.dp)
            .clip(RoundedCornerShape(22.dp))
            .background(bgColor)
            .border(0.9.dp, borderColor, RoundedCornerShape(22.dp))
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    if (!latestEnabled || manager.isTranscribing) return@awaitEachGesture
                    down.consume()
                    val started = latestOnStart()
                    if (!started) return@awaitEachGesture
                    pressing = true
                    cancelZone = false
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    var inCancel = false
                    try {
                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            val dy = change.position.y - down.position.y
                            val nowCancel = dy <= -cancelThresholdPx
                            if (nowCancel != inCancel) {
                                inCancel = nowCancel
                                cancelZone = nowCancel
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            }
                            if (!change.pressed) {
                                change.consume()
                                break
                            }
                        }
                    } finally {
                        pressing = false
                        cancelZone = false
                    }
                    if (inCancel) latestOnCancel() else latestOnFinish()
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            if (manager.isTranscribing) {
                CircularProgressIndicator(Modifier.size(15.dp), strokeWidth = 2.dp, color = paint.accent)
                Label("正在识别语音…".loc, 14, paint.accent, bold = true)
            } else if (pressing && cancelZone) {
                Glyph(RI.Close, paint.red, 18)
                Label("松开手指取消".loc, 14, paint.red, bold = true)
            } else if (pressing) {
                Glyph(RI.Mic, paint.accent, 18)
                Label(
                    if (autoSendOnRelease) "松开发送 · 上滑取消".loc else "松开识别 · 上滑取消".loc,
                    14,
                    paint.accent,
                    bold = true,
                )
            } else {
                Glyph(RI.MicNone, textColor, 18)
                Label("按住 说话".loc, 15, textColor, bold = true)
            }
        }
    }
}
