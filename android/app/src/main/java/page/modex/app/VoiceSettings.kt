package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.net.URI
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull

// --- Voice STT & Realtime Voice Wire Models ---

data class ModexVoiceSTTPreset(
    val id: String,
    val label: String,
    val baseUrl: String,
    val defaultModel: String,
) {
    companion object {
        val BUILT_IN_DEFAULTS =
            listOf(
                ModexVoiceSTTPreset(
                    id = "local-sensevoice",
                    label = "Local SenseVoice",
                    baseUrl = "http://127.0.0.1:8000/v1",
                    defaultModel = "FunAudioLLM/SenseVoiceSmall",
                ),
                ModexVoiceSTTPreset(
                    id = "whisper-cpp",
                    label = "whisper.cpp",
                    baseUrl = "http://127.0.0.1:8080/v1",
                    defaultModel = "whisper-1",
                ),
                ModexVoiceSTTPreset(
                    id = "siliconflow-stt",
                    label = "SiliconFlow",
                    baseUrl = "https://api.siliconflow.cn/v1",
                    defaultModel = "FunAudioLLM/SenseVoiceSmall",
                ),
                ModexVoiceSTTPreset(
                    id = "groq-stt",
                    label = "Groq",
                    baseUrl = "https://api.groq.com/openai/v1",
                    defaultModel = "whisper-large-v3-turbo",
                ),
                ModexVoiceSTTPreset(
                    id = "openai-stt",
                    label = "OpenAI",
                    baseUrl = "https://api.openai.com/v1",
                    defaultModel = "gpt-4o-mini-transcribe",
                ),
            )

        fun fromObj(obj: Obj): ModexVoiceSTTPreset? {
            val label = obj.str("label").trim()
            val baseUrl = obj.str("baseUrl").ifBlank { obj.str("base_url") }.trim()
            val model = obj.str("defaultModel").ifBlank { obj.str("default_model") }.trim()
            if (label.isEmpty() || baseUrl.isEmpty()) return null
            val id = obj.str("id").ifBlank { label.lowercase().replace(" ", "-") }
            return ModexVoiceSTTPreset(id, label, baseUrl, model)
        }
    }
}

data class ModexVoiceSettingsState(
    val configured: Boolean = false,
    val ready: Boolean = false,
    val baseUrl: String = "",
    val model: String = "",
    val language: String = "",
    val prompt: String = "",
    val trailingPunctuation: Boolean = false,
    val hasApiKey: Boolean = false,
    val maskedApiKey: String = "",
    val displayName: String = "",
    val presets: List<ModexVoiceSTTPreset> = ModexVoiceSTTPreset.BUILT_IN_DEFAULTS,
    val realtimeSupported: Boolean = false,
    val testOk: Boolean? = null,
    val testMessage: String? = null,
    val testLatencyMs: Int? = null,
) {
    companion object {
        val EMPTY = ModexVoiceSettingsState()

        private fun Obj.boolNullable(vararg keys: String): Boolean? {
            for (k in keys) {
                val prim = this[k] as? JsonPrimitive ?: continue
                prim.booleanOrNull?.let { return it }
            }
            return null
        }

        private fun Obj.firstStr(vararg keys: String): String {
            for (k in keys) {
                val v = str(k)
                if (v.isNotEmpty()) return v
            }
            return ""
        }

        fun fromObj(obj: Obj): ModexVoiceSettingsState {
            val rawPunctElem = obj["trailingPunctuation"] ?: obj["trailing_punctuation"]
            val trailingPunct =
                when (val prim = rawPunctElem as? JsonPrimitive) {
                    null -> false
                    else ->
                        prim.booleanOrNull
                            ?: prim.contentOrNull?.trim()?.equals("keep", ignoreCase = true)
                            ?: false
                }
            val parsedPresets =
                obj["presets"].rows().mapNotNull { ModexVoiceSTTPreset.fromObj(it) }
            val testOk = obj.boolNullable("testOk", "testSucceeded", "test_ok")
            val testMsg =
                obj.firstStr("testMessage", "testError", "test_message").ifBlank { null }
            val latency =
                (obj.int("testLatencyMs") ?: obj.int("latencyMs") ?: obj.int("latency_ms"))?.toInt()
            return ModexVoiceSettingsState(
                configured = obj.flag("configured"),
                ready = obj.flag("ready"),
                baseUrl = obj.firstStr("baseUrl", "base_url"),
                model = obj.str("model"),
                language = obj.str("language"),
                prompt = obj.str("prompt"),
                trailingPunctuation = trailingPunct,
                hasApiKey = obj.flag("hasApiKey") || obj.flag("has_api_key"),
                maskedApiKey = obj.firstStr("maskedApiKey", "masked_api_key"),
                displayName = obj.firstStr("displayName", "display_name"),
                presets = parsedPresets.ifEmpty { ModexVoiceSTTPreset.BUILT_IN_DEFAULTS },
                realtimeSupported =
                    obj.flag("realtimeSupported") || obj.flag("realtime_supported"),
                testOk = testOk,
                testMessage = testMsg,
                testLatencyMs = latency,
            )
        }
    }
}

