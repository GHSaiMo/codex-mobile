package page.modex.app

import android.Manifest
import android.app.Activity
import android.app.TimePickerDialog
import android.content.ContextWrapper
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import java.time.ZoneId
import java.util.Locale
import kotlinx.coroutines.launch

private val presetDesktopIdleSeconds = listOf(30, 60, 120, 300, 600)
private val presetApprovalDelaySeconds = listOf(15, 30, 60, 120, 300)

private fun desktopIdleLabel(seconds: Int): String =
    when (seconds) {
        30 -> "30 秒".loc
        60 -> "1 分钟".loc
        120 -> "2 分钟".loc
        300 -> "5 分钟".loc
        600 -> "10 分钟".loc
        else ->
            if (seconds >= 60 && seconds % 60 == 0) "%d 分钟".loc(seconds / 60)
            else "%d 秒".loc(seconds)
    }

internal fun approvalDelaySummaryLabel(seconds: Int): String =
    when (seconds) {
        15 -> "15 秒后补推".loc
        30 -> "30 秒后补推".loc
        60 -> "1 分钟后补推".loc
        120 -> "2 分钟后补推".loc
        300 -> "5 分钟后补推".loc
        else ->
            if (seconds >= 60 && seconds % 60 == 0) "%d 分钟后补推".loc(seconds / 60)
            else "%d 秒后补推".loc(seconds)
    }

/**
 * Reusable system notification permission row for both top-level `Settings` and
 * `NotificationSettingsSheet`. Requests `POST_NOTIFICATIONS` on API 33+ or directs the user to
 * Android's App Notification Settings when previously denied or on API < 33.
 */
@Composable
fun SystemNotificationPermissionRow(
    s: Session,
    onPermissionChanged: (Boolean) -> Unit = {},
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val owner = LocalLifecycleOwner.current

    val activity =
        remember(context) {
            generateSequence(context) { current ->
                    (current as? ContextWrapper)?.baseContext?.takeIf { it !== current }
                }
                .filterIsInstance<Activity>()
                .firstOrNull()
        }

    var granted by remember { mutableStateOf(ModexNotificationManager.isSystemNotificationEnabled(context)) }
    var askedOnce by remember { mutableStateOf(false) }

    val permissionLauncher =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
            askedOnce = true
            val effective = ok && ModexNotificationManager.isSystemNotificationEnabled(context)
            granted = effective
            onPermissionChanged(effective)
            if (effective) {
                ModexNotificationManager.ensureChannels(context)
                scope.launch {
                    ModexNotificationManager.registerPushDevice(context, s, force = true)
                }
            }
        }

    DisposableEffect(owner, context) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                val now = ModexNotificationManager.isSystemNotificationEnabled(context)
                if (now != granted) {
                    granted = now
                    onPermissionChanged(now)
                    scope.launch {
                        ModexNotificationManager.registerPushDevice(context, s, force = true)
                    }
                }
            }
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }

    if (granted) {
        Line(
            "系统通知权限".loc,
            end = {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Glyph(RI.CheckCircle, paint.green, 16)
                    Label("已开启".loc, 14, paint.sub)
                }
            },
        ) {
            ModexNotificationManager.openAppNotificationSettings(context)
        }
    } else {
        val canRequestRuntime =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                (!askedOnce ||
                    activity?.shouldShowRequestPermissionRationale(
                        Manifest.permission.POST_NOTIFICATIONS
                    ) == true)
        Line(
            if (canRequestRuntime) "开启系统通知权限".loc else "系统通知权限".loc,
            if (canRequestRuntime) "前往授权".loc else "前往系统设置开启".loc,
            detailTint = paint.accent,
        ) {
            if (canRequestRuntime && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                permissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            } else {
                ModexNotificationManager.openAppNotificationSettings(context)
            }
        }
    }
}

