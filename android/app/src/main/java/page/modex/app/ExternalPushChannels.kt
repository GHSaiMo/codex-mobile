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
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.IconButton
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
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
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

// --- Provider, Event, ClickMode, Language & Badge Models ---

enum class ExternalPushChannelType(val wireValue: String) {
    BARK("bark"),
    FEISHU("feishu"),
    DINGTALK("dingtalk"),
    TELEGRAM("telegram"),
    DISCORD("discord"),
    SLACK("slack"),
    WEBHOOK("webhook");

    /** Strict zero-magenta semantic palette (Red, Blue, Sky, Telegram Blue, Indigo, Emerald, Slate). */
    val avatarColor: Color
        get() =
            when (this) {
                BARK -> Color(0xFFDC2626)
                FEISHU -> Color(0xFF0576E9)
                DINGTALK -> Color(0xFF0284C7)
                TELEGRAM -> Color(0xFF0088CC)
                DISCORD -> Color(0xFF5151DF)
                SLACK -> Color(0xFF10A37F)
                WEBHOOK -> Color(0xFF475569)
            }

    fun avatarText(): String =
        when (this) {
            BARK -> "B"
            FEISHU ->
                when (L10n.currentLang) {
                    L10n.AppLang.ZH -> "飞"
                    L10n.AppLang.ZH_HANT -> "飛"
                    else -> "FS"
                }
            DINGTALK ->
                when (L10n.currentLang) {
                    L10n.AppLang.ZH -> "钉"
                    L10n.AppLang.ZH_HANT -> "釘"
                    else -> "DT"
                }
            TELEGRAM -> "TG"
            DISCORD -> "DC"
            SLACK -> "SL"
            WEBHOOK -> "WH"
        }

    fun displayName(): String =
        when (this) {
            BARK -> "Bark"
            FEISHU -> "飞书".loc
            DINGTALK -> "钉钉".loc
            TELEGRAM -> "Telegram"
            DISCORD -> "Discord"
            SLACK -> "Slack"
            WEBHOOK -> "通用 Webhook".loc
        }

    fun compactLabel(): String =
        when (this) {
            BARK -> "Bark"
            FEISHU -> "飞书".loc
            DINGTALK -> "钉钉".loc
            TELEGRAM -> "Telegram"
            DISCORD -> "Discord"
            SLACK -> "Slack"
            WEBHOOK -> "Webhook"
        }

    fun urlPlaceholder(): String =
        when (this) {
            BARK -> "https://api.day.app/your_device_key"
            FEISHU -> "https://open.feishu.cn/open-apis/bot/v2/hook/..."
            DINGTALK -> "https://oapi.dingtalk.com/robot/send?access_token=..."
            TELEGRAM -> ""
            DISCORD -> "https://discord.com/api/webhooks/..."
            SLACK -> "https://hooks.slack.com/services/..."
            WEBHOOK -> "https://example.com/webhook"
        }

    fun secretFieldLabel(): String =
        when (this) {
            BARK -> "加密密钥".loc
            FEISHU,
            DINGTALK -> "加签密钥".loc
            TELEGRAM -> "Bot Token"
            DISCORD,
            SLACK -> ""
            WEBHOOK -> "签名密钥".loc
        }

    val usesSigningSecret: Boolean
        get() = this == FEISHU || this == DINGTALK || this == WEBHOOK

    companion object {
        fun defaultType(): ExternalPushChannelType =
            if (L10n.isSimplifiedChinese) BARK else TELEGRAM

        fun normalized(raw: String?): ExternalPushChannelType {
            val clean = raw?.trim()?.lowercase().orEmpty()
            return entries.firstOrNull { it.wireValue == clean } ?: defaultType()
        }
    }
}

enum class ExternalPushEventKey(val wireValue: String) {
    APPROVAL("approval"),
    QUESTION("question"),
    COMPLETED("completed"),
    ERROR("error");

    fun displayName(): String =
        when (this) {
            APPROVAL -> "等待审批".loc
            QUESTION -> "等待回答".loc
            COMPLETED -> "任务完成".loc
            ERROR -> "任务异常".loc
        }

    companion object {
        fun parseFlexible(raw: String): ExternalPushEventKey? =
            when (raw.trim().lowercase()) {
                "approval", "action", "proceed" -> APPROVAL
                "question" -> QUESTION
                "completed", "complete" -> COMPLETED
                "error", "stall" -> ERROR
                else -> null
            }
    }
}

enum class ExternalPushClickMode(val wireValue: String) {
    AUTO("auto"),
    APP("app"),
    WEB("web"),
    NONE("none");

    fun displayName(): String =
        when (this) {
            AUTO -> "自动适配".loc
            APP -> "原生 App (codexmobile://)".loc
            WEB -> "Web 控制台".loc
            NONE -> "不跳转".loc
        }

    companion object {
        fun normalized(raw: String?): ExternalPushClickMode {
            val clean = raw?.trim()?.lowercase().orEmpty()
            return entries.firstOrNull { it.wireValue == clean } ?: AUTO
        }
    }
}

data class ExternalPushLanguageOption(val code: String, val nativeName: String) {
    companion object {
        private val rawPairs =
            listOf(
                "zh" to "简体中文",
                "zh-Hant" to "繁體中文",
                "en" to "English",
                "ja" to "日本語",
                "ko" to "한국어",
                "de" to "Deutsch",
                "fr" to "Français",
                "es" to "Español",
                "pt-BR" to "Português",
                "ru" to "Русский",
                "it" to "Italiano",
            )
        private val allowedCodes = (listOf("") + rawPairs.map { it.first }).toSet()

        fun allOptions(): List<ExternalPushLanguageOption> =
            listOf(ExternalPushLanguageOption("", "跟随网关默认".loc)) +
                rawPairs.map { ExternalPushLanguageOption(it.first, it.second) }

        fun normalizeCode(raw: String?): String {
            val cleaned = raw?.trim()?.replace('_', '-').orEmpty()
            if (cleaned.isEmpty()) return ""
            return when (val lower = cleaned.lowercase()) {
                "zh-cn", "zh-hans", "zh" -> "zh"
                "zh-hant", "zh-tw", "zh-hk", "zh-mo" -> "zh-Hant"
                "pt-br", "pt" -> "pt-BR"
                else ->
                    when {
                        cleaned in allowedCodes -> cleaned
                        lower in allowedCodes -> lower
                        else -> ""
                    }
            }
        }
    }
}

enum class ExternalPushBadgeTone {
    ENV,
    E2EE,
    RECALL,
    SIGNED,
    WEB,
}

data class ExternalPushBadge(val id: String, val text: String, val tone: ExternalPushBadgeTone)