data class ModexRealtimeVoiceOption(
    val id: String,
    val name: String,
    val accent: String? = null,
    val subtitle: String? = null,
) {
    val displayLabel: String
        get() {
            val base = name.trim().ifEmpty { id }
            val cleanAccent = accent?.trim().orEmpty()
            return if (cleanAccent.isNotEmpty()) "$base ($cleanAccent)" else base
        }
}

// --- Store (/v1/voice/settings & /v1/realtime/voice*) ---

object ModexVoiceSettingsStore {
    var state by mutableStateOf(ModexVoiceSettingsState.EMPTY)
        private set

    var isSupported by mutableStateOf(true)
        private set

    var isLoading by mutableStateOf(false)
        private set

    var isSaving by mutableStateOf(false)
        private set

    var isTesting by mutableStateOf(false)
        private set

    var syncError by mutableStateOf<String?>(null)
        private set

    var lastTestSucceeded by mutableStateOf<Boolean?>(null)
        private set

    var lastTestMessage by mutableStateOf<String?>(null)
        private set

    // Codex Realtime voice picker state
    var realtimeVoicesSupported by mutableStateOf<Boolean?>(null)
        private set

    var realtimeVoices by mutableStateOf<List<ModexRealtimeVoiceOption>>(emptyList())
        private set

    var currentRealtimeVoice by mutableStateOf("")
        private set

    var isLoadingRealtimeVoices by mutableStateOf(false)
        private set

    var isSavingRealtimeVoice by mutableStateOf(false)
        private set

    var realtimeVoiceNotice by mutableStateOf<String?>(null)
        private set

    var realtimeVoiceNoticeIsError by mutableStateOf(false)
        private set

    private var loadedDeviceId: String? = null

    fun summaryLabel(): String {
        if (!isSupported) return "需升级网关".loc
        if (state.ready) {
            val label = state.displayName.trim()
            if (label.isNotEmpty()) return label
            val model = state.model.trim()
            return if (model.isEmpty()) "已就绪".loc else model
        }
        return if (state.configured) "待补全配置".loc else "未配置".loc
    }

    fun clearTestFeedback() {
        lastTestSucceeded = null
        lastTestMessage = null
    }

    fun savedMaskedKey(draftBaseUrl: String): String? {
        if (!state.hasApiKey) return null
        val savedOrigin = normalizedOrigin(state.baseUrl)
        val draftOrigin = normalizedOrigin(draftBaseUrl)
        if (savedOrigin.isEmpty() || savedOrigin != draftOrigin) return null
        return state.maskedApiKey.trim().ifEmpty { "••••••••" }
    }

