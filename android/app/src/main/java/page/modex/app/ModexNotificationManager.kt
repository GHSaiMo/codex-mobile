package page.modex.app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings as AndroidSettings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.net.toUri
import androidx.lifecycle.viewModelScope
import java.lang.ref.WeakReference
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject

/**
 * Push notification rules model synchronized with `GET/PUT /v1/push/settings` on `cmgateway`.
 */
data class ModexPushSettings(
    val enabled: Boolean = true,
    val notifyCompleted: Boolean = true,
    val notifyApproval: Boolean = true,
    val notifyQuestion: Boolean = true,
    val notifyError: Boolean = true,
    val desktopActiveMute: Boolean = false,
    val desktopIdleSeconds: Int = 60,
    val desktopActiveMuteApprovals: Boolean = false,
    val desktopApprovalDelaySeconds: Int = 30,
    val desktopPresenceSupported: Boolean = true,
    val desktopForegroundSupported: Boolean = true,
    val muteAppPushWhenExternalActive: Boolean = false,
    val quietHoursEnabled: Boolean = false,
    val quietHoursStart: String = "23:00",
    val quietHoursEnd: String = "08:00",
    val quietHoursAllow: String = "high_risk_only",
    val quietHoursTZ: String = "",
) {
    val enabledEventCount: Int
        get() = listOf(notifyCompleted, notifyApproval, notifyQuestion, notifyError).count { it }

    fun toObj(): Obj =
        fields(
            "enabled" to enabled,
            "notify_completed" to notifyCompleted,
            "notify_approval" to notifyApproval,
            "notify_question" to notifyQuestion,
            "notify_error" to notifyError,
            "desktop_active_mute" to desktopActiveMute,
            "desktop_idle_seconds" to desktopIdleSeconds,
            "desktop_active_mute_approvals" to desktopActiveMuteApprovals,
            "desktop_approval_delay_seconds" to desktopApprovalDelaySeconds,
            "desktop_presence_supported" to desktopPresenceSupported,
            "desktop_foreground_supported" to desktopForegroundSupported,
            "mute_app_push_when_external_active" to muteAppPushWhenExternalActive,
            "quiet_hours_enabled" to quietHoursEnabled,
            "quiet_hours_start" to quietHoursStart,
            "quiet_hours_end" to quietHoursEnd,
            "quiet_hours_allow" to quietHoursAllow,
            "quiet_hours_tz" to quietHoursTZ,
        )

    companion object {
        val DEFAULT = ModexPushSettings()

        private fun Obj.boolOr(key: String, fallback: Boolean): Boolean =
            if (key in this) flag(key) else fallback

        fun fromObj(obj: Obj): ModexPushSettings {
            val rawIdle = obj.int("desktop_idle_seconds")?.toInt() ?: 60
            val rawDelay = obj.int("desktop_approval_delay_seconds")?.toInt() ?: 30
            val rawStart = obj.str("quiet_hours_start").trim().ifEmpty { "23:00" }
            val rawEnd = obj.str("quiet_hours_end").trim().ifEmpty { "08:00" }
            val rawAllow = obj.str("quiet_hours_allow").trim().lowercase()
            val normalizedAllow =
                if (rawAllow == "approvals" || rawAllow == "none") rawAllow else "high_risk_only"
            return ModexPushSettings(
                enabled = obj.boolOr("enabled", true),
                notifyCompleted = obj.boolOr("notify_completed", true),
                notifyApproval = obj.boolOr("notify_approval", true),
                notifyQuestion = obj.boolOr("notify_question", true),
                notifyError = obj.boolOr("notify_error", true),
                desktopActiveMute = obj.boolOr("desktop_active_mute", false),
                desktopIdleSeconds = rawIdle.coerceIn(10, 3600),
                desktopActiveMuteApprovals = obj.boolOr("desktop_active_mute_approvals", false),
                desktopApprovalDelaySeconds = rawDelay.coerceIn(0, 600),
                desktopPresenceSupported = obj.boolOr("desktop_presence_supported", true),
                desktopForegroundSupported = obj.boolOr("desktop_foreground_supported", true),
                muteAppPushWhenExternalActive =
                    obj.boolOr("mute_app_push_when_external_active", false),
                quietHoursEnabled = obj.boolOr("quiet_hours_enabled", false),
                quietHoursStart = rawStart,
                quietHoursEnd = rawEnd,
                quietHoursAllow = normalizedAllow,
                quietHoursTZ = obj.str("quiet_hours_tz").trim(),
            )
        }
    }
}