data class ExternalPushChannel(
    val id: String,
    val type: String,
    val name: String,
    val enabled: Boolean,
    val source: String,
    val lang: String,
    val events: List<String>,
    val urlMasked: String,
    val hasURL: Boolean,
    val hasSecret: Boolean,
    val hasBotToken: Boolean,
    val chatID: String,
    val hasEncryptionKey: Boolean,
    val group: String,
    val iconURL: String,
    val autoRecall: Boolean,
    val clickMode: String,
    val webBaseURL: String,
) {
    val channelType: ExternalPushChannelType
        get() = ExternalPushChannelType.normalized(type)

    val isEnvReadOnly: Boolean
        get() = source.trim().equals("env", ignoreCase = true)

    val resolvedClickMode: ExternalPushClickMode
        get() = ExternalPushClickMode.normalized(clickMode)

    fun displayName(): String = name.trim().ifEmpty { channelType.displayName() }

    fun badges(): List<ExternalPushBadge> = buildList {
        if (isEnvReadOnly) add(ExternalPushBadge("env", "环境变量".loc, ExternalPushBadgeTone.ENV))
        if (channelType == ExternalPushChannelType.BARK) {
            if (hasEncryptionKey) add(ExternalPushBadge("e2ee", "E2EE", ExternalPushBadgeTone.E2EE))
            if (autoRecall) {
                add(ExternalPushBadge("recall", "自动撤回".loc, ExternalPushBadgeTone.RECALL))
            }
        } else if (channelType.usesSigningSecret && hasSecret) {
            add(ExternalPushBadge("signed", "已加签".loc, ExternalPushBadgeTone.SIGNED))
        }
        if (
            webBaseURL.trim().isNotEmpty() ||
                (channelType == ExternalPushChannelType.BARK &&
                    resolvedClickMode == ExternalPushClickMode.WEB)
        ) {
            add(ExternalPushBadge("web", "Web 跳转".loc, ExternalPushBadgeTone.WEB))
        }
    }

    fun summaryLine(): String {
        val parts = mutableListOf<String>()
        if (channelType == ExternalPushChannelType.TELEGRAM) {
            val trimmedChat = chatID.trim()
            parts.add(if (trimmedChat.isEmpty()) "Telegram" else "chat: $trimmedChat")
        } else {
            val masked = urlMasked.trim()
            if (masked.isNotEmpty()) {
                parts.add(
                    if (masked.lowercase().startsWith("https://")) masked.drop(8) else masked
                )
            }
        }
        val selected = ExternalPushValidator.normalizeSelectedEvents(events)
        if (events.isEmpty() || selected.size == ExternalPushEventKey.entries.size) {
            parts.add("全部事件".loc)
        } else {
            parts.add(selected.joinToString(" · ") { it.displayName() })
        }
        return parts.filter { it.isNotBlank() }.joinToString(" · ")
    }

    companion object {
        private fun Obj.boolOr(key: String, fallback: Boolean): Boolean =
            if (key in this) flag(key) else fallback

        fun fromObj(obj: Obj): ExternalPushChannel =
            ExternalPushChannel(
                id = obj.str("id"),
                type = obj.str("type").ifBlank { "bark" },
                name = obj.str("name"),
                enabled = obj.boolOr("enabled", true),
                source = obj.str("source").ifBlank { "store" },
                lang = obj.str("lang"),
                events = obj.strings("events"),
                urlMasked = obj.str("url_masked"),
                hasURL = obj.flag("has_url"),
                hasSecret = obj.flag("has_secret"),
                hasBotToken = obj.flag("has_bot_token"),
                chatID = obj.str("chat_id"),
                hasEncryptionKey = obj.flag("has_encryption_key"),
                group = obj.str("group"),
                iconURL = obj.str("icon_url"),
                autoRecall = obj.boolOr("auto_recall", true),
                clickMode = obj.str("click_mode").ifBlank { "auto" },
                webBaseURL = obj.str("web_base_url"),
            )
    }
}

object ExternalPushValidator {
    fun isValidHttpURL(raw: String): Boolean {
        val s = raw.trim()
        if (s.isEmpty() || s.any { it.isWhitespace() }) return false
        val uri = runCatching { URI(s) }.getOrNull() ?: return false
        val scheme = uri.scheme?.lowercase() ?: return false
        if (scheme != "http" && scheme != "https") return false
        if (uri.host.isNullOrBlank()) return false
        if (uri.userInfo != null) return false
        return true
    }

    fun isValidBarkTarget(raw: String): Boolean {
        val s = raw.trim()
        if (s.isEmpty()) return false
        if (!s.contains("://")) {
            val parts = s.split(',').map { it.trim() }.filter { it.isNotEmpty() }
            return parts.isNotEmpty() &&
                parts.all { p -> p.none { it.isWhitespace() || it in "/?#:" } }
        }
        if (s.contains(',')) {
            val parts = s.split(',').map { it.trim() }.filter { it.isNotEmpty() }
            if (parts.size > 1 && parts[1].contains("://")) {
                return parts.all(::isValidHttpURL)
            }
        }
        return isValidHttpURL(s)
    }

    fun isValidTelegramBotToken(raw: String): Boolean {
        val s = raw.trim()
        return s.isNotEmpty() && s.none { it.isWhitespace() || it in "/?#" }
    }

    fun normalizeSelectedEvents(raw: List<String>): List<ExternalPushEventKey> {
        if (raw.isEmpty()) return ExternalPushEventKey.entries
        val set = raw.mapNotNull { ExternalPushEventKey.parseFlexible(it) }.toSet()
        return if (set.isEmpty()) ExternalPushEventKey.entries
        else ExternalPushEventKey.entries.filter { it in set }
    }

    fun toggleEventSelection(
        current: List<ExternalPushEventKey>,
        toggling: ExternalPushEventKey,
    ): List<ExternalPushEventKey> {
        val set = (if (current.isEmpty()) ExternalPushEventKey.entries else current).toMutableSet()
        if (toggling in set) {
            if (set.size > 1) set.remove(toggling)
        } else {
            set.add(toggling)
        }
        return ExternalPushEventKey.entries.filter { it in set }
    }

    fun eventsPayload(selected: List<ExternalPushEventKey>): List<String> {
        val normalized = ExternalPushEventKey.entries.filter { it in selected }
        return if (normalized.isEmpty() || normalized.size == ExternalPushEventKey.entries.size) {
            emptyList()
        } else {
            normalized.map { it.wireValue }
        }
    }
}