    fun isKeyOptionalEndpoint(rawUrl: String): Boolean {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return false
        val scheme = uri.scheme?.lowercase() ?: return false
        if (scheme != "http" && scheme != "https") return false
        val rawHost = uri.host?.trim()?.lowercase()?.removePrefix("[")?.removeSuffix("]") ?: return false
        if (rawHost.isEmpty()) return false
        if (
            rawHost == "localhost" ||
                rawHost == "127.0.0.1" ||
                rawHost == "::1" ||
                rawHost.endsWith(".local")
        ) {
            return true
        }
        // Explicitly reject cloud IMDS endpoints.
        if (rawHost == "169.254.169.254" || rawHost == "100.100.100.200") return false
        val octets = rawHost.split('.').mapNotNull { it.toIntOrNull()?.takeIf { v -> v in 0..255 } }
        if (octets.size != 4) return false
        return octets[0] == 10 ||
            (octets[0] == 172 && octets[1] in 16..31) ||
            (octets[0] == 192 && octets[1] == 168) ||
            (octets[0] == 100 && octets[1] in 64..127)
    }

    private fun normalizedOrigin(rawUrl: String): String {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return ""
        val scheme = uri.scheme?.lowercase() ?: return ""
        val host = uri.host?.lowercase() ?: return ""
        val defaultPort = if (scheme == "https") 443 else 80
        val port = if (uri.port > 0) uri.port else defaultPort
        return "$scheme://$host:$port"
    }

    suspend fun fetchVoiceSettings(session: Session) {
        if (loadedDeviceId != session.device.id) {
            state = ModexVoiceSettingsState.EMPTY
            isSupported = true
            syncError = null
            clearTestFeedback()
        }
        if (session.access.scope.isBlank()) return
        isLoading = true
        try {
            val obj = session.requestJson("voice/settings", method = "GET").obj()
            state = ModexVoiceSettingsState.fromObj(obj)
            isSupported = true
            syncError = null
            loadedDeviceId = session.device.id
            session.prefs.set("voiceTrailingPunctuation", state.trailingPunctuation)
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            if (e.fault == Fault.REJECTED || e.fault == Fault.DENIED) {
                isSupported = false
                syncError = null
                loadedDeviceId = session.device.id
            } else {
                syncError = e.notice().loc
            }
        } catch (e: Exception) {
            syncError = e.notice().loc
        } finally {
            isLoading = false
        }
    }