/**
 * Android local notification engine and gateway push settings synchronizer.
 *
 * - Creates Android `NotificationChannel`s (`modex_approval` HIGH, `modex_complete` DEFAULT,
 *   `modex_error` HIGH).
 * - Collects `mobile.snapshotUpdates`, seeding a per-device baseline without historical spam and
 *   posting local notifications on `approval`, `question`, `completed`, and `error` transitions
 *   for non-active threads.
 * - Tap intents target `MainActivity` with `EXTRA_THREAD_ID` & `EXTRA_DEVICE_ID`.
 * - Registers `POST /v1/push/register` (`platform: "android"`, `provider: "local"`) and skips
 *   host push settings sync cleanly when `!snapshot.access.full` or on `Fault.DENIED`.
 */
object ModexNotificationManager {
    const val CHANNEL_APPROVAL = "modex_approval"
    const val CHANNEL_COMPLETE = "modex_complete"
    const val CHANNEL_ERROR = "modex_error"

    private const val PREFS_NAME = "modex_push_cache"
    private const val KEY_CACHED_SETTINGS = "settings_json"
    private const val KEY_LOCAL_ENABLED = "local_enabled"
    private const val DEDUP_WINDOW_MS = 12_000L

    enum class TrackedThreadState {
        APPROVAL,
        QUESTION,
        RUNNING,
        IDLE,
        ERROR,
    }

    enum class NotificationEvent(val wireKey: String, val channelId: String) {
        APPROVAL("approval", CHANNEL_APPROVAL),
        QUESTION("question", CHANNEL_APPROVAL),
        COMPLETED("completed", CHANNEL_COMPLETE),
        ERROR("error", CHANNEL_ERROR);

        fun localizedTitle(): String =
            when (this) {
                APPROVAL -> "等待审批".loc
                QUESTION -> "等待回答".loc
                COMPLETED -> "任务已完成".loc
                ERROR -> "任务异常".loc
            }
    }

    var settings by mutableStateOf(ModexPushSettings.DEFAULT)
        private set

    var localNotificationsEnabled by mutableStateOf(true)
        private set

    var isLoadingSettings by mutableStateOf(false)
        private set

    var isSavingSettings by mutableStateOf(false)
        private set

    var settingsSupported by mutableStateOf(true)
        private set

    var settingsSyncError by mutableStateOf<String?>(null)
        private set

    var deliveryMode by mutableStateOf("local_and_external")
        private set

    var lastSettingsDeviceId by mutableStateOf<String?>(null)
        private set

    private var appContext: Context? = null
    private var cacheLoaded = false
    private var attachedMobileRef: WeakReference<Mobile>? = null
    private var collectJob: Job? = null

    private val trackedStatesByDevice = HashMap<String, Map<String, TrackedThreadState>>()
    private val seededDevices = HashSet<String>()
    private val registeredSignatures = ConcurrentHashMap<String, String>()
    private val syncedSettingsDevices = HashSet<String>()
    private val recentNotificationsMs = HashMap<String, Long>()
    private val recentHapticsMs = HashMap<String, Long>()

    fun rulesSummary(): String {
        if (!settings.enabled) return "已关闭".loc
        val count = settings.enabledEventCount
        return when (count) {
            4 -> "全部开启".loc
            0 -> "已静音".loc
            else -> "已开 %d/4".loc(count)
        }
    }