data class ExternalPushChannelDraft(
    val existingChannel: ExternalPushChannel? = null,
    val type: ExternalPushChannelType =
        existingChannel?.channelType ?: ExternalPushChannelType.defaultType(),
    val name: String = existingChannel?.name.orEmpty(),
    val enabled: Boolean = existingChannel?.enabled ?: true,
    val lang: String = ExternalPushLanguageOption.normalizeCode(existingChannel?.lang),
    val selectedEvents: List<ExternalPushEventKey> =
        existingChannel?.let { ExternalPushValidator.normalizeSelectedEvents(it.events) }
            ?: ExternalPushEventKey.entries,
    val url: String = "",
    val secret: String = "",
    val clearSecret: Boolean = false,
    val botToken: String = "",
    val clearBotToken: Boolean = false,
    val chatID: String = existingChannel?.chatID.orEmpty(),
    val encryptionKey: String = "",
    val clearEncryptionKey: Boolean = false,
    val group: String =
        existingChannel?.group
            ?: if (
                (existingChannel?.channelType ?: ExternalPushChannelType.defaultType()) ==
                    ExternalPushChannelType.BARK
            ) {
                "Modex"
            } else {
                ""
            },
    val iconURL: String = existingChannel?.iconURL.orEmpty(),
    val autoRecall: Boolean = existingChannel?.autoRecall ?: true,
    val clickMode: ExternalPushClickMode =
        existingChannel?.resolvedClickMode ?: ExternalPushClickMode.AUTO,
    val webBaseURL: String = existingChannel?.webBaseURL.orEmpty(),
) {
    val isEditing: Boolean
        get() = existingChannel != null

    val isEnvReadOnly: Boolean
        get() = existingChannel?.isEnvReadOnly == true

    val isSameTypeEdit: Boolean
        get() = existingChannel != null && existingChannel.id.isNotBlank() && existingChannel.channelType == type

    val hasStoredURL: Boolean
        get() = isSameTypeEdit && existingChannel?.hasURL == true

    val hasStoredSecret: Boolean
        get() = isSameTypeEdit && existingChannel?.hasSecret == true

    val hasStoredBotToken: Boolean
        get() = isSameTypeEdit && existingChannel?.hasBotToken == true

    val hasStoredEncryptionKey: Boolean
        get() = isSameTypeEdit && existingChannel?.hasEncryptionKey == true

    val isURLModified: Boolean
        get() = isSameTypeEdit && type != ExternalPushChannelType.TELEGRAM && url.trim().isNotEmpty()

    val shouldShowURLChangedSecretWarning: Boolean
        get() {
            if (!isURLModified) return false
            if (type == ExternalPushChannelType.BARK) {
                return hasStoredEncryptionKey &&
                    encryptionKey.trim().isEmpty() &&
                    !clearEncryptionKey
            }
            return type.usesSigningSecret &&
                hasStoredSecret &&
                secret.trim().isEmpty() &&
                !clearSecret
        }

    fun switchType(newType: ExternalPushChannelType): ExternalPushChannelDraft {
        if (newType == type || isEnvReadOnly) return this
        return copy(
            type = newType,
            url = "",
            secret = "",
            clearSecret = false,
            botToken = "",
            clearBotToken = false,
            chatID = "",
            encryptionKey = "",
            clearEncryptionKey = false,
            group =
                if (newType == ExternalPushChannelType.BARK && group.isBlank()) "Modex" else group,
        )
    }

    fun toggleEvent(key: ExternalPushEventKey): ExternalPushChannelDraft {
        if (isEnvReadOnly) return this
        return copy(selectedEvents = ExternalPushValidator.toggleEventSelection(selectedEvents, key))
    }

    fun validate(): String? {
        if (name.trim().isEmpty()) return "请填写渠道名称".loc
        if (type == ExternalPushChannelType.TELEGRAM) {
            val trimmedChat = chatID.trim()
            val trimmedToken = botToken.trim()
            val hasToken = hasStoredBotToken && !clearBotToken
            if (trimmedChat.isEmpty() || (trimmedToken.isEmpty() && !hasToken)) {
                return "请填写 Bot Token 与 Chat ID".loc
            }
            if (
                trimmedToken.isNotEmpty() &&
                    !ExternalPushValidator.isValidTelegramBotToken(trimmedToken)
            ) {
                return "Bot Token 格式无效".loc
            }
        } else {
            val trimmedUrl = url.trim()
            val valid =
                if (type == ExternalPushChannelType.BARK) {
                    ExternalPushValidator.isValidBarkTarget(trimmedUrl)
                } else {
                    ExternalPushValidator.isValidHttpURL(trimmedUrl)
                }
            if ((trimmedUrl.isEmpty() && !hasStoredURL) || (trimmedUrl.isNotEmpty() && !valid)) {
                return "请填写有效的推送地址".loc
            }
        }
        val trimmedWeb = webBaseURL.trim()
        if (trimmedWeb.isNotEmpty() && !ExternalPushValidator.isValidHttpURL(trimmedWeb)) {
            return "Web 基址须为有效的 http(s) 地址".loc
        }
        if (type == ExternalPushChannelType.BARK) {
            val trimmedEncKey = encryptionKey.trim()
            if (trimmedEncKey.isNotEmpty() && trimmedEncKey.toByteArray(Charsets.UTF_8).size != 32) {
                return "Bark 加密密钥须为 32 字节（AES-256-GCM）".loc
            }
            val trimmedIcon = iconURL.trim()
            if (trimmedIcon.isNotEmpty() && !ExternalPushValidator.isValidHttpURL(trimmedIcon)) {
                return "自定义图标地址须为有效的 http(s) 地址".loc
            }
        }
        return null
    }

    fun buildRequestObj(includeId: Boolean): Obj {
        val pairs = mutableListOf<Pair<String, Any?>>(
            "type" to type.wireValue,
            "name" to name.trim(),
            "enabled" to enabled,
            "lang" to ExternalPushLanguageOption.normalizeCode(lang),
            "events" to ExternalPushValidator.eventsPayload(selectedEvents),
            "web_base_url" to webBaseURL.trim(),
        )
        if (includeId && !existingChannel?.id.isNullOrBlank()) {
            pairs.add("id" to existingChannel!!.id)
        }
        fun addSecret(valueKey: String, clearKey: String, raw: String, clear: Boolean) {
            val trimmed = raw.trim()
            if (trimmed.isNotEmpty()) {
                pairs.add(valueKey to trimmed)
                pairs.add(clearKey to false)
            } else if (clear) {
                pairs.add(clearKey to true)
            }
        }
        when (type) {
            ExternalPushChannelType.BARK -> {
                url.trim().takeIf { it.isNotEmpty() }?.let { pairs.add("url" to it) }
                addSecret("encryption_key", "clear_encryption_key", encryptionKey, clearEncryptionKey)
                pairs.add("group" to group.trim())
                pairs.add("icon_url" to iconURL.trim())
                pairs.add("auto_recall" to autoRecall)
                pairs.add("click_mode" to clickMode.wireValue)
            }
            ExternalPushChannelType.TELEGRAM -> {
                pairs.add("chat_id" to chatID.trim())
                addSecret("bot_token", "clear_bot_token", botToken, clearBotToken)
            }
            ExternalPushChannelType.FEISHU,
            ExternalPushChannelType.DINGTALK,
            ExternalPushChannelType.WEBHOOK -> {
                url.trim().takeIf { it.isNotEmpty() }?.let { pairs.add("url" to it) }
                addSecret("secret", "clear_secret", secret, clearSecret)
            }
            ExternalPushChannelType.DISCORD,
            ExternalPushChannelType.SLACK -> {
                url.trim().takeIf { it.isNotEmpty() }?.let { pairs.add("url" to it) }
            }
        }
        return fields(*pairs.toTypedArray())
    }
}

// --- Store & Gateway REST Client (/v1/push/channels*) ---

object ModexExternalPushChannelsStore {
    var channels by mutableStateOf<List<ExternalPushChannel>>(emptyList())
        private set

    var isSupported by mutableStateOf(true)
        private set

    var isLoading by mutableStateOf(false)
        private set

    var hasLoadedOnce by mutableStateOf(false)
        private set

    var lastError by mutableStateOf<String?>(null)
        private set

    private var loadedDeviceId: String? = null

    val enabledCount: Int
        get() = channels.count { it.enabled }

    val totalCount: Int
        get() = channels.size

    fun entrySummary(): String =
        when {
            !isSupported -> "需升级网关".loc
            !hasLoadedOnce && channels.isEmpty() -> ""
            channels.isEmpty() -> "未配置".loc
            else -> "已启用 %d/%d".loc(enabledCount, totalCount)
        }

    fun headerBadgeText(): String =
        if (channels.isEmpty()) "" else "已启用 %d / %d".loc(enabledCount, totalCount)

    fun hasEnabledChannel(
        event: ModexNotificationManager.NotificationEvent,
        deviceId: String,
    ): Boolean {
        if (loadedDeviceId != deviceId) return false
        val key = ExternalPushEventKey.parseFlexible(event.wireKey) ?: return false
        return channels.any { ch ->
            ch.enabled &&
                (ch.events.isEmpty() ||
                    key in ExternalPushValidator.normalizeSelectedEvents(ch.events))
        }
    }

    fun clearError() {
        lastError = null
    }

    suspend fun refreshIfNeeded(session: Session) {
        if (!hasLoadedOnce || loadedDeviceId != session.device.id) {
            fetchChannels(session)
        }
    }

    private fun safeSegment(raw: String): String =
        raw.trim().replace("/", "").replace("\\", "")

    private fun friendlyError(error: Throwable, fallback: String): String {
        val ge = error as? GatewayException
        return when (ge?.fault) {
            Fault.REJECTED -> ge.detail?.takeIf { it.isNotBlank() } ?: fallback
            Fault.DENIED -> "当前连接无权修改外部推送渠道，请检查电脑端网关授权".loc
            else -> error.notice().loc
        }
    }