    suspend fun saveVoiceSettings(
        session: Session,
        baseUrl: String,
        model: String,
        language: String,
        prompt: String,
        trailingPunctuation: Boolean,
        newApiKey: String?,
        clearApiKey: Boolean = false,
        testConnection: Boolean,
    ): Boolean {
        if (testConnection) isTesting = true else isSaving = true
        syncError = null
        try {
            val pairs = mutableListOf<Pair<String, Any?>>(
                "baseUrl" to baseUrl.trim(),
                "model" to model.trim(),
                "language" to language.trim(),
                "prompt" to prompt.trim(),
                "trailingPunctuation" to if (trailingPunctuation) "keep" else "strip",
                "testConnection" to testConnection,
            )
            if (clearApiKey) {
                pairs.add("clearApiKey" to true)
                pairs.add("apiKey" to "")
            } else {
                val trimmedKey = newApiKey?.trim().orEmpty()
                if (trimmedKey.isNotEmpty()) {
                    pairs.add("apiKey" to trimmedKey)
                }
            }
            val obj =
                session
                    .requestJson(
                        path = "voice/settings",
                        method = "PUT",
                        body = fields(*pairs.toTypedArray()),
                        timeoutSec = if (testConnection) 28L else 15L,
                    )
                    .obj()
            val decoded = ModexVoiceSettingsState.fromObj(obj)
            state = decoded
            isSupported = true
            syncError = null
            loadedDeviceId = session.device.id
            session.prefs.set("voiceTrailingPunctuation", decoded.trailingPunctuation)

            if (testConnection) {
                val ok = decoded.testOk ?: decoded.ready
                lastTestSucceeded = ok
                val rawMsg = decoded.testMessage?.trim().orEmpty()
                lastTestMessage =
                    when {
                        rawMsg.isNotEmpty() -> rawMsg
                        ok && (decoded.testLatencyMs ?: 0) > 0 ->
                            "STT 连通性测试成功（耗时 %d ms）".loc(decoded.testLatencyMs ?: 0)
                        ok -> "STT 连通性测试成功，配置已保存".loc
                        else -> "配置已保存，但 STT 连通性测试未通过，请检查地址与 API Key".loc
                    }
            } else {
                lastTestSucceeded = true
                lastTestMessage = "语音识别配置已保存".loc
            }
            return true
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            val msg =
                when (e.fault) {
                    Fault.DENIED -> "请更新电脑上的 Modex 网关以修改语音识别引擎配置".loc
                    Fault.REJECTED ->
                        e.detail?.takeIf { it.isNotBlank() }
                            ?: if (testConnection) {
                                "保存或 STT 测试被网关拒绝，请检查 Base URL、模型 ID、API Key 及网络连通性".loc
                            } else {
                                "保存被网关拒绝，请检查 Base URL 格式是否有效".loc
                            }
                    else -> e.notice().loc
                }
            if (testConnection) {
                lastTestSucceeded = false
                lastTestMessage = msg
            } else {
                syncError = msg
            }
            return false
        } catch (e: Exception) {
            val msg = e.notice().loc
            if (testConnection) {
                lastTestSucceeded = false
                lastTestMessage = msg
            } else {
                syncError = msg
            }
            return false
        } finally {
            isSaving = false
            isTesting = false
        }
    }

    suspend fun updateTrailingPunctuation(session: Session, keep: Boolean) {
        val previous = state.trailingPunctuation
        state = state.copy(trailingPunctuation = keep)
        session.prefs.set("voiceTrailingPunctuation", keep)
        if (!isSupported || !session.snapshot.access.full) return
        try {
            val obj =
                session
                    .requestJson(
                        path = "voice/settings",
                        method = "PUT",
                        body = fields("trailingPunctuation" to if (keep) "keep" else "strip"),
                    )
                    .obj()
            if (obj.isNotEmpty()) {
                val decoded = ModexVoiceSettingsState.fromObj(obj)
                state = decoded
                session.prefs.set("voiceTrailingPunctuation", decoded.trailingPunctuation)
            }
            syncError = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            state = state.copy(trailingPunctuation = previous)
            session.prefs.set("voiceTrailingPunctuation", previous)
            syncError = e.notice().loc
        }
    }

    // --- Codex Realtime Voices (/v1/realtime/voices & /v1/realtime/voice) ---

    suspend fun fetchRealtimeVoices(session: Session) {
        isLoadingRealtimeVoices = true
        realtimeVoiceNotice = null
        realtimeVoiceNoticeIsError = false
        try {
            val obj = session.requestJson("realtime/voices", method = "GET").obj()
            val supported = if ("supported" in obj) obj.flag("supported") else true
            val current =
                listOf("voice", "currentVoice", "activeVoice", "current_voice")
                    .firstNotNullOfOrNull { k -> obj.str(k).trim().takeIf { it.isNotEmpty() } }
                    .orEmpty()
            val parsed = parseRealtimeVoicesList(obj).toMutableList()
            if (
                current.isNotEmpty() &&
                    parsed.none { it.id.equals(current, ignoreCase = true) }
            ) {
                parsed.add(0, ModexRealtimeVoiceOption(id = current, name = current))
            }
            realtimeVoicesSupported = supported && parsed.isNotEmpty()
            realtimeVoices = parsed
            currentRealtimeVoice = current
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            when (e.fault) {
                Fault.REJECTED -> {
                    realtimeVoicesSupported = false
                    realtimeVoices = emptyList()
                }
                Fault.DENIED -> {
                    realtimeVoicesSupported = false
                    realtimeVoiceNoticeIsError = true
                    realtimeVoiceNotice = "请更新电脑上的 Modex 网关以读取 Codex 实时语音音色".loc
                }
                else -> {
                    realtimeVoiceNoticeIsError = true
                    realtimeVoiceNotice = e.notice().loc
                }
            }
        } catch (e: Exception) {
            realtimeVoiceNoticeIsError = true
            realtimeVoiceNotice = e.notice().loc
        } finally {
            isLoadingRealtimeVoices = false
        }
    }