@Composable
fun NotificationSettingsSheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val manager = ModexNotificationManager
    val channelsStore = ModexExternalPushChannelsStore

    var subpage by remember { mutableStateOf("") }
    var idleMenuOpen by remember { mutableStateOf(false) }
    var allowMenuOpen by remember { mutableStateOf(false) }
    var pickTimeField by remember { mutableStateOf("") } // "start" or "end"

    LaunchedEffect(s.device.id, s.snapshot.access.full) {
        manager.attach(context, s.mobile)
        launch { manager.registerPushDevice(context, s, force = false) }
        if (s.snapshot.access.full) {
            launch { manager.fetchPushSettings(s) }
            launch { channelsStore.refreshIfNeeded(s) }
        }
    }

    val cfg = manager.settings
    val isFullScope = s.snapshot.access.full
    val effectiveIdle = cfg.desktopIdleSeconds.takeIf { it > 0 } ?: 60
    val idleOptions =
        if (effectiveIdle in presetDesktopIdleSeconds) presetDesktopIdleSeconds
        else (presetDesktopIdleSeconds + effectiveIdle).sorted()
    val desktopMuteUnsupported = !cfg.desktopPresenceSupported
    val currentApprovalStrategySummary =
        when {
            !cfg.desktopActiveMuteApprovals -> "立即提醒".loc
            cfg.desktopApprovalDelaySeconds <= 0 -> "始终静默".loc
            else -> approvalDelaySummaryLabel(cfg.desktopApprovalDelaySeconds)
        }
    val quietAllowLabel =
        when (cfg.quietHoursAllow) {
            "approvals" -> "放行所有待审批".loc
            "none" -> "全部静音".loc
            else -> "仅放行高危审批".loc
        }
    val activeTz = cfg.quietHoursTZ.ifBlank { ZoneId.systemDefault().id }

    fun updateSettings(patch: Obj, optimistic: (ModexPushSettings) -> ModexPushSettings) {
        scope.launch { manager.updatePushSettings(s, patch, optimistic) }
    }

    Sheet("提醒规则与免打扰".loc, close) {
        ScrollBody {
            if (!isFullScope) {
                Panel {
                    Row(
                        Modifier.fillMaxWidth().padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Glyph(RI.Lock, paint.orange, 18)
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Label("仅作用于本机提醒".loc, 14, bold = true)
                            Label(
                                "当前设备未获得全部对话授权，已跳过主机端推送规则同步；可在电脑网关扩大权限后同步外部渠道与免打扰规则。".loc,
                                12,
                                paint.sub,
                            )
                        }
                    }
                }
            } else if (!manager.settingsSupported) {
                Panel {
                    Row(
                        Modifier.fillMaxWidth().padding(14.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Glyph(RI.Warning, paint.orange, 18)
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Label("网关版本暂不支持推送规则同步".loc, 14, bold = true)
                            Label(
                                "以下规则当前仅作用于本机通知；升级电脑端 Modex 网关后将自动同步并启用后台外部推送。".loc,
                                12,
                                paint.sub,
                            )
                        }
                    }
                }
            }

            Heading("提醒总开关".loc)
            Panel {
                SystemNotificationPermissionRow(s)
                DividerLine(16)
                Toggle(
                    "启用通知与提醒".loc,
                    cfg.enabled,
                    "控制本机状态变化提醒与电脑端网关外部推送的总开关".loc,
                ) { next ->
                    updateSettings(fields("enabled" to next)) { it.copy(enabled = next) }
                }
                DividerLine(16)
                Toggle(
                    "本机通知提醒".loc,
                    manager.localNotificationsEnabled,
                    "通过 Android 本地通知渠道提醒审批、提问、完成与异常事件".loc,
                ) { next ->
                    manager.setLocalNotificationsEnabled(context, next)
                    scope.launch { manager.registerPushDevice(context, s, force = true) }
                }
                DividerLine(16)
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Glyph(RI.NotificationsActive, paint.teal, 18)
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Label("本机通知 + 外部推送渠道立即可用".loc, 13, paint.ink, bold = true)
                        Label(
                            "支持 Android 本机状态变化提醒与 Bark、飞书、钉钉、Telegram、Discord、Slack、Webhook 7 大外部推送渠道，配对网关后即刻生效。".loc,
                            12,
                            paint.sub,
                        )
                    }
                }
            }
            if (!manager.settingsSyncError.isNullOrBlank()) {
                Label(
                    manager.settingsSyncError.orEmpty(),
                    12,
                    paint.red,
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                )
            }

            if (cfg.enabled) {
                Heading("事件提醒".loc)
                Panel {
                    Toggle(
                        "任务完成".loc,
                        cfg.notifyCompleted,
                        "Codex 完成本轮执行并回到空闲状态时提醒".loc,
                    ) { next ->
                        updateSettings(fields("notify_completed" to next)) {
                            it.copy(notifyCompleted = next)
                        }
                    }
                    DividerLine(16)
                    Toggle(
                        "等待审批".loc,
                        cfg.notifyApproval,
                        "命令执行或文件修改需要确认时立即提醒".loc,
                    ) { next ->
                        updateSettings(fields("notify_approval" to next)) {
                            it.copy(notifyApproval = next)
                        }
                    }
                    DividerLine(16)
                    Toggle(
                        "等待回答".loc,
                        cfg.notifyQuestion,
                        "Codex 发起交互式提问等待补充说明时提醒".loc,
                    ) { next ->
                        updateSettings(fields("notify_question" to next)) {
                            it.copy(notifyQuestion = next)
                        }
                    }
                    DividerLine(16)
                    Toggle(
                        "任务异常".loc,
                        cfg.notifyError,
                        "任务执行失败或出现系统错误时立即提醒".loc,
                    ) { next ->
                        updateSettings(fields("notify_error" to next)) {
                            it.copy(notifyError = next)
                        }
                    }
                }
                Foot("以上规则与电脑端网关实时同步，同时控制本机通知与已配置的外部推送渠道。".loc)

                Heading("电脑在席静音".loc)
                Panel {
                    Toggle(
                        "电脑端活跃时静音".loc,
                        cfg.desktopActiveMute,
                        "检测到人在电脑前操作时暂停推送，锁屏或离席后自动恢复".loc,
                    ) { next ->
                        if (desktopMuteUnsupported && next) return@Toggle
                        updateSettings(fields("desktop_active_mute" to next)) {
                            it.copy(desktopActiveMute = next)
                        }
                    }
                    if (cfg.desktopActiveMute) {
                        DividerLine(16)
                        Box {
                            Line(
                                "空闲判定阈值".loc,
                                desktopIdleLabel(effectiveIdle),
                                end = { Glyph(RI.UnfoldMore, paint.sub, 18) },
                            ) {
                                idleMenuOpen = true
                            }
                            DropdownMenu(
                                expanded = idleMenuOpen,
                                onDismissRequest = { idleMenuOpen = false },
                                containerColor = paint.card,
                            ) {
                                idleOptions.forEach { seconds ->
                                    DropdownMenuItem(
                                        text = {
                                            Label(
                                                desktopIdleLabel(seconds),
                                                15,
                                                bold = seconds == effectiveIdle,
                                            )
                                        },
                                        trailingIcon =
                                            if (seconds == effectiveIdle) {
                                                { Glyph(RI.Check, paint.accent, 18) }
                                            } else null,
                                        onClick = {
                                            idleMenuOpen = false
                                            updateSettings(
                                                fields("desktop_idle_seconds" to seconds)
                                            ) {
                                                it.copy(desktopIdleSeconds = seconds)
                                            }
                                        },
                                    )
                                }
                            }
                        }
                        DividerLine(16)
                        if (cfg.desktopForegroundSupported) {
                            Line(
                                "在席待审批延迟".loc,
                                currentApprovalStrategySummary,
                                sub = "仅 Codex 桌面端位于前台时暂缓，切离窗口或锁屏立即补推".loc,
                            ) {
                                subpage = "approvalStrategy"
                            }
                        } else {
                            Toggle(
                                "待审批也一起静音".loc,
                                cfg.desktopActiveMuteApprovals,
                                "开启后在席期间全部静音；关闭则仍会实时推送审批请求".loc,
                            ) { next ->
                                updateSettings(fields("desktop_active_mute_approvals" to next)) {
                                    it.copy(desktopActiveMuteApprovals = next)
                                }
                            }
                        }
                    }
                }
                Foot(
                    when {
                        desktopMuteUnsupported ->
                            "当前宿主机（如无头 Linux 服务器）不支持桌面活跃检测，将始终保持正常推送。".loc
                        cfg.desktopForegroundSupported ->
                            "电脑未锁屏且有键鼠操作时自动静音；待审批仅在 Codex 桌面端位于最前台时暂缓，超时未批、切离窗口或锁屏将立即补推。".loc
                        else -> "电脑未锁屏且最近有键鼠操作时自动静音；锁屏或离开超过空闲阈值后自动恢复。".loc
                    }
                )

                Heading("勿扰时段".loc)
                Panel {
                    Toggle(
                        "勿扰时段".loc,
                        cfg.quietHoursEnabled,
                        "指定时段内静音通知（同时覆盖本机与外部推送渠道）".loc,
                    ) { next ->
                        val tz = ZoneId.systemDefault().id
                        updateSettings(
                            fields("quiet_hours_enabled" to next, "quiet_hours_tz" to tz)
                        ) {
                            it.copy(quietHoursEnabled = next, quietHoursTZ = tz)
                        }
                    }
                    if (cfg.quietHoursEnabled) {
                        DividerLine(16)
                        Line("开始时间".loc, cfg.quietHoursStart, icon = RI.Schedule) {
                            pickTimeField = "start"
                        }
                        DividerLine(16)
                        Line("结束时间".loc, cfg.quietHoursEnd, icon = RI.Schedule) {
                            pickTimeField = "end"
                        }
                        DividerLine(16)
                        Box {
                            Line(
                                "勿扰期间放行策略".loc,
                                quietAllowLabel,
                                end = { Glyph(RI.UnfoldMore, paint.sub, 18) },
                            ) {
                                allowMenuOpen = true
                            }
                            DropdownMenu(
                                expanded = allowMenuOpen,
                                onDismissRequest = { allowMenuOpen = false },
                                containerColor = paint.card,
                            ) {
                                listOf(
                                        "high_risk_only" to "仅放行高危审批".loc,
                                        "approvals" to "放行所有待审批".loc,
                                        "none" to "全部静音".loc,
                                    )
                                    .forEach { (key, label) ->
                                        DropdownMenuItem(
                                            text = {
                                                Label(label, 15, bold = key == cfg.quietHoursAllow)
                                            },
                                            trailingIcon =
                                                if (key == cfg.quietHoursAllow) {
                                                    { Glyph(RI.Check, paint.accent, 18) }
                                                } else null,
                                            onClick = {
                                                allowMenuOpen = false
                                                val tz = ZoneId.systemDefault().id
                                                updateSettings(
                                                    fields(
                                                        "quiet_hours_allow" to key,
                                                        "quiet_hours_tz" to tz,
                                                    )
                                                ) {
                                                    it.copy(
                                                        quietHoursAllow = key,
                                                        quietHoursTZ = tz,
                                                    )
                                                }
                                            },
                                        )
                                    }
                            }
                        }
                        DividerLine(16)
                        Line("生效时区".loc, activeTz)
                    }
                }
                Foot("支持跨午夜时段（如 23:00 至 08:00），自动按当前设备时区生效；审批完成后的自动撤回指令不受勿扰影响。".loc)

                Heading("外部推送".loc)
                Panel {
                    val summary = channelsStore.entrySummary()
                    Line(
                        "外部推送渠道".loc,
                        sub = "Bark、飞书、钉钉、Telegram、Discord、Slack 与 Webhook".loc,
                        end = {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                if (summary.isNotBlank()) {
                                    val badgeColor =
                                        if (channelsStore.isSupported) paint.accent else paint.orange
                                    Box(
                                        Modifier.clip(CircleShape)
                                            .background(badgeColor.copy(alpha = 0.12f))
                                            .padding(horizontal = 8.dp, vertical = 3.dp)
                                    ) {
                                        Label(summary, 11, badgeColor, bold = true, lines = 1)
                                    }
                                }
                                Glyph(RI.ChevronRight, paint.muted, 18)
                            }
                        },
                    ) {
                        subpage = "externalChannels"
                    }
                    DividerLine(16)
                    Toggle(
                        "外部渠道启用时静音 App 通知".loc,
                        cfg.muteAppPushWhenExternalActive,
                        "当存在匹配当前事件的已启用外部推送渠道时，暂停本机通知以避免重复打扰".loc,
                    ) { next ->
                        updateSettings(fields("mute_app_push_when_external_active" to next)) {
                            it.copy(muteAppPushWhenExternalActive = next)
                        }
                    }
                }
                Foot("外部渠道凭据以 0600 权限保存在电脑端网关，支持后台全天候实时推送。".loc)
            }
        }

        if (pickTimeField.isNotEmpty()) {
            val isStart = pickTimeField == "start"
            val raw = if (isStart) cfg.quietHoursStart else cfg.quietHoursEnd
            val parts = raw.split(':')
            val initH = parts.getOrNull(0)?.toIntOrNull()?.coerceIn(0, 23) ?: if (isStart) 23 else 8
            val initM = parts.getOrNull(1)?.toIntOrNull()?.coerceIn(0, 59) ?: 0
            DisposableEffect(context, pickTimeField) {
                val dialog =
                    TimePickerDialog(
                        context,
                        { _, hour, minute ->
                            val formatted =
                                String.format(Locale.US, "%02d:%02d", hour, minute)
                            val tz = ZoneId.systemDefault().id
                            if (isStart) {
                                updateSettings(
                                    fields("quiet_hours_start" to formatted, "quiet_hours_tz" to tz)
                                ) {
                                    it.copy(quietHoursStart = formatted, quietHoursTZ = tz)
                                }
                            } else {
                                updateSettings(
                                    fields("quiet_hours_end" to formatted, "quiet_hours_tz" to tz)
                                ) {
                                    it.copy(quietHoursEnd = formatted, quietHoursTZ = tz)
                                }
                            }
                        },
                        initH,
                        initM,
                        true,
                    )
                dialog.setOnDismissListener { pickTimeField = "" }
                dialog.show()
                onDispose { dialog.dismiss() }
            }
        }

        when (subpage) {
            "approvalStrategy" -> DesktopApprovalStrategySheet(s) { subpage = "" }
            "externalChannels" -> ExternalPushChannelsSheet(s) { subpage = "" }
        }
    }
}