    suspend fun fetchChannels(session: Session) {
        if (loadedDeviceId != session.device.id) {
            channels = emptyList()
            isSupported = true
            hasLoadedOnce = false
            lastError = null
        }
        if (!session.snapshot.access.full) {
            channels = emptyList()
            hasLoadedOnce = true
            loadedDeviceId = session.device.id
            lastError = null
            return
        }
        isLoading = true
        try {
            val root = session.requestJson("push/channels", method = "GET").obj()
            val list = root["channels"].rows().map { ExternalPushChannel.fromObj(it) }
            channels = list
            isSupported = true
            hasLoadedOnce = true
            loadedDeviceId = session.device.id
            lastError = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            if (e.fault == Fault.DENIED || e.fault == Fault.REJECTED) {
                isSupported = false
                channels = emptyList()
                hasLoadedOnce = true
                loadedDeviceId = session.device.id
                lastError = null
            } else {
                lastError = friendlyError(e, "推送渠道同步失败".loc)
            }
        } catch (e: Exception) {
            lastError = friendlyError(e, "推送渠道同步失败".loc)
        } finally {
            isLoading = false
        }
    }

    suspend fun toggleChannel(
        session: Session,
        channel: ExternalPushChannel,
        enabled: Boolean,
    ): Boolean {
        val previous = channels
        channels = channels.map { if (it.id == channel.id) it.copy(enabled = enabled) else it }
        lastError = null
        return try {
            val reply =
                session
                    .requestJson(
                        path = "push/channels/${safeSegment(channel.id)}",
                        method = "PUT",
                        body = fields("enabled" to enabled),
                    )
                    .obj()
            val updatedObj = reply["channel"].obj()
            if (updatedObj.isNotEmpty()) {
                val updated = ExternalPushChannel.fromObj(updatedObj)
                replaceChannel(updated)
            }
            lastError = null
            true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            channels = previous
            lastError = friendlyError(e, "更新渠道开关失败".loc)
            false
        }
    }

    suspend fun createChannel(
        session: Session,
        draft: ExternalPushChannelDraft,
    ): Result<ExternalPushChannel> =
        try {
            val reply =
                session
                    .requestJson(
                        path = "push/channels",
                        method = "POST",
                        body = draft.buildRequestObj(includeId = false),
                    )
                    .obj()
            val ch = ExternalPushChannel.fromObj(reply["channel"].obj())
            channels = channels + ch
            isSupported = true
            hasLoadedOnce = true
            loadedDeviceId = session.device.id
            lastError = null
            Result.success(ch)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.failure(
                IllegalStateException(
                    friendlyError(e, "保存渠道失败，请检查地址与密钥格式".loc)
                )
            )
        }

    suspend fun updateChannel(
        session: Session,
        id: String,
        draft: ExternalPushChannelDraft,
    ): Result<ExternalPushChannel> =
        try {
            val reply =
                session
                    .requestJson(
                        path = "push/channels/${safeSegment(id)}",
                        method = "PUT",
                        body = draft.buildRequestObj(includeId = false),
                    )
                    .obj()
            val ch = ExternalPushChannel.fromObj(reply["channel"].obj())
            replaceChannel(ch)
            lastError = null
            Result.success(ch)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.failure(
                IllegalStateException(
                    friendlyError(e, "保存渠道失败，请检查地址与密钥格式".loc)
                )
            )
        }