    suspend fun selectRealtimeVoice(session: Session, voiceId: String) {
        val previous = currentRealtimeVoice
        if (voiceId.equals(previous, ignoreCase = true)) return
        currentRealtimeVoice = voiceId
        isSavingRealtimeVoice = true
        realtimeVoiceNotice = null
        realtimeVoiceNoticeIsError = false
        try {
            val obj =
                session
                    .requestJson(
                        path = "realtime/voice",
                        method = "PUT",
                        body = fields("voice" to voiceId),
                    )
                    .obj()
            val confirmed = obj.str("voice").trim()
            if (confirmed.isNotEmpty()) currentRealtimeVoice = confirmed
            val display =
                realtimeVoices
                    .firstOrNull { it.id.equals(currentRealtimeVoice, ignoreCase = true) }
                    ?.displayLabel
                    ?: currentRealtimeVoice
            realtimeVoiceNoticeIsError = false
            realtimeVoiceNotice = "%s · 下次实时语音对话生效".loc(display)
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            currentRealtimeVoice = previous
            realtimeVoiceNoticeIsError = true
            realtimeVoiceNotice =
                when (e.fault) {
                    Fault.DENIED -> "请更新电脑上的 Modex 网关以修改实时语音音色".loc
                    Fault.REJECTED -> "当前电脑端网关或 Codex 暂不支持修改实时语音音色".loc
                    else -> e.notice().loc
                }
        } catch (e: Exception) {
            currentRealtimeVoice = previous
            realtimeVoiceNoticeIsError = true
            realtimeVoiceNotice = e.notice().loc
        } finally {
            isSavingRealtimeVoice = false
        }
    }

    private fun parseRealtimeVoicesList(obj: Obj): List<ModexRealtimeVoiceOption> {
        val array =
            (obj["voices"] as? JsonArray)
                ?: (obj["availableVoices"] as? JsonArray)
                ?: (obj["available_voices"] as? JsonArray)
                ?: return emptyList()
        return array.mapNotNull { elem ->
            when (elem) {
                is JsonObject -> {
                    val id =
                        elem.str("id")
                            .ifBlank { elem.str("voice") }
                            .ifBlank { elem.str("name") }
                            .trim()
                    if (id.isEmpty()) null
                    else {
                        val name = elem.str("name").ifBlank { elem.str("label") }.ifBlank { id }.trim()
                        ModexRealtimeVoiceOption(
                            id = id,
                            name = name,
                            accent = elem.str("accent").trim().ifBlank { null },
                            subtitle = elem.str("description").trim().ifBlank { null },
                        )
                    }
                }
                is JsonPrimitive -> {
                    val clean = elem.contentOrNull?.trim().orEmpty()
                    if (clean.isEmpty()) null else ModexRealtimeVoiceOption(id = clean, name = clean)
                }
                else -> null
            }
        }
    }
}

// --- Voice STT Engine Settings Sheet ---