    fun isSystemNotificationEnabled(context: Context): Boolean {
        val appCtx = context.applicationContext ?: context
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted =
                ContextCompat.checkSelfPermission(appCtx, Manifest.permission.POST_NOTIFICATIONS) ==
                    PackageManager.PERMISSION_GRANTED
            if (!granted) return false
        }
        return runCatching { NotificationManagerCompat.from(appCtx).areNotificationsEnabled() }
            .getOrDefault(false)
    }

    fun openAppNotificationSettings(context: Context) {
        val appCtx = context.applicationContext ?: context
        val intent =
            Intent(AndroidSettings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(AndroidSettings.EXTRA_APP_PACKAGE, appCtx.packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        runCatching { context.startActivity(intent) }
            .onFailure {
                val fallback =
                    Intent(
                            AndroidSettings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            "package:${appCtx.packageName}".toUri(),
                        )
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                runCatching { context.startActivity(fallback) }
            }
    }

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val appCtx = context.applicationContext ?: context
        val manager =
            appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return

        val approvalChannel =
            NotificationChannel(
                    CHANNEL_APPROVAL,
                    "审批与提问提醒".loc,
                    NotificationManager.IMPORTANCE_HIGH,
                )
                .apply {
                    description = "命令执行审批、文件改动确认及交互式提问等高优先级提醒".loc
                    setShowBadge(true)
                    enableLights(true)
                    lightColor = 0xFF5151DF.toInt()
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0L, 220L, 120L, 220L)
                }

        val completeChannel =
            NotificationChannel(
                    CHANNEL_COMPLETE,
                    "任务完成提醒".loc,
                    NotificationManager.IMPORTANCE_DEFAULT,
                )
                .apply {
                    description = "Codex 完成本轮任务并回到空闲状态时推送提醒".loc
                    setShowBadge(true)
                    enableLights(false)
                }

        val errorChannel =
            NotificationChannel(
                    CHANNEL_ERROR,
                    "任务异常提醒".loc,
                    NotificationManager.IMPORTANCE_HIGH,
                )
                .apply {
                    description = "任务执行失败或发生异常中断时推送提醒".loc
                    setShowBadge(true)
                    enableLights(true)
                    lightColor = 0xFFDF3038.toInt()
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0L, 300L, 150L, 300L)
                }

        manager.createNotificationChannel(approvalChannel)
        manager.createNotificationChannel(completeChannel)
        manager.createNotificationChannel(errorChannel)
    }

    fun setLocalNotificationsEnabled(context: Context, enabled: Boolean) {
        loadCacheIfNeeded(context)
        localNotificationsEnabled = enabled
        runCatching {
            val ctx = context.applicationContext ?: context
            ctx.getSharedPreferences(PREFS_NAME, 0)
                .edit()
                .putBoolean(KEY_LOCAL_ENABLED, enabled)
                .apply()
        }
    }

    fun attach(context: Context, mobile: Mobile) {
        val appCtx = context.applicationContext ?: context
        appContext = appCtx
        loadCacheIfNeeded(appCtx)
        ensureChannels(appCtx)

        val currentAttached = attachedMobileRef?.get()
        if (currentAttached === mobile && collectJob?.isActive == true) {
            return
        }
        collectJob?.cancel()
        val ref = WeakReference(mobile)
        attachedMobileRef = ref
        collectJob =
            mobile.viewModelScope.launch {
                mobile.snapshotUpdates.collect { update ->
                    val target = ref.get() ?: return@collect
                    handleSnapshotUpdate(appCtx, target, update)
                }
            }
    }

    fun detach(mobile: Mobile) {
        if (attachedMobileRef?.get() === mobile) {
            collectJob?.cancel()
            collectJob = null
            attachedMobileRef = null
        }
    }

    internal fun handleSnapshotUpdate(context: Context, mobile: Mobile, update: SnapshotUpdate) {
        val deviceId = update.deviceId
        if (deviceId.isBlank()) return
        loadCacheIfNeeded(context)

        val visibleChats =
            update.snapshot.chats.filter { !it.flag("local") && !it.isArchived }
        val nextStates = HashMap<String, TrackedThreadState>(visibleChats.size)
        for (chat in visibleChats) {
            if (chat.id.isNotBlank()) {
                nextStates[chat.id] = classifyState(chat)
            }
        }

        // Seed baseline on first snapshot for each host without historical spam.
        if (deviceId !in seededDevices) {
            seededDevices.add(deviceId)
            trackedStatesByDevice[deviceId] = nextStates
            bootstrapGatewaySyncIfNeeded(context, mobile, update)
            return
        }

        val previousStates = trackedStatesByDevice[deviceId].orEmpty()
        trackedStatesByDevice[deviceId] = nextStates

        val isMultiHost = mobile.hosts.devices.size > 1
        val isAppActive = mobile.foreground

        for (chat in visibleChats) {
            val tid = chat.id
            if (tid.isBlank()) continue
            val prev = previousStates[tid]
            val curr = nextStates[tid] ?: TrackedThreadState.IDLE

            if (prev == TrackedThreadState.APPROVAL && curr != TrackedThreadState.APPROVAL) {
                runCatching {
                    NotificationManagerCompat.from(context)
                        .cancel(notificationId(deviceId, tid, NotificationEvent.APPROVAL))
                }
            }

            val event = detectTransition(prev, curr, chat) ?: continue

            val isCurrentlyViewing =
                isAppActive && update.activeThreadId == tid && mobile.active?.id == deviceId
            if (isCurrentlyViewing) {
                triggerForegroundHapticIfNeeded(context, deviceId, tid, event)
                continue
            }

            if (!shouldDeliverLocalNotification(context, event, deviceId)) continue
            postLocalNotification(
                context = context,
                event = event,
                chat = chat,
                deviceId = deviceId,
                deviceName = update.deviceName,
                includeHostSubtitle = isMultiHost,
            )
        }
    }

    internal fun classifyState(chat: Obj): TrackedThreadState =
        when (chat.str("state").trim().lowercase()) {
            "approval" -> TrackedThreadState.APPROVAL
            "question" -> TrackedThreadState.QUESTION
            "running" -> TrackedThreadState.RUNNING
            "error" -> TrackedThreadState.ERROR
            "idle" -> TrackedThreadState.IDLE
            else -> if (chat.flag("active")) TrackedThreadState.RUNNING else TrackedThreadState.IDLE
        }

    internal fun detectTransition(
        previous: TrackedThreadState?,
        current: TrackedThreadState,
        chat: Obj,
    ): NotificationEvent? {
        if (previous == null) {
            return when (current) {
                TrackedThreadState.APPROVAL -> NotificationEvent.APPROVAL
                TrackedThreadState.QUESTION -> NotificationEvent.QUESTION
                else -> null
            }
        }
        if (previous != TrackedThreadState.APPROVAL && current == TrackedThreadState.APPROVAL) {
            return NotificationEvent.APPROVAL
        }
        if (previous != TrackedThreadState.QUESTION && current == TrackedThreadState.QUESTION) {
            return NotificationEvent.QUESTION
        }
        if (previous != TrackedThreadState.ERROR && current == TrackedThreadState.ERROR) {
            return NotificationEvent.ERROR
        }
        if (current == TrackedThreadState.IDLE) {
            if (previous == TrackedThreadState.RUNNING) return NotificationEvent.COMPLETED
            if (
                (previous == TrackedThreadState.APPROVAL ||
                    previous == TrackedThreadState.QUESTION) && chat.flag("unread")
            ) {
                return NotificationEvent.COMPLETED
            }
        }
        return null
    }

    internal fun isWithinQuietHours(
        cfg: ModexPushSettings = settings,
        now: ZonedDateTime? = null,
    ): Boolean {
        val startMinutes = parseClockMinutes(cfg.quietHoursStart) ?: return false
        val endMinutes = parseClockMinutes(cfg.quietHoursEnd) ?: return false
        if (startMinutes == endMinutes) return false

        val zone =
            cfg.quietHoursTZ
                .trim()
                .takeIf { it.isNotEmpty() }
                ?.let { runCatching { ZoneId.of(it) }.getOrNull() }
                ?: ZoneId.systemDefault()
        val zdt = now?.withZoneSameInstant(zone) ?: ZonedDateTime.now(zone)
        val nowMinutes = zdt.hour * 60 + zdt.minute
        return if (startMinutes < endMinutes) {
            nowMinutes in startMinutes until endMinutes
        } else {
            nowMinutes >= startMinutes || nowMinutes < endMinutes
        }
    }

    internal fun parseClockMinutes(clock: String): Int? {
        val parts = clock.trim().split(':')
        if (parts.size != 2) return null
        val h = parts[0].toIntOrNull() ?: return null
        val m = parts[1].toIntOrNull() ?: return null
        if (h !in 0..23 || m !in 0..59) return null
        return h * 60 + m
    }

    private fun shouldDeliverLocalNotification(
        context: Context,
        event: NotificationEvent,
        deviceId: String,
    ): Boolean {
        if (!isSystemNotificationEnabled(context) || !localNotificationsEnabled || !settings.enabled) {
            return false
        }
        if (
            settings.muteAppPushWhenExternalActive &&
                ModexExternalPushChannelsStore.hasEnabledChannel(event, deviceId)
        ) {
            return false
        }
        val eventAllowed =
            when (event) {
                NotificationEvent.APPROVAL -> settings.notifyApproval
                NotificationEvent.QUESTION -> settings.notifyQuestion
                NotificationEvent.COMPLETED -> settings.notifyCompleted
                NotificationEvent.ERROR -> settings.notifyError
            }
        if (!eventAllowed) return false

        if (settings.quietHoursEnabled && isWithinQuietHours(settings)) {
            return when (settings.quietHoursAllow) {
                "approvals" ->
                    event == NotificationEvent.APPROVAL || event == NotificationEvent.QUESTION
                "high_risk_only" -> event == NotificationEvent.APPROVAL
                else -> false
            }
        }
        return true
    }

    private fun postLocalNotification(
        context: Context,
        event: NotificationEvent,
        chat: Obj,
        deviceId: String,
        deviceName: String,
        includeHostSubtitle: Bool = false,
    ) {
        val dedupKey = "$deviceId:${chat.id}:${event.wireKey}"
        val now = System.currentTimeMillis()
        val last = recentNotificationsMs[dedupKey]
        if (last != null && now - last < DEDUP_WINDOW_MS) return
        recentNotificationsMs[dedupKey] = now
        pruneTimestampMap(recentNotificationsMs, now)

        ensureChannels(context)

        val notifId = notificationId(deviceId, chat.id, event)
        val launchIntent =
            Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(MainActivity.EXTRA_THREAD_ID, chat.id)
                putExtra(MainActivity.EXTRA_DEVICE_ID, deviceId)
            }
        val pendingIntent =
            PendingIntent.getActivity(
                context,
                notifId,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

        val cleanTitle = chat.title.trim().ifEmpty { "对话状态已更新".loc }
        val builder =
            NotificationCompat.Builder(context, event.channelId)
                .setSmallIcon(R.drawable.launcher_mono)
                .setContentTitle(event.localizedTitle())
                .setContentText(cleanTitle)
                .setStyle(NotificationCompat.BigTextStyle().bigText(cleanTitle))
                .setAutoCancel(true)
                .setColor(0xFF5151DF.toInt())
                .setContentIntent(pendingIntent)
                .setGroup("modex.$deviceId")
                .setPriority(
                    if (event == NotificationEvent.COMPLETED) {
                        NotificationCompat.PRIORITY_DEFAULT
                    } else {
                        NotificationCompat.PRIORITY_HIGH
                    }
                )
                .setCategory(
                    if (event == NotificationEvent.ERROR) {
                        NotificationCompat.CATEGORY_ERROR
                    } else {
                        NotificationCompat.CATEGORY_MESSAGE
                    }
                )
        if (includeHostSubtitle && deviceName.isNotBlank()) {
            builder.setSubText(deviceName)
        }

        if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.POST_NOTIFICATIONS,
                ) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        try {
            NotificationManagerCompat.from(context).notify(notifId, builder.build())
        } catch (_: SecurityException) {
            // Permission may be revoked concurrently on Android 13+.
        }
    }

    private fun triggerForegroundHapticIfNeeded(
        context: Context,
        deviceId: String,
        threadId: String,
        event: NotificationEvent,
    ) {
        val key = "$deviceId:$threadId:${event.wireKey}"
        val now = System.currentTimeMillis()
        val last = recentHapticsMs[key]
        if (last != null && now - last < DEDUP_WINDOW_MS) return
        recentHapticsMs[key] = now
        pruneTimestampMap(recentHapticsMs, now)

        runCatching {
            val vibrator =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)
                        ?.defaultVibrator
                } else {
                    @Suppress("DEPRECATION")
                    context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                } ?: return
            if (!vibrator.hasVibrator()) return
            val durationMs = if (event == NotificationEvent.COMPLETED) 20L else 40L
            vibrator.vibrate(
                VibrationEffect.createOneShot(durationMs, VibrationEffect.DEFAULT_AMPLITUDE)
            )
        }
    }

    private fun pruneTimestampMap(map: HashMap<String, Long>, nowMs: Long) {
        if (map.size <= 64) return
        val it = map.entries.iterator()
        while (it.hasNext()) {
            if (nowMs - it.next().value >= 60_000L) it.remove()
        }
    }

    private fun notificationId(deviceId: String, threadId: String, event: NotificationEvent): Int {
        val raw = "modex.${event.wireKey}.$deviceId.$threadId".hashCode()
        return (raw and 0x7fffffff).coerceAtLeast(1)
    }

    private fun bootstrapGatewaySyncIfNeeded(
        context: Context,
        mobile: Mobile,
        update: SnapshotUpdate,
    ) {
        val session = mobile.session?.takeIf { it.device.id == update.deviceId } ?: return
        mobile.viewModelScope.launch {
            registerPushDevice(context, session, force = false)
            if (!update.snapshot.access.full) return@launch
            if (update.deviceId !in syncedSettingsDevices) {
                fetchPushSettings(session)
            }
            ModexExternalPushChannelsStore.refreshIfNeeded(session)
        }
    }

    // --- Gateway REST Synchronization (/v1/push/register & /v1/push/settings) ---

    suspend fun registerPushDevice(context: Context, session: Session, force: Boolean = false) {
        loadCacheIfNeeded(context)
        val effectiveEnabled = isSystemNotificationEnabled(context) && localNotificationsEnabled
        val lang = currentLanguageCode()
        val signature = "android|local|$effectiveEnabled|$lang"
        if (!force && registeredSignatures[session.device.id] == signature) return

        val payload =
            fields(
                "platform" to "android",
                "provider" to "local",
                "token_type" to "alert",
                "notifications_enabled" to effectiveEnabled,
                "lang" to lang,
            )
        try {
            val reply =
                session.api
                    .requestJson(
                        grant = session.access.version,
                        path = "push/register",
                        method = "POST",
                        body = payload,
                    )
                    .obj()
            registeredSignatures[session.device.id] = signature
            val mode = reply.str("delivery_mode")
            if (mode.isNotBlank()) deliveryMode = mode
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Best-effort sync; legacy gateways continue cleanly with local notifications.
        }
    }

    suspend fun fetchPushSettings(session: Session) {
        appContext?.let { loadCacheIfNeeded(it) }
        if (!session.snapshot.access.full) {
            // Skip host push sync cleanly when device does not have full scope.
            settingsSyncError = null
            lastSettingsDeviceId = session.device.id
            return
        }
        if (isLoadingSettings && lastSettingsDeviceId == session.device.id) return
        isLoadingSettings = true
        settingsSyncError = null
        try {
            val obj = session.requestJson("push/settings", method = "GET").obj()
            val decoded = ModexPushSettings.fromObj(obj)
            settings = decoded
            settingsSupported = true
            settingsSyncError = null
            lastSettingsDeviceId = session.device.id
            syncedSettingsDevices.add(session.device.id)
            persistCachedSettings(decoded)
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            if (e.fault == Fault.DENIED || e.fault == Fault.REJECTED) {
                settingsSupported = false
                settingsSyncError = null
                lastSettingsDeviceId = session.device.id
            } else {
                settingsSyncError = e.notice().loc
            }
        } catch (e: Exception) {
            settingsSyncError = e.notice().loc
        } finally {
            isLoadingSettings = false
        }
    }

    suspend fun updatePushSettings(
        session: Session,
        patch: Obj,
        optimistic: (ModexPushSettings) -> ModexPushSettings,
    ) {
        val previous = settings
        val updatedLocal = optimistic(previous)
        settings = updatedLocal
        persistCachedSettings(updatedLocal)
        settingsSyncError = null

        if (!session.snapshot.access.full || !settingsSupported) return
        isSavingSettings = true
        try {
            val obj = session.requestJson("push/settings", method = "PUT", body = patch).obj()
            if (obj.isNotEmpty()) {
                val decoded = ModexPushSettings.fromObj(obj)
                settings = decoded
                persistCachedSettings(decoded)
            }
            settingsSupported = true
            settingsSyncError = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            if (e.fault == Fault.DENIED || e.fault == Fault.REJECTED) {
                settingsSupported = false
                settingsSyncError = null
            } else {
                settings = previous
                persistCachedSettings(previous)
                settingsSyncError = e.notice().loc
            }
        } catch (e: Exception) {
            settings = previous
            persistCachedSettings(previous)
            settingsSyncError = e.notice().loc
        } finally {
            isSavingSettings = false
        }
    }

    suspend fun sendTestPush(session: Session): Result<Unit> {
        if (!session.snapshot.access.full) {
            return Result.failure(GatewayException(Fault.DENIED))
        }
        return try {
            session.requestJson("push/test", method = "POST", body = Empty, timeoutSec = 20L)
            Result.success(Unit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.failure(e)
        }
    }

    private fun currentLanguageCode(): String =
        when (L10n.currentLang) {
            L10n.AppLang.ZH -> "zh"
            L10n.AppLang.ZH_HANT -> "zh-Hant"
            L10n.AppLang.JA -> "ja"
            L10n.AppLang.EN,
            L10n.AppLang.SYSTEM -> "en"
        }

    private fun loadCacheIfNeeded(context: Context) {
        if (cacheLoaded) return
        cacheLoaded = true
        val ctx = context.applicationContext ?: context
        appContext = ctx
        runCatching {
            val sp = ctx.getSharedPreferences(PREFS_NAME, 0)
            localNotificationsEnabled = sp.getBoolean(KEY_LOCAL_ENABLED, true)
            val raw = sp.getString(KEY_CACHED_SETTINGS, null)
            if (!raw.isNullOrBlank()) {
                val obj = Json.parseToJsonElement(raw).jsonObject
                settings = ModexPushSettings.fromObj(obj)
            }
        }
    }

    private fun persistCachedSettings(value: ModexPushSettings) {
        val ctx = appContext ?: return
        runCatching {
            ctx.getSharedPreferences(PREFS_NAME, 0)
                .edit()
                .putString(KEY_CACHED_SETTINGS, value.toObj().toString())
                .apply()
        }
    }
}

private typealias Bool = Boolean