    suspend fun deleteChannel(session: Session, id: String): Result<Unit> =
        try {
            session.requestJson(
                path = "push/channels/${safeSegment(id)}",
                method = "DELETE",
            )
            channels = channels.filterNot { it.id == id }
            lastError = null
            Result.success(Unit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.failure(IllegalStateException(friendlyError(e, "删除渠道失败".loc)))
        }

    suspend fun testSavedChannel(session: Session, id: String): Result<Unit> =
        try {
            session.requestJson(
                path = "push/channels/${safeSegment(id)}/test",
                method = "POST",
                body = Empty,
                timeoutSec = 20L,
            )
            lastError = null
            Result.success(Unit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.failure(
                IllegalStateException(
                    friendlyError(e, "测试推送发送失败，请检查目标地址、网络连通性与密钥配置".loc)
                )
            )
        }

    suspend fun testDraftChannel(
        session: Session,
        draft: ExternalPushChannelDraft,
    ): Result<Unit> {
        if (draft.isEnvReadOnly && !draft.existingChannel?.id.isNullOrBlank()) {
            return testSavedChannel(session, draft.existingChannel!!.id)
        }
        return try {
            session.requestJson(
                path = "push/channels/test",
                method = "POST",
                body = draft.buildRequestObj(includeId = true),
                timeoutSec = 20L,
            )
            lastError = null
            Result.success(Unit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.failure(
                IllegalStateException(
                    friendlyError(e, "测试推送发送失败，请检查目标地址、网络连通性与密钥配置".loc)
                )
            )
        }
    }

    private fun replaceChannel(updated: ExternalPushChannel) {
        val idx = channels.indexOfFirst { it.id == updated.id }
        channels =
            if (idx >= 0) channels.toMutableList().also { it[idx] = updated }
            else channels + updated
    }
}

// --- External Push Channels List Sheet ---

private enum class InlineTestState {
    IDLE,
    TESTING,
    DELIVERED,
    FAILED,
}

private data class PushBannerMessage(val text: String, val isError: Boolean)

@Composable
fun ExternalPushChannelsSheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val scope = rememberCoroutineScope()
    val store = ModexExternalPushChannelsStore
    val pushManager = ModexNotificationManager

    var editingChannel by remember { mutableStateOf<ExternalPushChannel?>(null) }
    var creatingNew by remember { mutableStateOf(false) }
    var testStates by remember { mutableStateOf<Map<String, InlineTestState>>(emptyMap()) }
    var togglingIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var banner by remember { mutableStateOf<PushBannerMessage?>(null) }

    fun showBanner(text: String, isError: Boolean) {
        banner = PushBannerMessage(text, isError)
        if (!isError) {
            scope.launch {
                delay(3500L)
                if (banner?.text == text) banner = null
            }
        }
    }

    fun refreshAll() {
        scope.launch {
            launch { store.fetchChannels(s) }
            if (s.snapshot.access.full) {
                launch { pushManager.fetchPushSettings(s) }
            }
        }
    }

    LaunchedEffect(s.device.id, s.snapshot.access.full) {
        refreshAll()
    }

    val isFullScope = s.snapshot.access.full

    Sheet(
        "外部推送渠道".loc,
        close,
        trailing = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { refreshAll() }, enabled = !store.isLoading) {
                    Glyph(RI.Refresh, desc = "刷新".loc)
                }
                if (isFullScope && store.isSupported) {
                    IconButton(onClick = { creatingNew = true }) {
                        Glyph(RI.Add, paint.accent, desc = "添加外部推送渠道".loc)
                    }
                }
            }
        },
    ) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            ScrollBody {
                when {
                    !isFullScope -> {
                        EmptyView(
                            "需要完整账号权限".loc,
                            "管理外部推送渠道需要在电脑端 Modex 网关授予全部对话权限。".loc,
                            RI.Lock,
                        )
                    }
                    !store.isSupported -> {
                        Panel {
                            Column(
                                Modifier.fillMaxWidth().padding(16.dp),
                                verticalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Glyph(RI.Warning, paint.orange, 20)
                                    Label("需升级网关".loc, 16, bold = true)
                                }
                                Label(
                                    "当前连接的电脑端网关版本暂不支持外部推送渠道管理，请升级 cmgateway 后重试。".loc,
                                    13,
                                    paint.sub,
                                )
                                Solid(
                                    "重试".loc,
                                    Modifier.fillMaxWidth(),
                                    RI.Refresh,
                                    !store.isLoading,
                                    color = paint.orange,
                                    filled = false,
                                ) {
                                    refreshAll()
                                }
                            }
                        }
                    }
                    store.channels.isEmpty() -> {
                        if (store.isLoading && !store.hasLoadedOnce) {
                            Busy()
                        } else {
                            Panel {
                                Column(
                                    Modifier.fillMaxWidth().padding(20.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Box(
                                        Modifier.size(48.dp)
                                            .clip(CircleShape)
                                            .background(paint.accent.copy(alpha = 0.12f)),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Glyph(RI.NotificationsActive, paint.accent, 22)
                                    }
                                    Label("暂未配置外部推送渠道".loc, 16, bold = true, center = true)
                                    Label(
                                        "支持 Bark、飞书、钉钉、Telegram、Discord、Slack 与通用 Webhook，配置以 0600 权限保存于本机网关".loc,
                                        12,
                                        paint.sub,
                                        center = true,
                                    )
                                    Solid(
                                        "添加第一个渠道".loc,
                                        Modifier.fillMaxWidth().padding(top = 4.dp),
                                        RI.Add,
                                    ) {
                                        creatingNew = true
                                    }
                                }
                            }
                            Foot("凭据以 0600 权限保存在电脑端网关，界面仅展示脱敏摘要；编辑时留空密钥字段将自动保留原凭据。".loc)
                        }
                    }
                    else -> {
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(start = 14.dp, end = 10.dp, top = 12.dp, bottom = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Label("已配置渠道".loc, 14, paint.sub, bold = true, modifier = Modifier.weight(1f))
                            val headerBadge = store.headerBadgeText()
                            if (headerBadge.isNotEmpty()) {
                                Box(
                                    Modifier.clip(CircleShape)
                                        .background(paint.accent.copy(alpha = 0.12f))
                                        .padding(horizontal = 8.dp, vertical = 2.dp)
                                ) {
                                    Label(headerBadge, 11, paint.accent, bold = true, lines = 1)
                                }
                            }
                        }

                        Panel {
                            store.channels.forEachIndexed { idx, channel ->
                                if (idx > 0) DividerLine(16)
                                ExternalPushChannelRow(
                                    channel = channel,
                                    testState = testStates[channel.id] ?: InlineTestState.IDLE,
                                    isToggling = channel.id in togglingIds,
                                    onEdit = { editingChannel = channel },
                                    onTest = {
                                        if (testStates[channel.id] == InlineTestState.TESTING) return@ExternalPushChannelRow
                                        scope.launch {
                                            testStates = testStates + (channel.id to InlineTestState.TESTING)
                                            val result = store.testSavedChannel(s, channel.id)
                                            result.fold(
                                                onSuccess = {
                                                    testStates =
                                                        testStates + (channel.id to InlineTestState.DELIVERED)
                                                    showBanner(
                                                        "%s 测试推送已送达".loc(channel.displayName()),
                                                        isError = false,
                                                    )
                                                },
                                                onFailure = { err ->
                                                    testStates =
                                                        testStates + (channel.id to InlineTestState.FAILED)
                                                    showBanner(
                                                        err.message ?: "发送失败".loc,
                                                        isError = true,
                                                    )
                                                },
                                            )
                                            delay(3500L)
                                            testStates = testStates + (channel.id to InlineTestState.IDLE)
                                        }
                                    },
                                    onToggle = { next ->
                                        if (channel.id in togglingIds) return@ExternalPushChannelRow
                                        scope.launch {
                                            togglingIds = togglingIds + channel.id
                                            try {
                                                val ok = store.toggleChannel(s, channel, next)
                                                if (!ok && !store.lastError.isNullOrBlank()) {
                                                    showBanner(store.lastError.orEmpty(), isError = true)
                                                }
                                            } finally {
                                                togglingIds = togglingIds - channel.id
                                            }
                                        }
                                    },
                                )
                            }
                        }
                        Foot("轻点任一渠道查看或编辑配置，点击「测试推送」可立即验证连通性；环境变量渠道支持开关与测试。".loc)

                        Panel {
                            Toggle(
                                "外部渠道启用时静音 App 通知".loc,
                                pushManager.settings.muteAppPushWhenExternalActive,
                                "有匹配当前事件的已启用外部渠道时暂停本机通知，避免重复提醒；关闭渠道后自动恢复".loc,
                            ) { next ->
                                scope.launch {
                                    pushManager.updatePushSettings(
                                        s,
                                        fields("mute_app_push_when_external_active" to next),
                                    ) {
                                        it.copy(muteAppPushWhenExternalActive = next)
                                    }
                                }
                            }
                        }

                        Solid(
                            "添加外部推送渠道".loc,
                            Modifier.fillMaxWidth().padding(top = 6.dp),
                            RI.Add,
                            filled = false,
                        ) {
                            creatingNew = true
                        }
                        Foot("凭据以 0600 权限保存在电脑端网关，界面仅展示脱敏摘要；编辑时留空密钥字段将自动保留原凭据。".loc)
                    }
                }
            }

            val activeBanner =
                banner ?: store.lastError?.takeIf { it.isNotBlank() }?.let { PushBannerMessage(it, true) }
            if (activeBanner != null) {
                val color = if (activeBanner.isError) paint.red else paint.green
                Row(
                    Modifier.align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 10.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(paint.card)
                        .border(1.dp, color.copy(alpha = 0.35f), RoundedCornerShape(14.dp))
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Glyph(
                        if (activeBanner.isError) RI.Error else RI.CheckCircle,
                        color,
                        18,
                    )
                    Label(activeBanner.text, 12, color, bold = true, modifier = Modifier.weight(1f), lines = 2)
                    Glyph(
                        RI.Close,
                        paint.sub,
                        16,
                        desc = "关闭".loc,
                        modifier =
                            Modifier.clickable {
                                banner = null
                                store.clearError()
                            },
                    )
                }
            }
        }

        if (creatingNew) {
            ExternalPushChannelEditorSheet(
                s = s,
                existing = null,
                onComplete = { msg -> showBanner(msg, isError = false) },
                close = { creatingNew = false },
            )
        }
        editingChannel?.let { target ->
            ExternalPushChannelEditorSheet(
                s = s,
                existing = target,
                onComplete = { msg -> showBanner(msg, isError = false) },
                close = { editingChannel = null },
            )
        }
    }
}