@Composable
fun VoiceSettingsSheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val scope = rememberCoroutineScope()
    val store = ModexVoiceSettingsStore

    var draftBaseUrl by remember { mutableStateOf(store.state.baseUrl.trim()) }
    var draftModel by remember { mutableStateOf(store.state.model.trim()) }
    var draftLanguage by remember { mutableStateOf(store.state.language.trim()) }
    var draftPrompt by remember { mutableStateOf(store.state.prompt.trim()) }
    var draftApiKey by remember { mutableStateOf("") }
    var revealApiKey by remember { mutableStateOf(false) }

    fun syncDraftFromStore() {
        draftBaseUrl = store.state.baseUrl.trim()
        draftModel = store.state.model.trim()
        draftLanguage = store.state.language.trim()
        draftPrompt = store.state.prompt.trim()
    }

    LaunchedEffect(s.device.id) {
        store.fetchVoiceSettings(s)
        syncDraftFromStore()
    }

    DisposableEffect(Unit) {
        onDispose { store.clearTestFeedback() }
    }

    val isBusy = store.isSaving || store.isTesting
    val savedMasked = store.savedMaskedKey(draftBaseUrl)
    val keyOptional = store.isKeyOptionalEndpoint(draftBaseUrl)
    val apiKeyPlaceholder =
        when {
            savedMasked != null -> "已保存在本机网关，留空沿用原密钥".loc
            keyOptional -> "本机/局域网选填".loc
            else -> "sk-..."
        }
    val statusDotColor =
        when {
            !store.isSupported -> paint.orange
            store.state.ready -> paint.green
            store.state.configured -> paint.orange
            else -> paint.sub
        }

    fun saveConfig(testAfterSave: Boolean) {
        scope.launch {
            val ok =
                store.saveVoiceSettings(
                    session = s,
                    baseUrl = draftBaseUrl,
                    model = draftModel,
                    language = draftLanguage,
                    prompt = draftPrompt,
                    trailingPunctuation = store.state.trailingPunctuation,
                    newApiKey = draftApiKey.trim().takeIf { it.isNotEmpty() },
                    clearApiKey = false,
                    testConnection = testAfterSave,
                )
            if (ok) {
                draftApiKey = ""
                syncDraftFromStore()
            }
        }
    }

    fun clearSavedApiKey() {
        scope.launch {
            val ok =
                store.saveVoiceSettings(
                    session = s,
                    baseUrl = draftBaseUrl,
                    model = draftModel,
                    language = draftLanguage,
                    prompt = draftPrompt,
                    trailingPunctuation = store.state.trailingPunctuation,
                    newApiKey = null,
                    clearApiKey = true,
                    testConnection = false,
                )
            if (ok) draftApiKey = ""
        }
    }

    Sheet("语音识别引擎（自定义 STT）".loc, close) {
        ScrollBody {
            Heading("引擎状态".loc)
            Panel {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    Box(Modifier.size(9.dp).clip(CircleShape).background(statusDotColor))
                    Label("当前识别通道".loc, 15, modifier = Modifier.weight(1f))
                    if (store.isLoading) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    } else {
                        Label(
                            store.summaryLabel(),
                            14,
                            if (store.state.ready) paint.accent else paint.sub,
                            bold = store.state.ready,
                            lines = 1,
                        )
                    }
                }
                DividerLine(16)
                if (!store.isSupported) {
                    Row(
                        Modifier.fillMaxWidth().padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Glyph(RI.Warning, paint.orange, 17)
                        Label(
                            "当前电脑端网关版本暂不支持自定义 STT 配置接口（/v1/voice/settings），请升级 cmgateway 后重试。".loc,
                            12,
                            paint.sub,
                        )
                    }
                } else {
                    Row(
                        Modifier.fillMaxWidth().padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Glyph(RI.GraphicEq, paint.accent, 17)
                        Label(
                            "语音录制完成后经由配对网关安全中转至所配置的 OpenAI 兼容 /audio/transcriptions 接口；即使在 E2EE 远程中继下也可直连电脑本地 SenseVoice / whisper.cpp，且 API Key 仅以 0600 权限保存在电脑端。".loc,
                            12,
                            paint.sub,
                        )
                    }
                }
            }
            if (!store.syncError.isNullOrBlank()) {
                Label(
                    store.syncError.orEmpty(),
                    12,
                    paint.red,
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                )
            }

            if (store.isSupported) {
                Heading("快捷预设".loc)
                Row(
                    Modifier.fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    store.state.presets.forEach { preset ->
                        val selected =
                            draftBaseUrl.trim().equals(preset.baseUrl.trim(), ignoreCase = true)
                        Box(
                            Modifier.clip(CircleShape)
                                .background(
                                    if (selected) paint.brand else paint.accent.copy(alpha = 0.12f)
                                )
                                .clickable(enabled = !isBusy) {
                                    draftBaseUrl = preset.baseUrl
                                    draftModel = preset.defaultModel
                                    draftApiKey = ""
                                    store.clearTestFeedback()
                                }
                                .padding(horizontal = 12.dp, vertical = 7.dp)
                        ) {
                            Label(
                                preset.label,
                                12,
                                if (selected) Color.White else paint.accent,
                                bold = true,
                                lines = 1,
                            )
                        }
                    }
                }
                Foot("点选预设自动填充 Base URL 与默认模型，可按需修改；本地 SenseVoice 与 whisper.cpp 无需填写 API Key。".loc)

                Heading("接口配置".loc)
                Panel {
                    VoiceFieldBlock(
                        label = "Base URL",
                        value = draftBaseUrl,
                        placeholder = "http://127.0.0.1:8000/v1",
                        enabled = !isBusy,
                        mono = true,
                        onChange = {
                            draftBaseUrl = it
                            store.clearTestFeedback()
                        },
                    )
                    DividerLine(16)
                    VoiceFieldBlock(
                        label = "模型 ID（可选）".loc,
                        value = draftModel,
                        placeholder = "FunAudioLLM/SenseVoiceSmall",
                        enabled = !isBusy,
                        mono = true,
                        onChange = {
                            draftModel = it
                            store.clearTestFeedback()
                        },
                    )
                    DividerLine(16)
                    VoiceFieldBlock(
                        label = "语言提示（可选）".loc,
                        value = draftLanguage,
                        placeholder = "留空自动检测，如 zh / en / ja".loc,
                        enabled = !isBusy,
                        mono = true,
                        onChange = {
                            draftLanguage = it
                            store.clearTestFeedback()
                        },
                    )
                    DividerLine(16)
                    VoiceFieldBlock(
                        label = "热词与术语提示（Prompt，可选）".loc,
                        value = draftPrompt,
                        placeholder = "例如：Modex, Codex, Kotlin, SenseVoice, Go".loc,
                        enabled = !isBusy,
                        mono = false,
                        maxLines = 4,
                        onChange = { draftPrompt = it },
                    )
                    DividerLine(16)

                    // API Key row
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Label("API Key", 12, paint.sub, bold = true)
                            if (savedMasked != null && draftApiKey.isEmpty()) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Label(
                                        "已保存 %s".loc(savedMasked),
                                        11,
                                        paint.green,
                                        bold = true,
                                        mono = true,
                                        lines = 1,
                                    )
                                    Label(
                                        "清除".loc,
                                        12,
                                        paint.red,
                                        bold = true,
                                        modifier =
                                            Modifier.clickable(enabled = !isBusy) {
                                                clearSavedApiKey()
                                            },
                                    )
                                }
                            } else if (draftApiKey.isEmpty()) {
                                Label(
                                    if (keyOptional) "本机/局域网选填".loc else "本域未保存".loc,
                                    11,
                                    paint.sub,
                                )
                            }
                        }

                        Row(
                            Modifier.fillMaxWidth()
                                .heightIn(min = 43.dp)
                                .clip(RoundedCornerShape(22.dp))
                                .background(paint.soft)
                                .border(0.65.dp, paint.line, RoundedCornerShape(22.dp))
                                .padding(horizontal = 13.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(Modifier.weight(1f)) {
                                BasicTextField(
                                    value = draftApiKey,
                                    onValueChange = {
                                        draftApiKey = it
                                        store.clearTestFeedback()
                                    },
                                    modifier = Modifier.fillMaxWidth(),
                                    singleLine = true,
                                    enabled = !isBusy,
                                    visualTransformation =
                                        if (revealApiKey) VisualTransformation.None
                                        else PasswordVisualTransformation(),
                                    keyboardOptions =
                                        KeyboardOptions(keyboardType = KeyboardType.Password),
                                    textStyle =
                                        TextStyle(
                                            color = paint.ink,
                                            fontSize = 13.sp,
                                            fontFamily = FontFamily.Monospace,
                                        ),
                                    cursorBrush = SolidColor(paint.accent),
                                    decorationBox = { field ->
                                        if (draftApiKey.isEmpty()) {
                                            Label(apiKeyPlaceholder, 13, paint.muted, lines = 1)
                                        }
                                        field()
                                    },
                                )
                            }
                            if (draftApiKey.isNotEmpty()) {
                                Glyph(
                                    RI.Cancel,
                                    paint.muted,
                                    18,
                                    desc = "清空".loc,
                                    modifier = Modifier.clickable { draftApiKey = "" },
                                )
                            }
                            Glyph(
                                if (revealApiKey) RI.VisibilityOff else RI.Visibility,
                                paint.muted,
                                18,
                                desc = if (revealApiKey) "隐藏".loc else "显示".loc,
                                modifier = Modifier.clickable { revealApiKey = !revealApiKey },
                            )
                        }
                    }

                    DividerLine(16)
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        val canSubmit = !isBusy && draftBaseUrl.trim().isNotEmpty()
                        Solid(
                            text = if (store.isSaving) "保存中…".loc else "仅保存".loc,
                            modifier = Modifier.weight(0.9f),
                            enabled = canSubmit,
                            color = paint.accent,
                            filled = false,
                        ) {
                            saveConfig(testAfterSave = false)
                        }
                        Solid(
                            text = if (store.isTesting) "测试中…".loc else "保存并测试 STT".loc,
                            modifier = Modifier.weight(1.35f),
                            icon = RI.GraphicEq,
                            enabled = canSubmit,
                            color = paint.brand,
                            filled = true,
                        ) {
                            saveConfig(testAfterSave = true)
                        }
                    }

                    val testOk = store.lastTestSucceeded
                    val testMsg = store.lastTestMessage
                    if (testOk != null && !testMsg.isNullOrBlank()) {
                        DividerLine(16)
                        val color = if (testOk) paint.green else paint.red
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            Glyph(if (testOk) RI.CheckCircle else RI.Warning, color, 16)
                            Label(testMsg, 12, color)
                        }
                    }
                }
                Foot("「保存并测试 STT」会由电脑端网关发送 300ms 静音 WAV 探测接口可用性，不回显明文密钥。".loc)

                Heading("句末标点处理".loc)
                Panel {
                    Toggle("保留句末标点".loc, store.state.trailingPunctuation) { next ->
                        scope.launch { store.updateTrailingPunctuation(s, next) }
                    }
                }
                Foot("默认关闭：自动去除转写结果末尾的句号、逗号等标点；若连续听写接续上一句，检测到前文末尾无标点时会自动补齐。".loc)
            }
        }
    }
}

@Composable
private fun VoiceFieldBlock(
    label: String,
    value: String,
    placeholder: String,
    enabled: Boolean,
    mono: Boolean,
    maxLines: Int = 1,
    onChange: (String) -> Unit,
) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Label(label, 12, paint.sub, bold = true)
        Input(
            value = value,
            onChange = onChange,
            placeholder = placeholder,
            modifier = Modifier.fillMaxWidth(),
            maxLines = maxLines,
            enabled = enabled,
            font = if (mono) 13 else 14,
            keyboard =
                if (mono) KeyboardOptions(keyboardType = KeyboardType.Uri)
                else KeyboardOptions.Default,
        )
    }
}