private data class ApprovalStrategyOption(
    val id: String,
    val muteApprovals: Boolean,
    val delaySeconds: Int?,
    val title: String,
    val subtitle: String,
    val recommended: Boolean = false,
)

@Composable
private fun DesktopApprovalStrategySheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val scope = rememberCoroutineScope()
    val manager = ModexNotificationManager
    val cfg = manager.settings

    val options = buildList {
        add(
            ApprovalStrategyOption(
                id = "immediate",
                muteApprovals = false,
                delaySeconds = null,
                title = "立即提醒".loc,
                subtitle = "在电脑前也照常实时推送审批与提问，零延迟".loc,
            )
        )
        add(
            ApprovalStrategyOption(
                id = "delay_15",
                muteApprovals = true,
                delaySeconds = 15,
                title = "15 秒后补推".loc,
                subtitle = "适合盯着屏幕快速确认，15 秒未处理即通知手机".loc,
            )
        )
        add(
            ApprovalStrategyOption(
                id = "delay_30",
                muteApprovals = true,
                delaySeconds = 30,
                title = "30 秒后补推".loc,
                subtitle = "足够读完命令并点击允许，漏看半分钟内兜底提醒".loc,
                recommended = true,
            )
        )
        add(
            ApprovalStrategyOption(
                id = "delay_60",
                muteApprovals = true,
                delaySeconds = 60,
                title = "1 分钟后补推".loc,
                subtitle = "适合细看代码改动或审阅长命令后再审批".loc,
            )
        )
        add(
            ApprovalStrategyOption(
                id = "delay_120",
                muteApprovals = true,
                delaySeconds = 120,
                title = "2 分钟后补推".loc,
                subtitle = "允许短暂切去查资料，减少短时打断".loc,
            )
        )
        add(
            ApprovalStrategyOption(
                id = "delay_300",
                muteApprovals = true,
                delaySeconds = 300,
                title = "5 分钟后补推".loc,
                subtitle = "深度专注模式，仅在长时间未处理时兜底提醒".loc,
            )
        )
        val curDelay = cfg.desktopApprovalDelaySeconds
        if (cfg.desktopActiveMuteApprovals && curDelay > 0 && curDelay !in presetApprovalDelaySeconds) {
            add(
                ApprovalStrategyOption(
                    id = "delay_custom_$curDelay",
                    muteApprovals = true,
                    delaySeconds = curDelay,
                    title = approvalDelaySummaryLabel(curDelay),
                    subtitle = "来自宿主机自定义配置的延时补推间隔".loc,
                )
            )
        }
        add(
            ApprovalStrategyOption(
                id = "always_mute",
                muteApprovals = true,
                delaySeconds = 0,
                title = "始终静默（不补推）".loc,
                subtitle = "在席期间不补推审批，仅锁屏或离席后恢复提醒".loc,
            )
        )
    }

    fun isSelected(opt: ApprovalStrategyOption): Boolean {
        if (!opt.muteApprovals) return !cfg.desktopActiveMuteApprovals
        return cfg.desktopActiveMuteApprovals && opt.delaySeconds == cfg.desktopApprovalDelaySeconds
    }

    Sheet("在席待审批延迟".loc, close) {
        ScrollBody {
            Heading("延时补推间隔".loc)
            Panel {
                options.forEachIndexed { idx, opt ->
                    if (idx > 0) DividerLine(16)
                    val selected = isSelected(opt)
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable {
                                val patch =
                                    if (opt.delaySeconds != null) {
                                        fields(
                                            "desktop_active_mute_approvals" to opt.muteApprovals,
                                            "desktop_approval_delay_seconds" to opt.delaySeconds,
                                        )
                                    } else {
                                        fields("desktop_active_mute_approvals" to opt.muteApprovals)
                                    }
                                scope.launch {
                                    manager.updatePushSettings(s, patch) { prev ->
                                        prev.copy(
                                            desktopActiveMuteApprovals = opt.muteApprovals,
                                            desktopApprovalDelaySeconds =
                                                opt.delaySeconds ?: prev.desktopApprovalDelaySeconds,
                                        )
                                    }
                                }
                            }
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Label(opt.title, 15, bold = selected)
                                if (opt.recommended) {
                                    Box(
                                        Modifier.clip(CircleShape)
                                            .background(paint.accent.copy(alpha = 0.12f))
                                            .padding(horizontal = 6.dp, vertical = 2.dp)
                                    ) {
                                        Label("推荐".loc, 10, paint.accent, bold = true, lines = 1)
                                    }
                                }
                            }
                            Label(opt.subtitle, 12, paint.sub)
                        }
                        if (selected) {
                            Glyph(RI.Check, paint.accent, 20)
                        }
                    }
                }
            }
            Foot(
                manager.settingsSyncError
                    ?: "仅在 Codex 桌面端位于最前台时暂缓推送；若在电脑端完成审批则静默取消，若切离窗口、锁屏或离开电脑则立即补推，绝不漏批。".loc
            )
        }
    }
}