@Composable
private fun ExternalPushChannelRow(
    channel: ExternalPushChannel,
    testState: InlineTestState,
    isToggling: Boolean,
    onEdit: () -> Unit,
    onTest: () -> Unit,
    onToggle: (Boolean) -> Unit,
) {
    Row(
        Modifier.fillMaxWidth()
            .clickable(onClick = onEdit)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            Modifier.size(34.dp)
                .clip(RoundedCornerShape(9.dp))
                .background(channel.channelType.avatarColor),
            contentAlignment = Alignment.Center,
        ) {
            Label(channel.channelType.avatarText(), 13, Color.White, bold = true, lines = 1)
        }

        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                modifier = Modifier.horizontalScroll(rememberScrollState()),
            ) {
                Label(channel.displayName(), 15, bold = true, lines = 1)
                channel.badges().forEach { badge ->
                    val fg =
                        when (badge.tone) {
                            ExternalPushBadgeTone.ENV -> paint.orange
                            ExternalPushBadgeTone.E2EE -> paint.green
                            ExternalPushBadgeTone.RECALL -> paint.blue
                            ExternalPushBadgeTone.SIGNED,
                            ExternalPushBadgeTone.WEB -> paint.sub
                        }
                    Box(
                        Modifier.clip(CircleShape)
                            .background(fg.copy(alpha = 0.14f))
                            .padding(horizontal = 6.dp, vertical = 2.dp)
                    ) {
                        Label(badge.text, 10, fg, bold = true, lines = 1)
                    }
                }
            }
            val summary = channel.summaryLine()
            if (summary.isNotBlank()) {
                Label(summary, 12, paint.sub, lines = 1)
            }
        }

        val testBg =
            when (testState) {
                InlineTestState.IDLE,
                InlineTestState.TESTING -> paint.soft
                InlineTestState.DELIVERED -> paint.green.copy(alpha = 0.16f)
                InlineTestState.FAILED -> paint.red.copy(alpha = 0.14f)
            }
        Box(
            Modifier.clip(CircleShape)
                .background(testBg)
                .clickable(enabled = testState != InlineTestState.TESTING, onClick = onTest)
                .padding(horizontal = 10.dp, vertical = 6.dp),
            contentAlignment = Alignment.Center,
        ) {
            when (testState) {
                InlineTestState.IDLE -> Label("测试推送".loc, 11, paint.ink, bold = true, lines = 1)
                InlineTestState.TESTING ->
                    CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp)
                InlineTestState.DELIVERED ->
                    Label("✓ 已送达".loc, 11, paint.green, bold = true, lines = 1)
                InlineTestState.FAILED ->
                    Label("发送失败".loc, 11, paint.red, bold = true, lines = 1)
            }
        }

        Switch(
            checked = channel.enabled,
            onCheckedChange = onToggle,
            enabled = !isToggling,
            colors = SwitchDefaults.colors(checkedTrackColor = paint.brand),
        )
    }
}

// --- External Push Channel Editor Sheet (All 7 Providers) ---

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ExternalPushChannelEditorSheet(
    s: Session,
    existing: ExternalPushChannel?,
    onComplete: (String) -> Unit,
    close: () -> Unit,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val scope = rememberCoroutineScope()
    val store = ModexExternalPushChannelsStore

    var draft by remember(existing?.id) { mutableStateOf(ExternalPushChannelDraft(existing)) }
    var isSaving by remember { mutableStateOf(false) }
    var isTesting by remember { mutableStateOf(false) }
    var isDeleting by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    var statusText by remember { mutableStateOf<String?>(null) }
    var statusIsError by remember { mutableStateOf(false) }
    var langMenuOpen by remember { mutableStateOf(false) }
    var clickModeMenuOpen by remember { mutableStateOf(false) }

    val isBusy = isSaving || isTesting || isDeleting
    val fieldsDisabled = draft.isEnvReadOnly || isBusy

    val title =
        when {
            draft.isEnvReadOnly -> "环境变量渠道".loc
            draft.isEditing -> "编辑推送渠道".loc
            else -> "添加外部推送渠道".loc
        }

    fun performTest() {
        if (isBusy) return
        if (!draft.isEnvReadOnly) {
            val validationError = draft.validate()
            if (validationError != null) {
                statusText = validationError
                statusIsError = true
                return
            }
        }
        scope.launch {
            isTesting = true
            statusText = null
            try {
                store.testDraftChannel(s, draft).fold(
                    onSuccess = {
                        statusText = "测试推送已发送".loc
                        statusIsError = false
                    },
                    onFailure = { err ->
                        statusText = err.message ?: "发送失败".loc
                        statusIsError = true
                    },
                )
            } finally {
                isTesting = false
            }
        }
    }

    fun performSave() {
        if (isBusy || draft.isEnvReadOnly) return
        val validationError = draft.validate()
        if (validationError != null) {
            statusText = validationError
            statusIsError = true
            return
        }
        scope.launch {
            isSaving = true
            statusText = null
            try {
                val res =
                    if (!draft.existingChannel?.id.isNullOrBlank()) {
                        store.updateChannel(s, draft.existingChannel!!.id, draft)
                    } else {
                        store.createChannel(s, draft)
                    }
                res.fold(
                    onSuccess = {
                        onComplete("保存成功".loc)
                        close()
                    },
                    onFailure = { err ->
                        statusText = err.message ?: "保存失败".loc
                        statusIsError = true
                    },
                )
            } finally {
                isSaving = false
            }
        }
    }

    fun performDelete() {
        val existingId = draft.existingChannel?.id?.takeIf { it.isNotBlank() } ?: return
        if (isBusy || draft.isEnvReadOnly) return
        scope.launch {
            isDeleting = true
            statusText = null
            try {
                store.deleteChannel(s, existingId).fold(
                    onSuccess = {
                        onComplete("渠道已删除".loc)
                        close()
                    },
                    onFailure = { err ->
                        statusText = err.message ?: "删除失败".loc
                        statusIsError = true
                    },
                )
            } finally {
                isDeleting = false
            }
        }
    }

    Sheet(
        title,
        dismiss = { if (!isBusy) close() },
        trailing =
            if (draft.isEditing && !draft.isEnvReadOnly) {
                {
                    IconButton(onClick = { showDeleteConfirm = true }, enabled = !isBusy) {
                        Glyph(RI.Delete, paint.red, desc = "删除".loc)
                    }
                }
            } else null,
    ) {
        Column(Modifier.weight(1f).fillMaxWidth()) {
            ScrollBody {
                if (draft.isEnvReadOnly) {
                    Panel(color = paint.orange.copy(alpha = 0.12f)) {
                        Row(
                            Modifier.fillMaxWidth().padding(14.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            Box(
                                Modifier.clip(CircleShape)
                                    .background(paint.orange.copy(alpha = 0.2f))
                                    .padding(horizontal = 7.dp, vertical = 2.dp)
                            ) {
                                Label("环境变量".loc, 10, paint.orange, bold = true, lines = 1)
                            }
                            Label(
                                "此渠道由网关环境变量注入，配置字段为只读状态，仅支持启停开关与测试推送。".loc,
                                12,
                                paint.orange,
                            )
                        }
                    }
                }

                Heading("推送服务商".loc)
                Row(
                    Modifier.fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ExternalPushChannelType.entries.forEach { provider ->
                        val selected = draft.type == provider
                        Row(
                            Modifier.clip(CircleShape)
                                .background(
                                    if (selected) paint.accent.copy(alpha = 0.14f) else paint.card
                                )
                                .border(
                                    width = if (selected) 1.dp else 0.6.dp,
                                    color =
                                        if (selected) paint.accent.copy(alpha = 0.7f) else paint.line,
                                    shape = CircleShape,
                                )
                                .clickable(enabled = !fieldsDisabled) {
                                    draft = draft.switchType(provider)
                                    statusText = null
                                }
                                .padding(start = 5.dp, end = 10.dp, top = 5.dp, bottom = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(
                                Modifier.size(22.dp)
                                    .clip(RoundedCornerShape(6.dp))
                                    .background(provider.avatarColor),
                                contentAlignment = Alignment.Center,
                            ) {
                                Label(provider.avatarText(), 10, Color.White, bold = true, lines = 1)
                            }
                            Label(
                                provider.compactLabel(),
                                13,
                                if (selected) paint.accent else paint.ink,
                                bold = selected,
                                lines = 1,
                            )
                        }
                    }
                }

                Heading("基本配置".loc)
                Panel {
                    EditorLabeledField(
                        label = "渠道名称".loc,
                        value = draft.name,
                        placeholder = draft.type.displayName(),
                        enabled = !fieldsDisabled,
                        mono = false,
                        onChange = { draft = draft.copy(name = it) },
                    )
                    DividerLine(16)

                    if (draft.type == ExternalPushChannelType.TELEGRAM) {
                        EditorSecretField(
                            label = "Bot Token",
                            value = draft.botToken,
                            placeholder = "123456:ABC-DEF...",
                            hasStored = draft.hasStoredBotToken,
                            clearFlag = draft.clearBotToken,
                            isEnvReadOnly = draft.isEnvReadOnly,
                            isUrlModified = false,
                            enabled = !fieldsDisabled,
                            onChange = { next ->
                                draft =
                                    draft.copy(
                                        botToken = next,
                                        clearBotToken =
                                            if (next.trim().isNotEmpty()) false
                                            else draft.clearBotToken,
                                    )
                            },
                            onToggleClear = {
                                val nextClear = !draft.clearBotToken
                                draft =
                                    draft.copy(
                                        clearBotToken = nextClear,
                                        botToken = if (nextClear) "" else draft.botToken,
                                    )
                            },
                        )
                        DividerLine(16)
                        EditorLabeledField(
                            label = "Chat ID",
                            value = draft.chatID,
                            placeholder = "-1001234567890",
                            enabled = !fieldsDisabled,
                            mono = true,
                            onChange = { draft = draft.copy(chatID = it) },
                        )
                    } else {
                        val masked = draft.existingChannel?.urlMasked?.trim().orEmpty()
                        val urlPlaceholder =
                            if (draft.hasStoredURL) {
                                masked.ifEmpty { "已配置（留空不变）".loc }
                            } else {
                                draft.type.urlPlaceholder()
                            }
                        Column(
                            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Label("推送地址".loc, 12, paint.sub, bold = true)
                            if (draft.isEnvReadOnly) {
                                Label(
                                    masked.ifEmpty { "已配置（只读）".loc },
                                    13,
                                    paint.sub,
                                    mono = true,
                                    lines = 2,
                                )
                            } else {
                                Input(
                                    value = draft.url,
                                    onChange = { draft = draft.copy(url = it) },
                                    placeholder = urlPlaceholder,
                                    modifier = Modifier.fillMaxWidth(),
                                    enabled = !fieldsDisabled,
                                    font = 13,
                                    keyboard = KeyboardOptions(keyboardType = KeyboardType.Uri),
                                )
                            }
                            if (draft.hasStoredURL && !draft.isEnvReadOnly && !draft.isURLModified) {
                                Label(
                                    if (draft.type == ExternalPushChannelType.BARK) {
                                        "已配置（留空不变）；支持裸 Key 或逗号分隔多地址".loc
                                    } else {
                                        "已配置（留空不变）".loc
                                    },
                                    11,
                                    paint.sub,
                                )
                            }
                            if (draft.shouldShowURLChangedSecretWarning && !draft.isEnvReadOnly) {
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(RoundedCornerShape(9.dp))
                                        .background(paint.orange.copy(alpha = 0.12f))
                                        .padding(horizontal = 10.dp, vertical = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalAlignment = Alignment.Top,
                                ) {
                                    Glyph(RI.Warning, paint.orange, 15)
                                    Label(
                                        "检测到推送地址已变更，为防止旧凭据外泄，保存时不会沿用原密钥，请重新填写或确认清除。".loc,
                                        11,
                                        paint.orange,
                                    )
                                }
                            }
                        }
                    }

                    if (draft.type == ExternalPushChannelType.BARK) {
                        DividerLine(16)
                        EditorSecretField(
                            label = "加密密钥".loc,
                            value = draft.encryptionKey,
                            placeholder = "可选，32 字节 AES-256-GCM 密钥".loc,
                            hasStored = draft.hasStoredEncryptionKey,
                            clearFlag = draft.clearEncryptionKey,
                            isEnvReadOnly = draft.isEnvReadOnly,
                            isUrlModified = draft.isURLModified,
                            enabled = !fieldsDisabled,
                            onChange = { next ->
                                draft =
                                    draft.copy(
                                        encryptionKey = next,
                                        clearEncryptionKey =
                                            if (next.trim().isNotEmpty()) false
                                            else draft.clearEncryptionKey,
                                    )
                            },
                            onToggleClear = {
                                val nextClear = !draft.clearEncryptionKey
                                draft =
                                    draft.copy(
                                        clearEncryptionKey = nextClear,
                                        encryptionKey = if (nextClear) "" else draft.encryptionKey,
                                    )
                            },
                        )
                        DividerLine(16)
                        EditorLabeledField(
                            label = "通知分组".loc,
                            value = draft.group,
                            placeholder = "Modex",
                            enabled = !fieldsDisabled,
                            mono = false,
                            onChange = { draft = draft.copy(group = it) },
                        )
                    } else if (draft.type.usesSigningSecret) {
                        DividerLine(16)
                        EditorSecretField(
                            label = draft.type.secretFieldLabel(),
                            value = draft.secret,
                            placeholder = "可选".loc,
                            hasStored = draft.hasStoredSecret,
                            clearFlag = draft.clearSecret,
                            isEnvReadOnly = draft.isEnvReadOnly,
                            isUrlModified = draft.isURLModified,
                            enabled = !fieldsDisabled,
                            onChange = { next ->
                                draft =
                                    draft.copy(
                                        secret = next,
                                        clearSecret =
                                            if (next.trim().isNotEmpty()) false
                                            else draft.clearSecret,
                                    )
                            },
                            onToggleClear = {
                                val nextClear = !draft.clearSecret
                                draft =
                                    draft.copy(
                                        clearSecret = nextClear,
                                        secret = if (nextClear) "" else draft.secret,
                                    )
                            },
                        )
                    }

                    DividerLine(16)
                    val langOptions = ExternalPushLanguageOption.allOptions()
                    val currentLangLabel =
                        langOptions.firstOrNull { it.code == draft.lang }?.nativeName
                            ?: "跟随网关默认".loc
                    Box {
                        Line(
                            "通知语言".loc,
                            currentLangLabel,
                            end = { Glyph(RI.UnfoldMore, paint.sub, 18) },
                            click = if (fieldsDisabled) null else ({ langMenuOpen = true }),
                        )
                        DropdownMenu(
                            expanded = langMenuOpen,
                            onDismissRequest = { langMenuOpen = false },
                            containerColor = paint.card,
                        ) {
                            langOptions.forEach { option ->
                                DropdownMenuItem(
                                    text = {
                                        Label(option.nativeName, 15, bold = option.code == draft.lang)
                                    },
                                    trailingIcon =
                                        if (option.code == draft.lang) {
                                            { Glyph(RI.Check, paint.accent, 18) }
                                        } else null,
                                    onClick = {
                                        langMenuOpen = false
                                        draft = draft.copy(lang = option.code)
                                    },
                                )
                            }
                        }
                    }
                }

                if (
                    draft.type == ExternalPushChannelType.BARK ||
                        !draft.isEnvReadOnly ||
                        draft.webBaseURL.isNotBlank()
                ) {
                    Heading("展示与跳转".loc)
                    Panel {
                        if (draft.type == ExternalPushChannelType.BARK) {
                            if (!draft.isEnvReadOnly || draft.iconURL.isNotBlank()) {
                                EditorLabeledField(
                                    label = "自定义图标地址".loc,
                                    value = draft.iconURL,
                                    placeholder = "可选，留空使用默认状态图标".loc,
                                    enabled = !fieldsDisabled,
                                    mono = true,
                                    onChange = { draft = draft.copy(iconURL = it) },
                                )
                                DividerLine(16)
                            }
                            Toggle(
                                "审批自动撤回".loc,
                                draft.autoRecall,
                                "电脑或手机完成审批后自动清除过期 Bark 通知".loc,
                            ) { next ->
                                if (!fieldsDisabled) draft = draft.copy(autoRecall = next)
                            }
                            DividerLine(16)
                            Box {
                                Line(
                                    "点击跳转".loc,
                                    draft.clickMode.displayName(),
                                    end = { Glyph(RI.UnfoldMore, paint.sub, 18) },
                                    click =
                                        if (fieldsDisabled) null else ({ clickModeMenuOpen = true }),
                                )
                                DropdownMenu(
                                    expanded = clickModeMenuOpen,
                                    onDismissRequest = { clickModeMenuOpen = false },
                                    containerColor = paint.card,
                                ) {
                                    ExternalPushClickMode.entries.forEach { mode ->
                                        DropdownMenuItem(
                                            text = {
                                                Label(
                                                    mode.displayName(),
                                                    15,
                                                    bold = mode == draft.clickMode,
                                                )
                                            },
                                            trailingIcon =
                                                if (mode == draft.clickMode) {
                                                    { Glyph(RI.Check, paint.accent, 18) }
                                                } else null,
                                            onClick = {
                                                clickModeMenuOpen = false
                                                draft = draft.copy(clickMode = mode)
                                            },
                                        )
                                    }
                                }
                            }
                            if (!draft.isEnvReadOnly || draft.webBaseURL.isNotBlank()) {
                                DividerLine(16)
                            }
                        }
                        if (!draft.isEnvReadOnly || draft.webBaseURL.isNotBlank()) {
                            EditorLabeledField(
                                label = "Web 基址".loc,
                                value = draft.webBaseURL,
                                placeholder = "可选，用于通知卡片跳转链接".loc,
                                enabled = !fieldsDisabled,
                                mono = true,
                                onChange = { draft = draft.copy(webBaseURL = it) },
                            )
                        }
                    }
                }

                val selectedCount = draft.selectedEvents.size
                val totalEvents = ExternalPushEventKey.entries.size
                val eventsHeader =
                    if (selectedCount == totalEvents) {
                        "订阅事件过滤 · 已选 %d/%d（全部）".loc(selectedCount, totalEvents)
                    } else {
                        "订阅事件过滤 · 已选 %d/%d".loc(selectedCount, totalEvents)
                    }
                Heading(eventsHeader)
                Panel {
                    FlowRow(
                        Modifier.fillMaxWidth().padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        ExternalPushEventKey.entries.forEach { event ->
                            val selected = event in draft.selectedEvents
                            Row(
                                Modifier.clip(CircleShape)
                                    .background(
                                        if (selected) paint.accent.copy(alpha = 0.14f)
                                        else paint.soft
                                    )
                                    .border(
                                        width = if (selected) 1.dp else 0.6.dp,
                                        color =
                                            if (selected) paint.accent.copy(alpha = 0.65f)
                                            else paint.line,
                                        shape = CircleShape,
                                    )
                                    .clickable(enabled = !fieldsDisabled) {
                                        draft = draft.toggleEvent(event)
                                    }
                                    .padding(horizontal = 12.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                if (selected) {
                                    Glyph(RI.Check, paint.accent, 14)
                                }
                                Label(
                                    event.displayName(),
                                    12,
                                    if (selected) paint.accent else paint.sub,
                                    bold = selected,
                                    lines = 1,
                                )
                            }
                        }
                    }
                }
                Foot("至少保留 1 项订阅事件；全选时将接收网关全部推送类型。".loc)
            }
        }

        // Sticky bottom action bar
        Column(
            Modifier.fillMaxWidth()
                .background(paint.card)
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (!statusText.isNullOrBlank()) {
                val color = if (statusIsError) paint.red else paint.green
                Row(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(color.copy(alpha = 0.12f))
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Glyph(if (statusIsError) RI.Error else RI.CheckCircle, color, 16)
                    Label(statusText.orEmpty(), 12, color, bold = true)
                }
            }
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Solid(
                    text = if (isTesting) "测试中…".loc else "测试推送".loc,
                    modifier = Modifier.weight(1f),
                    enabled = !isBusy,
                    color = if (draft.isEnvReadOnly) paint.brand else paint.accent,
                    filled = draft.isEnvReadOnly,
                ) {
                    performTest()
                }
                if (!draft.isEnvReadOnly) {
                    Solid(
                        text = if (isSaving) "保存中…".loc else "保存渠道".loc,
                        modifier = Modifier.weight(1f),
                        enabled = !isBusy,
                        color = paint.brand,
                        filled = true,
                    ) {
                        performSave()
                    }
                }
            }
        }

        if (showDeleteConfirm) {
            Confirm(
                title = "确定删除该推送渠道吗？".loc,
                body = "删除后网关将停止向「%s」发送事件推送。".loc(
                    draft.existingChannel?.displayName().orEmpty()
                ),
                accept = "删除".loc,
                cancel = { showDeleteConfirm = false },
                danger = true,
            ) {
                showDeleteConfirm = false
                performDelete()
            }
        }
    }
}

@Composable
private fun EditorLabeledField(
    label: String,
    value: String,
    placeholder: String,
    enabled: Boolean,
    mono: Boolean,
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
            enabled = enabled,
            font = if (mono) 13 else 14,
            keyboard =
                if (mono) KeyboardOptions(keyboardType = KeyboardType.Uri)
                else KeyboardOptions.Default,
        )
    }
}

@Composable
private fun EditorSecretField(
    label: String,
    value: String,
    placeholder: String,
    hasStored: Boolean,
    clearFlag: Boolean,
    isEnvReadOnly: Boolean,
    isUrlModified: Boolean,
    enabled: Boolean,
    onChange: (String) -> Unit,
    onToggleClear: () -> Unit,
) {
    var reveal by remember { mutableStateOf(false) }
    val preservesStoredWhenBlank = hasStored && !clearFlag && !isUrlModified

    Column(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Label(label, 12, paint.sub, bold = true)
        if (isEnvReadOnly) {
            Label(
                if (hasStored) "已配置（只读）".loc else "未配置".loc,
                13,
                if (hasStored) paint.green else paint.sub,
            )
        } else {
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
                        value = value,
                        onValueChange = onChange,
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        enabled = enabled,
                        visualTransformation =
                            if (reveal) VisualTransformation.None
                            else PasswordVisualTransformation(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                        textStyle =
                            TextStyle(
                                color = paint.ink,
                                fontSize = 13.sp,
                                fontFamily = FontFamily.Monospace,
                            ),
                        cursorBrush = SolidColor(paint.accent),
                        decorationBox = { field ->
                            if (value.isEmpty()) {
                                Label(
                                    if (preservesStoredWhenBlank) "••••••••" else placeholder,
                                    13,
                                    paint.muted,
                                    lines = 1,
                                )
                            }
                            field()
                        },
                    )
                }
                Glyph(
                    if (reveal) RI.VisibilityOff else RI.Visibility,
                    paint.muted,
                    18,
                    desc = if (reveal) "隐藏".loc else "显示".loc,
                    modifier = Modifier.clickable { reveal = !reveal },
                )
            }
            if (hasStored) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        Modifier.clickable(enabled = enabled, onClick = onToggleClear),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Glyph(
                            if (clearFlag) RI.CheckBox else RI.CheckBoxOutlineBlank,
                            if (clearFlag) paint.orange else paint.sub,
                            16,
                        )
                        Label(
                            "清除已存密钥".loc,
                            12,
                            if (clearFlag) paint.orange else paint.sub,
                        )
                    }
                    if (preservesStoredWhenBlank && value.isBlank()) {
                        Label("已配置（留空不变）".loc, 11, paint.green, bold = true)
                    }
                }
            }
        }
    }
}
