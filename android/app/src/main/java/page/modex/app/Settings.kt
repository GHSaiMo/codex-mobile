package page.modex.app

import android.widget.Toast
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Logout
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private data class SettingsSearchEntry(
    val id: String,
    val title: String,
    val section: String,
    val keywords: String,
)

private fun appLangLabel(lang: L10n.AppLang): String =
    when (lang) {
        L10n.AppLang.SYSTEM -> "跟随系统".loc
        L10n.AppLang.ZH -> "简体中文"
        L10n.AppLang.ZH_HANT -> "繁體中文"
        L10n.AppLang.EN -> "English"
        L10n.AppLang.JA -> "日本語"
    }

private fun sortOrderLabel(key: String): String =
    when (key) {
        "created" -> "创建时间".loc
        else -> "最近活跃".loc
    }

private fun defaultNewTargetLabel(key: String): String =
    when (key) {
        "lastProject" -> "记住上次工作区".loc
        "independent" -> "直接开始独立会话".loc
        else -> "每次选择工作区".loc
    }

private fun defaultNewTargetSubtitle(key: String): String =
    when (key) {
        "lastProject" -> "自动沿用最近一次新建会话所使用的工作区。".loc
        "independent" -> "跳过项目选择，直接发起独立对话。".loc
        else -> "轻点「+」时打开工作区列表选择项目。".loc
    }

@Composable
fun Settings(s: Session, dismiss: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val p = s.prefs
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var searchQuery by remember { mutableStateOf("") }
    var page by remember { mutableStateOf("") }
    var showUnpairDialog by remember { mutableStateOf(false) }
    var showClearCacheDialog by remember { mutableStateOf(false) }
    var showAppUpdateDialog by remember { mutableStateOf(false) }
    var langMenuOpen by remember { mutableStateOf(false) }
    var fontScaleMenuOpen by remember { mutableStateOf(false) }
    var localCacheBytes by remember { mutableStateOf<Long?>(null) }
    var activeTransport by remember(s.device.id) { mutableStateOf(s.api.lastActiveTransport()) }
    val appUpdateState by AppUpdateInstaller.state.collectAsState()
    val installedVersion = remember(context) { AppUpdateInstaller.getInstalledVersionName(context) }

    val openAppUpdateDialog: () -> Unit = {
        showAppUpdateDialog = true
        when (val current = appUpdateState) {
            is AppUpdateState.Checking,
            is AppUpdateState.Available,
            is AppUpdateState.Downloading,
            is AppUpdateState.ReadyToInstall,
            is AppUpdateState.NeedsInstallPermission -> Unit
            is AppUpdateState.Error -> {
                if (current.release == null) {
                    AppUpdateInstaller.checkNow(context, silent = false)
                }
            }
            else -> {
                AppUpdateInstaller.checkNow(context, silent = false)
            }
        }
    }

    val close = { page = "" }

    LaunchedEffect(s.mobile, s.device.id, s.snapshot.access.full) {
        ModexNotificationManager.attach(context, s.mobile)
        activeTransport = s.api.lastActiveTransport()
        localCacheBytes = ModexCache.totalDiskUsageBytes()
        launch { ModexNotificationManager.registerPushDevice(context, s, force = false) }
        if (s.snapshot.access.full) {
            launch { ModexNotificationManager.fetchPushSettings(s) }
            launch { ModexExternalPushChannelsStore.refreshIfNeeded(s) }
        }
    }

    val homeIsDefault =
        p.text("grouping", "不分组") == "不分组" &&
            p.sortOrder == "updated" &&
            !p.bool("statusBar", false) &&
            p.bool("branches", true) &&
            !p.hostTitle &&
            !p.bool("projectTap", false) &&
            p.paceCursor &&
            !p.floatingNewChat &&
            p.defaultNewTarget == "ask"
    val homeSummary = if (homeIsDefault) "默认".loc else "自定义".loc

    val chatIsDefault =
        p.text("tools", "单行摘要") == "单行摘要" &&
            p.showContext &&
            p.bool("time", true) &&
            UserBubbleStyle.fromKey(p.userBubbleStyle) == UserBubbleStyle.INDIGO &&
            p.launchpad
    val chatSummary = if (chatIsDefault) "默认".loc else "自定义".loc

    val inputIsDefault =
        p.text("delivery", "追加到本轮") == "追加到本轮" &&
            p.floatingComposer &&
            !p.glassAttachmentPopover &&
            p.autofocus &&
            p.slash &&
            !p.confirmBeforeStop &&
            !p.voiceEnabled
    val inputSummary = if (inputIsDefault) "默认".loc else "自定义".loc

    // Network status badge calculation matching iOS MobileSettings.networkStatusPresentation
    val latestDev = latestDeviceFor(s.device)
    val effectiveTransport = activeTransport ?: s.api.lastActiveTransport()
    val (netDotColor, netStatusText, netTextColor) =
        when {
            s.isDemo -> Triple(paint.accent, "离线演示".loc, paint.accent)
            s.snapshot.access.changed -> Triple(paint.orange, "账号已切换".loc, paint.orange)
            !s.snapshot.connected -> Triple(paint.orange, "桌面未就绪".loc, paint.orange)
            effectiveTransport != null -> {
                val kindLabel =
                    if (effectiveTransport.isLan) "局域网 TLS".loc else "E2EE 中继".loc
                val msLabel =
                    if (effectiveTransport.rttMs > 0) " · ${effectiveTransport.rttMs}ms" else ""
                Triple(paint.green, "$kindLabel$msLabel", paint.sub)
            }
            s.snapshot.connected -> {
                val fallback =
                    if (latestDev.host.addresses.any(Host::lan)) "局域网 TLS".loc
                    else "E2EE 中继".loc
                Triple(paint.green, fallback, paint.sub)
            }
            else -> Triple(paint.sub, "等待连接".loc, paint.sub)
        }

    val hostCount = s.mobile.hosts.devices.size
    val currentAppLang = L10n.AppLang.fromPref(p.appLanguage)
    val currentFontScale = FontSizeScale.fromKey(p.fontSizeScale)

    val allSearchEntries =
        remember(activeLang, s.access.full, s.isDemo) {
            buildList {
                if (s.isDemo) {
                    add(
                        SettingsSearchEntry(
                            "exitDemo",
                            "退出离线演示".loc,
                            "离线演示模式".loc,
                            "demo exit offline leave pair connect computer 退出 离线 演示 体验 连接电脑",
                        )
                    )
                } else {
                    add(
                        SettingsSearchEntry(
                            "hosts",
                            "已配对主机".loc,
                            "设备配对".loc,
                            "hosts pair device id switch add rename remove 主机 配对 设备 切换 添加 重命名",
                        )
                    )
                    add(
                        SettingsSearchEntry(
                            "unpair",
                            "解除设备配对".loc,
                            "设备配对".loc,
                            "unpair disconnect remove host 解除 配对 断开 移除",
                        )
                    )
                }
                add(
                    SettingsSearchEntry(
                        "network",
                        "连接状态与网络诊断".loc,
                        "网络".loc,
                        "network status ping rtt lan tls e2ee relay vpn wifi cellular diagnostics probe reconnect export fingerprint cert pin 网络 诊断 连接 局域网 中继 延迟 测速 重连 导出 证书 指纹",
                    )
                )
                if (s.access.full) {
                    add(
                        SettingsSearchEntry(
                            "models",
                            "可用模型与首选模型".loc,
                            "模型".loc,
                            "model favorite primary secondary effort reasoning speed 模型 首选 次选 推理 强度 速度",
                        )
                    )
                    add(
                        SettingsSearchEntry(
                            "board",
                            "工具与任务看板".loc,
                            "扩展与能力".loc,
                            "mcp skills plugins schedules tasks terminal reload 看板 工具 技能 插件 定时 任务 终端",
                        )
                    )
                    add(
                        SettingsSearchEntry(
                            "memory",
                            "全局记忆".loc,
                            "扩展与能力".loc,
                            "memory agent auto remember 记忆 自动记忆",
                        )
                    )
                    add(
                        SettingsSearchEntry(
                            "hooks",
                            "生命周期 Hooks".loc,
                            "扩展与能力".loc,
                            "hooks lifecycle 钩子 生命周期",
                        )
                    )
                }
                add(
                    SettingsSearchEntry(
                        "notifications",
                        "提醒规则与免打扰".loc,
                        "通知与提醒".loc,
                        "notification push alert quiet hours dnd desktop mute approval question completed error 通知 提醒 推送 免打扰 勿扰 审批 回答 完成 异常 静音",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "pushChannels",
                        "外部推送渠道".loc,
                        "通知与提醒".loc,
                        "external push channel bark feishu dingtalk telegram discord slack webhook test 外部 推送 渠道 飞书 钉钉 机器人 回调 测试",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "theme",
                        "外观模式".loc,
                        "外观与界面".loc,
                        "theme dark light system appearance 外观 深色 浅色 跟随系统 主题",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "language",
                        "应用语言".loc,
                        "外观与界面".loc,
                        "language locale chinese english japanese zh en ja 语言 简体 繁体 英文 日语",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "fontScale",
                        "字号缩放".loc,
                        "外观与界面".loc,
                        "font size scale compact standard comfortable large text 字号 字体 缩放 大小 紧凑 标准 舒适 大号",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "home",
                        "首页界面".loc,
                        "外观与界面".loc,
                        "home list group sort updated created pace cursor quota branch status filter floating button target host title project 首页 列表 分组 排序 刻度针 配额 分支 状态 筛选 悬浮 新建 目标 主机名 项目聚合",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "chat",
                        "对话界面".loc,
                        "外观与界面".loc,
                        "chat bubble color indigo gray blue sage teal warm tools context meter timestamp launchpad 对话 气泡 配色 工具 详情 上下文 胶囊 时间 启动台",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "input",
                        "输入与交互".loc,
                        "外观与界面".loc,
                        "input composer floating keyboard slash delivery queue immediate stop confirm popover attachment voice mic wechat realtime 输入 悬浮 键盘 斜杠 发送 队列 追加 停止 二次确认 气泡 附件 语音 麦克风 实时",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "voiceEngine",
                        "语音识别引擎（自定义 STT）".loc,
                        "外观与界面".loc,
                        "voice stt whisper sensevoice siliconflow groq openai api key dictation punctuation 语音 识别 听写 引擎 模型 标点 热词",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "guide",
                        "功能速查与手势指南".loc,
                        "手势与使用技巧".loc,
                        "gestures tips guide help shortcuts 手势 技巧 指南 快捷",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "storage",
                        "文件与存储（本地缓存设置）".loc,
                        "文件与存储".loc,
                        "files storage cache retention days media limit mb size 文件 存储 缓存 保留 时长 媒体 上限",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "clearCache",
                        "清空本地缓存".loc,
                        "文件与存储".loc,
                        "clear cache purge delete storage 清空 清理 缓存",
                    )
                )
                if (AppUpdateInstaller.isSupported) {
                    add(
                        SettingsSearchEntry(
                            "appUpdate",
                            "检查应用更新".loc,
                            "关于与法务".loc,
                            "update upgrade version release apk download check 检查 应用 更新 升级 版本 安装包",
                        )
                    )
                }
                add(
                    SettingsSearchEntry(
                        "privacy",
                        "隐私政策".loc,
                        "关于与法务".loc,
                        "privacy policy telemetry security 隐私 政策 安全 权限",
                    )
                )
                add(
                    SettingsSearchEntry(
                        "licenses",
                        "开源许可".loc,
                        "关于与法务".loc,
                        "open source license mit multigravity katex mermaid notices 开源 许可 协议",
                    )
                )
            }
        }

    val trimmedQuery = searchQuery.trim()
    val themeKeys = listOf("跟随系统", "浅色", "深色")
    val themeLabels = themeKeys.map { it.loc }
    val currentThemeKey = p.text("theme", "跟随系统").takeIf { it in themeKeys } ?: "跟随系统"

    Sheet("设置".loc, dismiss) {
        Input(
            value = searchQuery,
            onChange = { searchQuery = it },
            placeholder = "搜索设置项…".loc,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
            search = true,
            background = paint.card,
        )

        ScrollBody {
            if (trimmedQuery.isNotEmpty()) {
                val qLower = trimmedQuery.lowercase()
                val matches =
                    allSearchEntries.filter { entry ->
                        entry.title.lowercase().contains(qLower) ||
                            entry.section.lowercase().contains(qLower) ||
                            entry.keywords.lowercase().contains(qLower)
                    }
                Heading("搜索结果".loc)
                if (matches.isEmpty()) {
                    EmptyView("没有找到匹配的设置项".loc, icon = RI.Search)
                } else {
                    Panel {
                        matches.forEachIndexed { idx, item ->
                            if (idx > 0) DividerLine(16)
                            when (item.id) {
                                "theme" -> {
                                    Column(Modifier.fillMaxWidth().padding(13.dp)) {
                                        Label(item.title, 15, bold = true)
                                        Label(
                                            item.section,
                                            12,
                                            paint.sub,
                                            modifier = Modifier.padding(bottom = 8.dp),
                                        )
                                        Segment(themeLabels, currentThemeKey.loc) { picked ->
                                            val ti = themeLabels.indexOf(picked)
                                            if (ti in themeKeys.indices) p.set("theme", themeKeys[ti])
                                        }
                                    }
                                }
                                "language" -> {
                                    var inlineLangMenu by remember { mutableStateOf(false) }
                                    Box {
                                        Line(
                                            text = item.title,
                                            detail = appLangLabel(currentAppLang),
                                            sub = item.section,
                                            end = { Glyph(RI.UnfoldMore, paint.sub, 16) },
                                        ) {
                                            inlineLangMenu = true
                                        }
                                        DropdownMenu(
                                            expanded = inlineLangMenu,
                                            onDismissRequest = { inlineLangMenu = false },
                                            containerColor = paint.card,
                                        ) {
                                            L10n.AppLang.entries.forEach { langOption ->
                                                DropdownMenuItem(
                                                    text = {
                                                        Label(
                                                            appLangLabel(langOption),
                                                            15,
                                                            bold = langOption == currentAppLang,
                                                        )
                                                    },
                                                    trailingIcon =
                                                        if (langOption == currentAppLang) {
                                                            { Glyph(RI.Check, paint.accent, 18) }
                                                        } else null,
                                                    onClick = {
                                                        inlineLangMenu = false
                                                        p.appLanguage = langOption.prefCode
                                                    },
                                                )
                                            }
                                        }
                                    }
                                }
                                "fontScale" -> {
                                    var inlineFontMenu by remember { mutableStateOf(false) }
                                    Box {
                                        Line(
                                            text = item.title,
                                            detail = currentFontScale.displayName.loc,
                                            sub = item.section,
                                            end = { Glyph(RI.UnfoldMore, paint.sub, 16) },
                                        ) {
                                            inlineFontMenu = true
                                        }
                                        DropdownMenu(
                                            expanded = inlineFontMenu,
                                            onDismissRequest = { inlineFontMenu = false },
                                            containerColor = paint.card,
                                        ) {
                                            FontSizeScale.entries.forEach { scale ->
                                                DropdownMenuItem(
                                                    text = {
                                                        Label(
                                                            scale.displayName.loc,
                                                            15,
                                                            bold = scale == currentFontScale,
                                                        )
                                                    },
                                                    trailingIcon =
                                                        if (scale == currentFontScale) {
                                                            { Glyph(RI.Check, paint.accent, 18) }
                                                        } else null,
                                                    onClick = {
                                                        inlineFontMenu = false
                                                        p.fontSizeScale = scale.key
                                                    },
                                                )
                                            }
                                        }
                                    }
                                }
                                else -> {
                                    val isDestructive =
                                        item.id == "unpair" ||
                                            item.id == "clearCache" ||
                                            item.id == "exitDemo"
                                    Line(
                                        text = item.title,
                                        sub = item.section,
                                        tint = if (isDestructive) paint.red else paint.ink,
                                        end =
                                            if (isDestructive) {
                                                {}
                                            } else {
                                                { Glyph(RI.ChevronRight, paint.muted, 18) }
                                            },
                                    ) {
                                        when (item.id) {
                                            "exitDemo" -> {
                                                dismiss()
                                                s.mobile.exitDemoMode()
                                            }
                                            "hosts" -> page = "主机"
                                            "unpair" -> showUnpairDialog = true
                                            "network" -> page = "网络诊断"
                                            "models" -> page = "可用模型"
                                            "board" -> page = "工具"
                                            "memory" -> page = "记忆"
                                            "hooks" -> page = "hooks"
                                            "notifications" -> page = "通知规则"
                                            "pushChannels" -> page = "外部推送"
                                            "home" -> page = "首页界面"
                                            "chat" -> page = "对话界面"
                                            "input" -> page = "输入与交互"
                                            "voiceEngine" -> page = "语音引擎"
                                            "guide" -> page = "指南"
                                            "storage" -> page = "存储"
                                            "clearCache" -> showClearCacheDialog = true
                                            "appUpdate" -> openAppUpdateDialog()
                                            "privacy" -> page = "隐私"
                                            "licenses" -> page = "许可"
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                // 1. 设备配对 / 离线演示模式
                if (s.isDemo) {
                    Heading("离线演示模式".loc)
                    Panel {
                        Line(
                            "当前体验主机".loc,
                            s.host,
                            icon = RI.PlayCircle,
                            detailTint = paint.accent,
                            end = {},
                        )
                        DividerLine(15)
                        Line(
                            "退出离线演示".loc,
                            icon = Icons.AutoMirrored.Rounded.Logout,
                            tint = paint.red,
                            end = {},
                        ) {
                            dismiss()
                            s.mobile.exitDemoMode()
                        }
                    }
                    Foot("当前所有会话、配额与工具面板均在本地模拟运行，不产生任何网络请求。退出后可扫码配对你的电脑网关。".loc)
                } else {
                    Heading("设备配对".loc)
                    Panel {
                        Line(
                            "已配对主机".loc,
                            end = {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                ) {
                                    Glyph(
                                        RI.CheckCircle,
                                        if (s.mobile.issue == null) paint.green else paint.orange,
                                        15,
                                    )
                                    Label(
                                        s.host,
                                        14,
                                        paint.sub,
                                        lines = 1,
                                        modifier = Modifier.widthIn(max = 140.dp),
                                    )
                                    if (hostCount > 1) {
                                        Box(
                                            Modifier.clip(CircleShape)
                                                .background(paint.soft)
                                                .padding(horizontal = 6.dp, vertical = 1.dp)
                                        ) {
                                            Label("$hostCount", 11, paint.sub, bold = true, mono = true)
                                        }
                                    }
                                    Glyph(RI.ChevronRight, paint.muted, 18)
                                }
                            },
                        ) {
                            page = "主机"
                        }
                        DividerLine(15)
                        Line("解除设备配对".loc, tint = paint.red, end = {}) {
                            showUnpairDialog = true
                        }
                    }
                    Foot(
                        if (hostCount > 1) {
                            "已配对 %d 台主机，当前连接「%s」。点击上方可查看设备 ID、切换或添加更多电脑主机。".loc(
                                hostCount,
                                s.host,
                            )
                        } else {
                            "管理当前设备与「%s」的配对状态。点击上方可查看设备 ID、切换或添加更多电脑主机。".loc(s.host)
                        }
                    )
                }

                // 2. 网络
                Heading("网络".loc)
                Panel {
                    Line(
                        "连接状态".loc,
                        end = {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Box(Modifier.size(8.dp).clip(CircleShape).background(netDotColor))
                                Label(netStatusText, 13, netTextColor, mono = true, lines = 1)
                                Glyph(RI.ChevronRight, paint.muted, 18)
                            }
                        },
                    ) {
                        page = "网络诊断"
                    }
                }
                Foot("同局域网优先走 TLS 证书锁定直连，离开局域网自动切换至端到端加密（E2EE）中继；进入「连接状态」可查看链路详情、测速重连与导出脱敏诊断报告。".loc)

                // 3. 模型 & 4. 扩展与能力 (full scope only)
                if (s.access.full) {
                    Heading("模型".loc)
                    Panel {
                        listOf("首选模型", "次选模型").forEachIndexed { index, rawKey ->
                            val choice = s.favorites.getOrNull(index)
                            Line(
                                rawKey.loc,
                                choice?.label ?: "未选择".loc,
                                detailTint = paint.sub,
                                end = { Glyph(RI.UnfoldMore, paint.sub, 16) },
                            ) {
                                page = rawKey
                            }
                            DividerLine(15)
                        }
                        Line(
                            "可用模型".loc,
                            if (s.models.isNotEmpty()) "%d 个".loc(s.models.size) else "",
                        ) {
                            page = "可用模型"
                        }
                    }
                    Foot("新会话默认使用首选模型。轻点底部模型胶囊切换常用模型，长按上滑选模型，右滑选推理强度。".loc)

                    Heading("扩展与能力".loc)
                    Panel {
                        Line("工具与任务看板".loc, "MCP · 技能 · 插件 · 定时 · 任务".loc) {
                            page = "工具"
                        }
                        DividerLine(15)
                        Line("全局记忆".loc, "自动记忆".loc) { page = "记忆" }
                        DividerLine(15)
                        Line("生命周期 Hooks".loc, "只读查看".loc) { page = "hooks" }
                        DividerLine(15)
                        Line("账户与配额".loc) { page = "配额" }
                        DividerLine(15)
                        Line("已归档会话".loc) { s.modal = "archive" }
                    }
                    Foot("集中管理 MCP 服务、技能、插件、定时任务与后台终端，调整全局记忆，并查看电脑端已配置的生命周期 Hooks。".loc)
                }

                // 5. 通知与提醒
                Heading("通知与提醒".loc)
                Panel {
                    SystemNotificationPermissionRow(s)
                    DividerLine(15)
                    Line("提醒规则与免打扰".loc, ModexNotificationManager.rulesSummary()) {
                        page = "通知规则"
                    }
                    DividerLine(15)
                    val channelSummary = ModexExternalPushChannelsStore.entrySummary()
                    Line(
                        "外部推送渠道".loc,
                        channelSummary,
                        detailTint =
                            if (ModexExternalPushChannelsStore.isSupported) paint.sub
                            else paint.orange,
                    ) {
                        page = "外部推送"
                    }
                }
                Foot("在任务完成、等待审批、等待回答或异常时及时提醒，支持电脑活跃静音、勿扰时段，以及 Bark、飞书、钉钉、Telegram、Discord、Slack 与 Webhook 外部推送。".loc)

                // 6. 外观与界面
                Heading("外观与界面".loc)
                Panel {
                    Segment(
                        themeLabels,
                        currentThemeKey.loc,
                        Modifier.padding(13.dp),
                    ) { picked ->
                        val idx = themeLabels.indexOf(picked)
                        if (idx in themeKeys.indices) p.set("theme", themeKeys[idx])
                    }
                    DividerLine(15)
                    Box {
                        Line(
                            "应用语言".loc,
                            appLangLabel(currentAppLang),
                            end = { Glyph(RI.UnfoldMore, paint.sub, 16) },
                        ) {
                            langMenuOpen = true
                        }
                        DropdownMenu(
                            expanded = langMenuOpen,
                            onDismissRequest = { langMenuOpen = false },
                            containerColor = paint.card,
                        ) {
                            L10n.AppLang.entries.forEach { langOption ->
                                DropdownMenuItem(
                                    text = {
                                        Label(
                                            appLangLabel(langOption),
                                            15,
                                            bold = langOption == currentAppLang,
                                        )
                                    },
                                    trailingIcon =
                                        if (langOption == currentAppLang) {
                                            { Glyph(RI.Check, paint.accent, 18) }
                                        } else null,
                                    onClick = {
                                        langMenuOpen = false
                                        p.appLanguage = langOption.prefCode
                                    },
                                )
                            }
                        }
                    }
                    DividerLine(15)
                    Box {
                        Line(
                            "字号缩放".loc,
                            currentFontScale.displayName.loc,
                            end = { Glyph(RI.UnfoldMore, paint.sub, 16) },
                        ) {
                            fontScaleMenuOpen = true
                        }
                        DropdownMenu(
                            expanded = fontScaleMenuOpen,
                            onDismissRequest = { fontScaleMenuOpen = false },
                            containerColor = paint.card,
                        ) {
                            FontSizeScale.entries.forEach { scale ->
                                DropdownMenuItem(
                                    text = {
                                        Label(
                                            scale.displayName.loc,
                                            15,
                                            bold = scale == currentFontScale,
                                        )
                                    },
                                    trailingIcon =
                                        if (scale == currentFontScale) {
                                            { Glyph(RI.Check, paint.accent, 18) }
                                        } else null,
                                    onClick = {
                                        fontScaleMenuOpen = false
                                        p.fontSizeScale = scale.key
                                    },
                                )
                            }
                        }
                    }
                    DividerLine(15)
                    Line("首页界面".loc, homeSummary) { page = "首页界面" }
                    DividerLine(15)
                    Line("对话界面".loc, chatSummary) { page = "对话界面" }
                    DividerLine(15)
                    Line("输入与交互".loc, inputSummary) { page = "输入与交互" }
                }
                Foot("调整外观模式、应用语言与正文字号缩放，并按首页界面、对话界面与输入交互分别自定义移动端体验。".loc)

                // 7. 手势与使用技巧
                Heading("手势与使用技巧".loc)
                Panel {
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable { page = "指南" }
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Box(
                            Modifier.size(34.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .background(paint.orange.copy(alpha = 0.14f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Glyph(RI.Lightbulb, paint.orange, 19)
                        }
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Label("功能速查与手势指南".loc, 16)
                            Label("会话手势、模型轮换、附件菜单与工具看板等".loc, 12, paint.sub)
                        }
                        Glyph(RI.ChevronRight, paint.muted, 18)
                    }
                }
                Foot("掌握常用快捷手势与界面隐蔽入口，大幅提升单手操作效率。".loc)

                // 8. 文件与存储
                Heading("文件与存储".loc)
                Panel {
                    Line(
                        "当前本地缓存".loc,
                        end = {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                val bytes = localCacheBytes
                                if (bytes == null) {
                                    CircularProgressIndicator(
                                        Modifier.size(15.dp),
                                        strokeWidth = 2.dp,
                                    )
                                } else {
                                    Label(formatCacheByteCount(bytes), 14, paint.sub, mono = true)
                                }
                                Glyph(RI.ChevronRight, paint.muted, 18)
                            }
                        },
                    ) {
                        page = "存储"
                    }
                    DividerLine(15)
                    Line("清空本地缓存".loc, tint = paint.red, end = {}) {
                        showClearCacheDialog = true
                    }
                }
                Foot("管理本地会话与图片滚动缓存保留策略；清空缓存仅移除本机离线副本，不会影响电脑端对话。".loc)

                // 9. 关于与法务
                Heading("关于与法务".loc)
                Panel {
                    Line("应用名称".loc, "Modex")
                    DividerLine(15)
                    val versionDisplay = "$installedVersion (${BuildConfig.VERSION_CODE})"
                    if (!AppUpdateInstaller.isSupported) {
                        Line("版本".loc, versionDisplay)
                    } else {
                        Line(
                            "版本".loc,
                            end = {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    when (val st = appUpdateState) {
                                        is AppUpdateState.Checking -> {
                                            CircularProgressIndicator(
                                                modifier = Modifier.size(13.dp),
                                                strokeWidth = 1.6.dp,
                                                color = paint.accent,
                                            )
                                            Label("检查中…".loc, 13, paint.sub)
                                        }
                                        is AppUpdateState.Available -> {
                                            Label(installedVersion, 14, paint.sub, mono = true)
                                            Box(
                                                Modifier.clip(RoundedCornerShape(999.dp))
                                                    .background(paint.accent.copy(alpha = 0.12f))
                                                    .padding(horizontal = 8.dp, vertical = 2.dp)
                                            ) {
                                                Label(
                                                    "v%s 可更新".loc(st.release.versionName),
                                                    12,
                                                    paint.accent,
                                                    bold = true,
                                                    lines = 1,
                                                )
                                            }
                                        }
                                        is AppUpdateState.Downloading -> {
                                            val pct =
                                                if (
                                                    !st.selectingChannel &&
                                                        st.downloadedBytes > 0L &&
                                                        st.totalBytes > 0L
                                                ) {
                                                    ((st.downloadedBytes * 100L) / st.totalBytes)
                                                        .coerceIn(0L, 100L)
                                                } else {
                                                    -1L
                                                }
                                            Label(
                                                if (pct >= 0L) "下载中 %d%%".loc(pct)
                                                else "下载中…".loc,
                                                13,
                                                paint.accent,
                                                bold = true,
                                            )
                                        }
                                        is AppUpdateState.ReadyToInstall,
                                        is AppUpdateState.NeedsInstallPermission -> {
                                            Label(installedVersion, 14, paint.sub, mono = true)
                                            Box(
                                                Modifier.clip(RoundedCornerShape(999.dp))
                                                    .background(paint.accent.copy(alpha = 0.12f))
                                                    .padding(horizontal = 8.dp, vertical = 2.dp)
                                            ) {
                                                Label(
                                                    "点击安装".loc,
                                                    12,
                                                    paint.accent,
                                                    bold = true,
                                                    lines = 1,
                                                )
                                            }
                                        }
                                        else -> {
                                            Label(versionDisplay, 14, paint.sub, mono = true)
                                            Glyph(RI.ChevronRight, paint.muted, 18)
                                        }
                                    }
                                }
                            },
                            click = openAppUpdateDialog,
                        )
                    }
                    DividerLine(15)
                    Line(
                        "分享此应用".loc,
                        end = { Glyph(RI.IosShare, paint.sub, 16) },
                    ) {
                        context.shareText(
                            "推荐 Modex —— Codex 原生移动客户端，支持局域网 TLS 直连与端到端加密中继\nhttps://modex.page/".loc
                        )
                    }
                    DividerLine(15)
                    Line(
                        "GitHub 仓库".loc,
                        "GitHub",
                        end = { Glyph(Icons.AutoMirrored.Rounded.OpenInNew, paint.sub, 16) },
                    ) {
                        context.openSite("https://github.com/GHSaiMo/codex-mobile")
                    }
                    DividerLine(15)
                    Line(
                        "使用指南".loc,
                        end = { Glyph(Icons.AutoMirrored.Rounded.OpenInNew, paint.sub, 16) },
                    ) {
                        context.openSite(
                            "https://github.com/GHSaiMo/codex-mobile/blob/main/docs/GUIDE_ZH.md"
                        )
                    }
                    DividerLine(15)
                    Line(
                        "Multigravity · 姊妹产品".loc,
                        end = { Glyph(Icons.AutoMirrored.Rounded.OpenInNew, paint.sub, 16) },
                    ) {
                        context.openSite("https://github.com/GHSaiMo/antigravity-mobile")
                    }
                    DividerLine(15)
                    Line("隐私政策".loc) { page = "隐私" }
                    DividerLine(15)
                    Line("开源许可".loc, "MIT") { page = "许可" }
                }
                Foot("Modex 为开源项目，不包含广告或第三方行为遥测，所有会话数据仅在您配对的设备与电脑网关间加密传输。".loc)
            }
        }

        // Confirmation dialogs
        if (showUnpairDialog) {
            UnpairDeviceDialog(
                device = s.device,
                isMultiHost = hostCount > 1,
                dismiss = { showUnpairDialog = false },
                onRemove = { remote ->
                    showUnpairDialog = false
                    dismiss()
                    s.mobile.remove(s.device, remote)
                },
            )
        }

        if (showClearCacheDialog) {
            Confirm(
                title = "确定清空本地缓存？".loc,
                body = "本机缓存的会话记录、图片预览及渲染缓存将被清理，不会影响已配对主机与电脑端对话，下次打开时将按需重新同步。".loc,
                accept = "清空".loc,
                cancel = { showClearCacheDialog = false },
                danger = true,
            ) {
                showClearCacheDialog = false
                scope.launch {
                    ModexCache.clearAllLocalCaches()
                    localCacheBytes = ModexCache.totalDiskUsageBytes()
                    Toast.makeText(context, "已清空本地缓存".loc, Toast.LENGTH_SHORT).show()
                }
            }
        }

        if (AppUpdateInstaller.isSupported && showAppUpdateDialog) {
            AppUpdateDialog(
                currentVersion = installedVersion,
                state = appUpdateState,
                onCheckNow = {
                    AppUpdateInstaller.checkNow(
                        context = context,
                        silent = false,
                        forceRestart = true,
                    )
                },
                onDismiss = {
                    if (appUpdateState !is AppUpdateState.Downloading) {
                        AppUpdateInstaller.dismissError()
                    }
                    showAppUpdateDialog = false
                },
                onStartDownload = { release ->
                    AppUpdateInstaller.downloadAndInstall(context, release)
                },
                onCancelDownload = { AppUpdateInstaller.cancelDownload() },
                onOpenInstallPermission = {
                    AppUpdateInstaller.openInstallPermissionSettings(context)
                },
                onTriggerInstall = { AppUpdateInstaller.resumePendingInstall(context) },
                onOpenInBrowser = { url -> context.openSite(url) },
            )
        }

        // Sub-sheets
        when (page) {
            "主机" -> PairedHostsSheet(s, close)
            "网络诊断" ->
                NetworkDiagnosticsSheet(
                    s = s,
                    onTransportUpdated = { activeTransport = s.api.lastActiveTransport() },
                    close = close,
                )
            "配额" -> QuotaSheet(s, close)
            "首选模型",
            "次选模型",
            "可用模型" -> {
                val index = listOf("首选模型", "次选模型").indexOf(page)
                ModelsSheet(
                    s,
                    page.loc,
                    s.favorites.getOrNull(index),
                    close,
                    pick =
                        if (index < 0) null
                        else
                            { choice ->
                                s.favorite(index, choice)
                                close()
                            },
                )
            }
            "工具" -> LibrarySheet(s, null, close)
            "记忆" -> MemorySheet(s, close)
            "hooks" -> HooksSheet(s, close)
            "通知规则" -> NotificationSettingsSheet(s, close)
            "外部推送" -> ExternalPushChannelsSheet(s, close)
            "首页界面" ->
                HomeInterfaceSettingsSheet(
                    p = p,
                    multiple = hostCount > 1,
                    canShowBranch = s.access.allows("workspace"),
                    close = close,
                )
            "对话界面" -> ChatInterfaceSettingsSheet(p = p, close = close)
            "输入与交互" -> InputInteractionSettingsSheet(s = s, close = close)
            "语音引擎" -> VoiceSettingsSheet(s = s, close = close)
            "指南" -> GuideSheet(full = s.access.full, multiple = hostCount > 1, close = close)
            "存储" ->
                FilesAndStorageSettingsSheet(
                    s = s,
                    initialBytes = localCacheBytes,
                    onUsageChanged = { localCacheBytes = it },
                    close = close,
                )
            "隐私" -> PrivacyPolicySheet(close)
            "许可" -> OpenSourceLicensesSheet(close)
        }
    }
}

// --- Upgraded Paired Hosts Sheet (OS tile, green current pill, device ID copy + snackbar, E2EE/LAN badge, live /v1/state probes) ---

private data class InactiveHostProbe(
    val platform: String,
    val connected: Boolean,
    val paused: Boolean,
    val actionCount: Int,
    val runningCount: Int,
    val unreadCount: Int,
    val partial: Boolean,
) {
    companion object {
        fun fromSnapshot(snap: Snapshot): InactiveHostProbe {
            val localAttention =
                snap.chats.count { it.str("state") in setOf("approval", "question") }
            val actionCount = maxOf(localAttention, snap.pendingAttention)
            val runningCount =
                snap.chats.count { it.flag("active") && it.str("state") !in setOf("approval", "question", "error") }
            val unreadCount = snap.chats.count { it.flag("unread") }
            return InactiveHostProbe(
                platform = snap.platform,
                connected = snap.connected,
                paused = snap.access.changed,
                actionCount = actionCount,
                runningCount = runningCount,
                unreadCount = unreadCount,
                partial = snap.cursor.isNotBlank(),
            )
        }
    }
}

private fun hostPlatformIcon(raw: String?): ImageVector =
    when (raw?.trim()?.lowercase()) {
        "darwin", "macos", "mac" -> RI.LaptopMac
        "windows", "win" -> RI.DesktopWindows
        "linux" -> RI.Dns
        else -> RI.Computer
    }

private fun hostPlatformLabelOrNull(raw: String?): String? =
    when (raw?.trim()?.lowercase()) {
        "darwin", "macos", "mac" -> "macOS"
        "windows", "win" -> "Windows"
        "linux" -> "Linux"
        else -> null
    }

private fun abbreviateDeviceId(raw: String): String =
    if (raw.length <= 18) raw else "${raw.take(10)}...${raw.takeLast(4)}"

@Composable
private fun PairedHostsSheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val m = s.mobile
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    var editTarget by remember { mutableStateOf<Device?>(null) }
    var removeTarget by remember { mutableStateOf<Device?>(null) }
    var addMode by remember { mutableStateOf("") }
    var refreshTick by remember { mutableIntStateOf(0) }

    val devices = m.hosts.devices
    val isMulti = devices.size > 1

    Sheet(
        "已配对主机".loc,
        close,
        trailing = {
            IconButton(onClick = { refreshTick++ }) {
                Glyph(RI.Refresh, desc = "刷新".loc)
            }
        },
    ) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            ScrollBody {
                Heading(
                    if (isMulti) "已配对主机（%d）".loc(devices.size) else "已配对主机".loc
                )
                Panel {
                    devices.forEachIndexed { index, device ->
                        if (index > 0) DividerLine(16)
                        val isCurrent = device.id == m.hosts.active
                        PairedHostCardRow(
                            device = device,
                            isCurrent = isCurrent,
                            activeSnapshot = if (isCurrent) s.snapshot else null,
                            refreshTick = refreshTick,
                            onSelect = {
                                if (!isCurrent) m.select(device.id, close)
                            },
                            onRename = { editTarget = device },
                            onCopyId = {
                                context.copyText(device.id)
                                scope.launch {
                                    snackbarHostState.currentSnackbarData?.dismiss()
                                    snackbarHostState.showSnackbar("已复制设备 ID".loc)
                                }
                            },
                            onRemove = { removeTarget = device },
                        )
                    }
                }
                Foot(
                    if (isMulti) {
                        "轻点主机即可切换当前连接；点击右侧「⋯」可重命名、复制设备 ID 或移除该主机。切换后，原主机的任务仍在电脑上执行。".loc
                    } else {
                        "当前已连接此电脑。点击右侧「⋯」可重命名主机、复制设备 ID 或移除配对。".loc
                    }
                )

                Heading("添加新主机".loc)
                Panel {
                    Line("扫码配对".loc, icon = RI.QrCodeScanner) { addMode = "scan" }
                    DividerLine(16)
                    Line("链接配对".loc, icon = RI.Link) { addMode = "link" }
                    DividerLine(16)
                    Line("手动安装网关".loc, icon = RI.Terminal) { addMode = "setup" }
                }
                Foot(
                    if (isMulti) {
                        "绑定多台主机后，在首页长按或左右轻扫顶部标题也可快速切换主机。".loc
                    } else {
                        "一台手机可同时配对多台电脑。添加第 2 台主机后，在首页长按或左右轻扫顶部标题即可快速切换。".loc
                    }
                )
            }

            SnackbarHost(
                hostState = snackbarHostState,
                modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 12.dp),
            )
        }

        editTarget?.let { d ->
            EditDialog(
                "重命名主机".loc,
                d.label,
                "显示名称".loc,
                { editTarget = null },
                max = 48,
            ) { newAlias ->
                m.rename(d.id, newAlias)
                editTarget = null
            }
        }

        removeTarget?.let { d ->
            UnpairDeviceDialog(
                device = d,
                isMultiHost = devices.size > 1,
                dismiss = { removeTarget = null },
                onRemove = { remote ->
                    removeTarget = null
                    m.remove(d, remote)
                },
            )
        }

        if (addMode.isNotBlank()) {
            Pairing(m, { addMode = "" }, addMode)
        }
    }
}

@Composable
private fun PairedHostCardRow(
    device: Device,
    isCurrent: Boolean,
    activeSnapshot: Snapshot?,
    refreshTick: Int,
    onSelect: () -> Unit,
    onRename: () -> Unit,
    onCopyId: () -> Unit,
    onRemove: () -> Unit,
) {
    var probed by remember(device.id) { mutableStateOf<InactiveHostProbe?>(null) }
    var probing by remember(device.id) { mutableStateOf(false) }
    var probeFailed by remember(device.id) { mutableStateOf(false) }
    var menuOpen by remember { mutableStateOf(false) }

    LaunchedEffect(device.id, isCurrent, refreshTick) {
        if (isCurrent) return@LaunchedEffect
        probing = true
        probeFailed = false
        try {
            val snap = Gateway(device).state()
            probed = InactiveHostProbe.fromSnapshot(snap)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            probed = null
            probeFailed = true
        } finally {
            probing = false
        }
    }

    val latestDev = latestDeviceFor(device)
    val resolvedPlatform = if (isCurrent) activeSnapshot?.platform else probed?.platform
    val hasE2EE = hasDeviceE2EEKey(latestDev) && !latestDev.host.relayUrl.isNullOrBlank()
    val endpoint = latestDev.host.displayEndpoint.ifBlank { device.name }
    val osLabel = hostPlatformLabelOrNull(resolvedPlatform)
    val subtitle = if (osLabel != null) "$osLabel · $endpoint" else endpoint

    Row(
        Modifier.fillMaxWidth()
            .clickable(enabled = !isCurrent, onClick = onSelect)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            Modifier.size(36.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(if (isCurrent) paint.accent.copy(alpha = 0.16f) else paint.soft),
            contentAlignment = Alignment.Center,
        ) {
            Glyph(
                hostPlatformIcon(resolvedPlatform),
                if (isCurrent) paint.accent else paint.sub,
                19,
            )
        }

        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Label(
                    device.label,
                    15,
                    bold = isCurrent,
                    lines = 1,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (isCurrent) {
                    Glyph(RI.Check, paint.accent, 14)
                }
            }
            Label(subtitle, 12, paint.sub, lines = 1)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.horizontalScroll(rememberScrollState()),
            ) {
                if (device.id.isNotBlank()) {
                    Row(
                        Modifier.clip(CircleShape)
                            .clickable(onClick = onCopyId)
                            .padding(end = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Label(
                            "${"设备 ID".loc}: ${abbreviateDeviceId(device.id)}",
                            11,
                            paint.sub,
                            mono = true,
                            lines = 1,
                        )
                        Glyph(RI.ContentCopy, paint.muted, 12, desc = "复制设备 ID".loc)
                    }
                }
                if (hasE2EE) {
                    Row(
                        Modifier.clip(CircleShape)
                            .background(paint.teal.copy(alpha = 0.13f))
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Glyph(RI.Lock, paint.teal, 10)
                        Label("E2EE 中继".loc, 10, paint.teal, bold = true, lines = 1)
                    }
                } else if (latestDev.host.addresses.isNotEmpty()) {
                    Box(
                        Modifier.clip(CircleShape)
                            .background(paint.soft)
                            .padding(horizontal = 6.dp, vertical = 2.dp)
                    ) {
                        Label("局域网 TLS".loc, 10, paint.sub, bold = true, lines = 1)
                    }
                }
            }
        }

        if (isCurrent) {
            Box(
                Modifier.clip(CircleShape)
                    .background(paint.green.copy(alpha = 0.14f))
                    .padding(horizontal = 8.dp, vertical = 3.dp)
            ) {
                Label("当前".loc, 11, paint.green, bold = true, lines = 1)
            }
        } else {
            val summary = probed
            when {
                summary != null -> {
                    val more = if (summary.partial) "+" else ""
                    when {
                        summary.paused -> HostStatusPill("账号已切换".loc, paint.orange)
                        !summary.connected -> HostStatusPill("离线".loc, paint.sub)
                        summary.actionCount > 0 ->
                            HostStatusPill("${summary.actionCount}$more ${"待确认".loc}", paint.orange)
                        summary.runningCount > 0 ->
                            HostStatusPill("${summary.runningCount}$more ${"运行中".loc}", paint.blue)
                        summary.unreadCount > 0 ->
                            HostStatusPill("${summary.unreadCount}$more ${"未读".loc}", paint.accent)
                        else ->
                            Label(
                                if (summary.partial) "已连接".loc else "空闲".loc,
                                11,
                                paint.sub,
                                lines = 1,
                            )
                    }
                }
                probing -> CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp)
                probeFailed -> HostStatusPill("离线".loc, paint.sub)
            }
        }

        Box {
            IconButton(onClick = { menuOpen = true }, modifier = Modifier.size(32.dp)) {
                Glyph(RI.MoreHoriz, paint.sub, 18, desc = "主机选项".loc)
            }
            DropdownMenu(
                expanded = menuOpen,
                onDismissRequest = { menuOpen = false },
                containerColor = paint.card,
            ) {
                DropdownMenuItem(
                    text = { Label("重命名".loc) },
                    leadingIcon = { Glyph(RI.Edit, paint.sub, 17) },
                    onClick = {
                        menuOpen = false
                        onRename()
                    },
                )
                if (device.id.isNotBlank()) {
                    DropdownMenuItem(
                        text = { Label("复制设备 ID".loc) },
                        leadingIcon = { Glyph(RI.ContentCopy, paint.sub, 17) },
                        onClick = {
                            menuOpen = false
                            onCopyId()
                        },
                    )
                }
                DividerLine()
                DropdownMenuItem(
                    text = { Label("移除主机".loc, color = paint.red) },
                    leadingIcon = { Glyph(RI.Delete, paint.red, 17) },
                    onClick = {
                        menuOpen = false
                        onRemove()
                    },
                )
            }
        }
    }
}

@Composable
private fun HostStatusPill(text: String, color: Color) {
    Box(
        Modifier.clip(CircleShape)
            .background(color.copy(alpha = 0.14f))
            .padding(horizontal = 7.dp, vertical = 2.dp)
    ) {
        Label(text, 10, color, bold = true, lines = 1)
    }
}

@Composable
private fun UnpairDeviceDialog(
    device: Device,
    isMultiHost: Boolean,
    dismiss: () -> Unit,
    onRemove: (Boolean) -> Unit,
) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Label("确定解除设备配对？".loc, 18, bold = true) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Label(
                    if (isMultiHost) {
                        "解除与「%s」的配对将移除本机凭据并尝试从电脑网关移除该设备，随后自动切换至其他已配对主机。".loc(
                            device.label
                        )
                    } else {
                        "移除「%s」的本机凭据，并尝试从电脑网关移除该设备。若电脑离线，可选择仅从手机移除并稍后在网关管理页手动移除。".loc(
                            device.label
                        )
                    },
                    14,
                    paint.sub,
                )
                TextButton(onClick = { onRemove(false) }) {
                    Label("仅从手机移除".loc, 14, paint.red)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { onRemove(true) }) {
                Label("解除配对".loc, 15, paint.red, bold = true)
            }
        },
        dismissButton = {
            TextButton(onClick = dismiss) { Label("取消".loc, 15, paint.sub) }
        },
    )
}

// --- Sub-Page 1: 首页界面 ---

@Composable
private fun HomeInterfaceSettingsSheet(
    p: Preferences,
    multiple: Boolean,
    canShowBranch: Boolean,
    close: () -> Unit,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    var sortMenuOpen by remember { mutableStateOf(false) }
    var targetMenuOpen by remember { mutableStateOf(false) }

    val groupingKeys = listOf("不分组", "项目", "状态")
    val groupingLabels = groupingKeys.map { it.loc }
    val currentGrouping = p.text("grouping", "不分组").takeIf { it in groupingKeys } ?: "不分组"

    Sheet("首页界面".loc, close) {
        ScrollBody {
            Heading("标题与配额".loc)
            Panel {
                Toggle(
                    "首页大标题显示当前主机名".loc,
                    p.hostTitle,
                    if (multiple) {
                        "开启后顶部大标题直接显示当前主机名称，轻点或左右轻扫可切换主机；关闭则显示 Modex。".loc
                    } else {
                        "开启后顶部大标题直接显示当前主机名称；关闭则显示 Modex。".loc
                    },
                ) {
                    p.hostTitle = it
                }
                DividerLine(16)
                Toggle(
                    "配额条匀速刻度针".loc,
                    p.paceCursor,
                    "在首页与配额条上显示时间均速基准刻度针，直观对照当前消耗节奏。".loc,
                ) {
                    p.paceCursor = it
                }
            }

            Heading("列表展示".loc)
            Panel {
                Column(Modifier.fillMaxWidth().padding(13.dp)) {
                    Label("列表分组".loc, 13, paint.sub, bold = true, modifier = Modifier.padding(bottom = 8.dp))
                    Segment(groupingLabels, currentGrouping.loc) { picked ->
                        val idx = groupingLabels.indexOf(picked)
                        if (idx in groupingKeys.indices) p.set("grouping", groupingKeys[idx])
                    }
                    Label(
                        "选择「项目」或「状态」时自动启用可折叠分组与快捷筛选操作。".loc,
                        11,
                        paint.sub,
                        modifier = Modifier.padding(top = 6.dp),
                    )
                }
                DividerLine(16)
                Box {
                    Line(
                        "会话默认排序".loc,
                        sortOrderLabel(p.sortOrder),
                        end = { Glyph(RI.UnfoldMore, paint.sub, 16) },
                    ) {
                        sortMenuOpen = true
                    }
                    DropdownMenu(
                        expanded = sortMenuOpen,
                        onDismissRequest = { sortMenuOpen = false },
                        containerColor = paint.card,
                    ) {
                        listOf("updated", "created").forEach { key ->
                            DropdownMenuItem(
                                text = {
                                    Label(sortOrderLabel(key), 15, bold = key == p.sortOrder)
                                },
                                trailingIcon =
                                    if (key == p.sortOrder) {
                                        { Glyph(RI.Check, paint.accent, 18) }
                                    } else null,
                                onClick = {
                                    sortMenuOpen = false
                                    p.sortOrder = key
                                },
                            )
                        }
                    }
                }
                DividerLine(16)
                Toggle(
                    "状态筛选".loc,
                    p.bool("statusBar", false),
                    "在首页显示已加载会话的状态和数量。".loc,
                ) {
                    p.set("statusBar", it)
                }
                if (canShowBranch) {
                    DividerLine(16)
                    Toggle(
                        "分支标签".loc,
                        p.bool("branches", true),
                        "显示 Codex 在创建对话时记录的 Git 分支。".loc,
                    ) {
                        p.set("branches", it)
                    }
                }
                DividerLine(16)
                Toggle(
                    "项目聚合".loc,
                    p.bool("projectTap", false),
                    "轻点卡片上的项目图标筛选会话，再点一次取消筛选。轻点项目名打开会话。".loc,
                ) {
                    p.set("projectTap", it)
                }
            }
            Foot("在首页搜索框左侧按钮中也可快速调整分组、排序、筛选项目和查看已归档会话。".loc)

            Heading("快捷新建会话".loc)
            Panel {
                Toggle(
                    "悬浮快捷新建按钮".loc,
                    p.floatingNewChat,
                    "在首页右下角拇指区显示悬浮「+」按钮，单手直达新建会话。".loc,
                ) {
                    p.floatingNewChat = it
                }
                DividerLine(16)
                Box {
                    Line(
                        "默认新建目标".loc,
                        defaultNewTargetLabel(p.defaultNewTarget),
                        sub = defaultNewTargetSubtitle(p.defaultNewTarget),
                        end = { Glyph(RI.UnfoldMore, paint.sub, 16) },
                    ) {
                        targetMenuOpen = true
                    }
                    DropdownMenu(
                        expanded = targetMenuOpen,
                        onDismissRequest = { targetMenuOpen = false },
                        containerColor = paint.card,
                    ) {
                        listOf("ask", "lastProject", "independent").forEach { key ->
                            DropdownMenuItem(
                                text = {
                                    Label(
                                        defaultNewTargetLabel(key),
                                        15,
                                        bold = key == p.defaultNewTarget,
                                    )
                                },
                                trailingIcon =
                                    if (key == p.defaultNewTarget) {
                                        { Glyph(RI.Check, paint.accent, 18) }
                                    } else null,
                                onClick = {
                                    targetMenuOpen = false
                                    p.defaultNewTarget = key
                                },
                            )
                        }
                    }
                }
            }
            Foot("「默认新建目标」同时适用于顶栏与悬浮「+」按钮；在已筛选项目状态下会优先在该项目内新建。".loc)
        }
    }
}

// --- Sub-Page 2: 对话界面 (7-theme zero-magenta UserBubbleStyle swatch picker + live preview) ---

@Composable
private fun ChatInterfaceSettingsSheet(p: Preferences, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val dark = paint.dark
    val currentStyle = UserBubbleStyle.fromKey(p.userBubbleStyle)
    val bubbleColors = currentStyle.colors(dark)

    val toolKeys = listOf("单行摘要", "展开", "省略")
    val toolLabels = toolKeys.map { it.loc }
    val currentTool = p.text("tools", "单行摘要").takeIf { it in toolKeys } ?: "单行摘要"

    Sheet("对话界面".loc, close) {
        ScrollBody {
            Heading("消息外观".loc)
            Panel {
                Column(
                    Modifier.fillMaxWidth().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Label("消息气泡配色".loc, 16)
                            Label("切换自己发出消息的气泡背景色（深浅模式自动适配）".loc, 12, paint.sub)
                        }
                        Label(currentStyle.displayName.loc, 13, paint.accent, bold = true)
                    }

                    // 7-theme zero-magenta swatch picker
                    Row(
                        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        UserBubbleStyle.entries.forEach { style ->
                            val colors = style.colors(dark)
                            val selected = style == currentStyle
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(4.dp),
                                modifier =
                                    Modifier.clip(RoundedCornerShape(12.dp))
                                        .clickable { p.userBubbleStyle = style.key }
                                        .padding(4.dp),
                            ) {
                                Box(
                                    Modifier.size(38.dp, 26.dp)
                                        .clip(CircleShape)
                                        .background(colors.background)
                                        .border(
                                            width = if (selected) 2.dp else 0.9.dp,
                                            color =
                                                if (selected) paint.accent
                                                else colors.border ?: paint.line,
                                            shape = CircleShape,
                                        ),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    if (selected) {
                                        Glyph(RI.Check, colors.foreground, 15)
                                    } else {
                                        Box(
                                            Modifier.size(14.dp, 2.5.dp)
                                                .clip(CircleShape)
                                                .background(
                                                    colors.foreground.copy(
                                                        alpha = if (colors.isLightSurface) 0.7f else 0.85f
                                                    )
                                                )
                                        )
                                    }
                                }
                                Label(
                                    style.displayName.loc,
                                    10,
                                    if (selected) paint.accent else paint.sub,
                                    bold = selected,
                                    lines = 1,
                                )
                            }
                        }
                    }

                    // Live user bubble preview
                    Row(
                        Modifier.fillMaxWidth().padding(top = 2.dp),
                        horizontalArrangement = Arrangement.End,
                    ) {
                        val shape = RoundedCornerShape(18.dp)
                        Box(
                            Modifier.clip(shape)
                                .background(bubbleColors.background)
                                .then(
                                    bubbleColors.border?.let {
                                        Modifier.border(0.8.dp, it, shape)
                                    } ?: Modifier
                                )
                                .padding(horizontal = 14.dp, vertical = 10.dp)
                        ) {
                            Label("在手机上继续这段对话".loc, 15, bubbleColors.foreground)
                        }
                    }
                }
            }

            Heading("工具执行详情".loc)
            Panel {
                Segment(toolLabels, currentTool.loc, Modifier.padding(13.dp)) { picked ->
                    val idx = toolLabels.indexOf(picked)
                    if (idx in toolKeys.indices) p.set("tools", toolKeys[idx])
                }
            }
            Foot("连续调用可合并成一行，点按查看步骤。省略时仍显示审批请求、执行失败和可查看的文件改动。".loc)

            Heading("会话元素".loc)
            Panel {
                Toggle(
                    "常驻上下文胶囊".loc,
                    p.showContext,
                    "关闭后仅在占用达到 70% 时显示。仍可轻点顶栏查看详情。".loc,
                ) {
                    p.showContext = it
                }
                DividerLine(16)
                Toggle(
                    "轮次时间".loc,
                    p.bool("time", true),
                    "在每轮消息上方显示开始时间。".loc,
                ) {
                    p.set("time", it)
                }
                DividerLine(16)
                Toggle(
                    "新建对话启动台".loc,
                    p.launchpad,
                    "在新对话空白页展示快捷指令与常用模板；关闭后直接展示空白输入态。".loc,
                ) {
                    p.launchpad = it
                }
            }
        }
    }
}

// --- Sub-Page 3: 输入与交互 (including Voice Input + Custom STT + Experimental Codex Realtime Voice) ---

@Composable
private fun InputInteractionSettingsSheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val p = s.prefs
    val scope = rememberCoroutineScope()
    val voiceStore = ModexVoiceSettingsStore

    var openVoiceEngine by remember { mutableStateOf(false) }
    var voicePickerMenuOpen by remember { mutableStateOf(false) }

    val deliveryKeys = listOf("追加到本轮", "排队等待")
    val deliveryLabels = deliveryKeys.map { it.loc }
    val currentDelivery = p.text("delivery", "追加到本轮").takeIf { it in deliveryKeys } ?: "追加到本轮"

    LaunchedEffect(s.device.id, p.voiceEnabled, p.codexRealtimeEnabled) {
        if (p.voiceEnabled) {
            voiceStore.fetchVoiceSettings(s)
            if (p.codexRealtimeEnabled) {
                voiceStore.fetchRealtimeVoices(s)
            }
        }
    }

    val activeRealtimeVoiceLabel =
        remember(voiceStore.currentRealtimeVoice, voiceStore.realtimeVoices, activeLang) {
            val cur = voiceStore.currentRealtimeVoice.trim()
            voiceStore.realtimeVoices
                .firstOrNull { it.id.equals(cur, ignoreCase = true) }
                ?.displayLabel
                ?: cur.ifEmpty {
                    voiceStore.realtimeVoices.firstOrNull()?.displayLabel ?: "默认音色".loc
                }
        }

    Sheet("输入与交互".loc, close) {
        ScrollBody {
            Heading("运行中发送消息".loc)
            Panel {
                Segment(deliveryLabels, currentDelivery.loc, Modifier.padding(13.dp)) { picked ->
                    val idx = deliveryLabels.indexOf(picked)
                    if (idx in deliveryKeys.indices) p.set("delivery", deliveryKeys[idx])
                }
            }
            Foot("运行中轻点发送键遵循上方默认策略；长按发送键 0.38 秒蓄力可随时立即追加到本轮（无论当前设为排队还是追加）。文字、技能与图片均可排队发送。".loc)

            Heading("输入栏".loc)
            Panel {
                Toggle(
                    "底部悬浮输入框".loc,
                    p.floatingComposer,
                    "把工具栏和输入框放在同一张圆角卡片中。".loc,
                ) {
                    p.floatingComposer = it
                }
                DividerLine(16)
                Toggle(
                    "轻量气泡附件菜单".loc,
                    p.glassAttachmentPopover,
                    "点 + 弹出轻巧气泡菜单；关闭时默认显示 4 键与快捷相册网格".loc,
                ) {
                    p.glassAttachmentPopover = it
                }
                DividerLine(16)
                Toggle(
                    "新建会话时打开键盘".loc,
                    p.autofocus,
                    "选好项目后直接开始输入。".loc,
                ) {
                    p.autofocus = it
                }
                DividerLine(16)
                Toggle(
                    "斜杠快捷按钮".loc,
                    p.slash,
                    "关闭后仍可输入 / 调出命令。".loc,
                ) {
                    p.slash = it
                }
            }

            Heading("语音输入".loc)
            Panel {
                Toggle(
                    "启用语音输入".loc,
                    p.voiceEnabled,
                    "开启后可在输入框使用自定义 STT 语音转文字，或按需启用按住说话条与实时语音对话。".loc,
                ) { next ->
                    p.voiceEnabled = next
                }

                if (p.voiceEnabled) {
                    DividerLine(16)
                    Line(
                        "语音识别引擎（自定义 STT）".loc,
                        voiceStore.summaryLabel(),
                        detailTint = if (voiceStore.state.ready) paint.accent else paint.sub,
                    ) {
                        openVoiceEngine = true
                    }
                    DividerLine(16)
                    Toggle(
                        "独立语音输入按钮".loc,
                        p.wechatHoldToTalk,
                        "在输入框左侧显示微信式语音切换键，切换后按住长条零延迟说话；键盘态自动隐藏框内麦克风避免重复。".loc,
                    ) {
                        p.wechatHoldToTalk = it
                    }
                    DividerLine(16)
                    Toggle(
                        "松手后直接发送".loc,
                        p.autoSendOnRelease,
                        "默认关闭：松手后将转写文字填入输入框供确认；开启后在无报错且未手动编辑时松手自动发送。".loc,
                    ) {
                        p.autoSendOnRelease = it
                    }
                    DividerLine(16)
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable {
                                val next = !p.codexRealtimeEnabled
                                p.codexRealtimeEnabled = next
                                if (next) {
                                    scope.launch { voiceStore.fetchRealtimeVoices(s) }
                                }
                            }
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(9.dp),
                    ) {
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Label("实验性：Codex 实时语音对话".loc, 15)
                                Box(
                                    Modifier.clip(CircleShape)
                                        .background(paint.orange.copy(alpha = 0.14f))
                                        .padding(horizontal = 6.dp, vertical = 2.dp)
                                ) {
                                    Label("实验性".loc, 10, paint.orange, bold = true, lines = 1)
                                }
                            }
                            Label(
                                "通过电脑端网关桥接 Codex App Server 实时双工语音通话；输入框空闲时轻点麦克风通话，长按仍为 STT 听写。".loc,
                                12,
                                paint.sub,
                            )
                        }
                        Switch(
                            checked = p.codexRealtimeEnabled,
                            onCheckedChange = { next ->
                                p.codexRealtimeEnabled = next
                                if (next) {
                                    scope.launch { voiceStore.fetchRealtimeVoices(s) }
                                }
                            },
                            colors = SwitchDefaults.colors(checkedTrackColor = paint.brand),
                        )
                    }

                    if (p.codexRealtimeEnabled) {
                        DividerLine(16)
                        Column(
                            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Row(
                                Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Label("Codex 实时语音音色".loc, 15)
                                    Label("与 Codex 桌面端同步，下次实时语音对话生效".loc, 12, paint.sub)
                                }
                                when {
                                    voiceStore.isLoadingRealtimeVoices ->
                                        CircularProgressIndicator(
                                            Modifier.size(16.dp),
                                            strokeWidth = 2.dp,
                                        )
                                    voiceStore.realtimeVoicesSupported == false ->
                                        Label("暂不可用".loc, 13, paint.sub)
                                    voiceStore.realtimeVoices.isNotEmpty() ->
                                        Box {
                                            Row(
                                                Modifier.clip(CircleShape)
                                                    .clickable(
                                                        enabled = !voiceStore.isSavingRealtimeVoice
                                                    ) {
                                                        voicePickerMenuOpen = true
                                                    }
                                                    .padding(horizontal = 6.dp, vertical = 4.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                                            ) {
                                                Label(
                                                    activeRealtimeVoiceLabel,
                                                    13,
                                                    paint.accent,
                                                    bold = true,
                                                    lines = 1,
                                                )
                                                Glyph(RI.UnfoldMore, paint.sub, 15)
                                            }
                                            DropdownMenu(
                                                expanded = voicePickerMenuOpen,
                                                onDismissRequest = { voicePickerMenuOpen = false },
                                                containerColor = paint.card,
                                            ) {
                                                voiceStore.realtimeVoices.forEach { opt ->
                                                    val isSel =
                                                        opt.id.equals(
                                                            voiceStore.currentRealtimeVoice,
                                                            ignoreCase = true,
                                                        )
                                                    DropdownMenuItem(
                                                        text = {
                                                            Label(opt.displayLabel, 14, bold = isSel)
                                                        },
                                                        trailingIcon =
                                                            if (isSel) {
                                                                { Glyph(RI.Check, paint.accent, 17) }
                                                            } else null,
                                                        onClick = {
                                                            voicePickerMenuOpen = false
                                                            scope.launch {
                                                                voiceStore.selectRealtimeVoice(
                                                                    s,
                                                                    opt.id,
                                                                )
                                                            }
                                                        },
                                                    )
                                                }
                                            }
                                        }
                                    else ->
                                        TextButton(
                                            onClick = {
                                                scope.launch { voiceStore.fetchRealtimeVoices(s) }
                                            }
                                        ) {
                                            Label("刷新".loc, 13, paint.accent, bold = true)
                                        }
                                }
                            }
                            if (voiceStore.realtimeVoicesSupported == false) {
                                Label(
                                    "当前电脑端 Codex 或网关未返回可用音色列表，请确认桌面端 Codex 已登录且支持实时语音。".loc,
                                    11,
                                    paint.sub,
                                )
                            }
                            if (!voiceStore.realtimeVoiceNotice.isNullOrBlank()) {
                                val noticeColor =
                                    if (voiceStore.realtimeVoiceNoticeIsError) paint.orange
                                    else paint.accent
                                Row(
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalAlignment = Alignment.Top,
                                ) {
                                    Glyph(
                                        if (voiceStore.realtimeVoiceNoticeIsError) RI.Warning
                                        else RI.CheckCircle,
                                        noticeColor,
                                        14,
                                    )
                                    Label(
                                        voiceStore.realtimeVoiceNotice.orEmpty(),
                                        11,
                                        if (voiceStore.realtimeVoiceNoticeIsError) paint.orange
                                        else paint.sub,
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Foot(
                if (p.voiceEnabled) {
                    "自定义 STT 经配对网关转发至自选 OpenAI 兼容识别服务（支持本机 SenseVoice / whisper.cpp / SiliconFlow / Groq / OpenAI），同时兼容局域网 TLS 与 E2EE 远程中继。".loc
                } else {
                    "默认关闭，不会请求麦克风权限；开启后可配置自定义语音识别引擎与交互方式。".loc
                }
            )

            Heading("中断保护".loc)
            Panel {
                Toggle(
                    "点击停止时二次确认".loc,
                    p.confirmBeforeStop,
                    "开启后，点击对话停止按钮时会先弹出确认提示，防止误触中断正在运行的任务。".loc,
                ) {
                    p.confirmBeforeStop = it
                }
            }
        }

        if (openVoiceEngine) {
            VoiceSettingsSheet(s = s, close = { openVoiceEngine = false })
        }
    }
}

// --- Expanded Gestures & Tips Guide Sheet ---

@Composable
private fun GuideSheet(full: Boolean, multiple: Boolean, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    Sheet("手势与使用技巧".loc, close) {
        ScrollBody {
            Panel {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 18.dp, horizontal = 16.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        Modifier.size(56.dp)
                            .clip(CircleShape)
                            .background(paint.orange.copy(alpha = 0.14f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Glyph(RI.Lightbulb, paint.orange, 28)
                    }
                    Label("功能速查与手势指南".loc, 17, bold = true, center = true)
                    Label("掌握常用快捷手势、附件菜单与隐蔽效率入口".loc, 12, paint.sub, center = true)
                }
            }

            val sections =
                listOf(
                    "对话列表".loc to
                        buildList {
                            add(
                                "顶部主机标题".loc to
                                    if (multiple) {
                                        "左右轻扫快速切换已配对的电脑；轻点展开主机列表，或长按下滑选择并查看各主机运行状态。".loc
                                    } else {
                                        "轻点可查看当前主机状态或添加更多电脑主机；配对多台主机后支持左右轻扫切换。".loc
                                    }
                            )
                            if (full) {
                                add(
                                    "轻点或长按 +".loc to
                                        "轻点选择项目，已筛选项目时直接在该项目新建；长按直接发起独立会话。也可在「首页界面」开启右下角悬浮新建按钮。".loc
                                )
                                add(
                                    "长按与滑动会话卡片".loc to
                                        "左滑可归档或删除，右滑可置顶；长按支持重命名、移至项目、标为已读/未读、归档与永久删除。".loc
                                )
                            } else {
                                add(
                                    "长按会话卡片".loc to
                                        "在本机置顶或复制标题。更新电脑端网关后可解锁更多会话操作。".loc
                                )
                            }
                            add(
                                "搜索框左侧筛选按钮".loc to
                                    "快速切换列表分组、排序方式、状态筛选、项目聚合，或进入已归档会话只读预览。".loc
                            )
                        },
                    "会话内".loc to
                        listOf(
                            "轻点标题下的轮次".loc to
                                "打开步骤导轨，搜索问题与回复，点按直达对应轮次。".loc,
                            "长按消息与分词引用".loc to
                                "选择任意消息即可分词点选词块引用追问，也可导出 Markdown 文档或精美分享长图。".loc,
                            "轻点右上角概览".loc to
                                "查看上下文占用、文件改动、后台终端任务与最近文档，下拉顶部短条即可收起。".loc,
                            "快速跳转与中断保护".loc to
                                "使用右侧浮动跳转按钮直达顶部、上下轮或最新回复；可在「输入与交互」开启停止二次确认。".loc,
                        ),
                    "输入与交互".loc to
                        buildList {
                            if (full) {
                                add(
                                    "模型胶囊手势".loc to
                                        "轻点轮换首选与次选模型；长按上滑任选可用模型，向右滑动快捷切换推理强度。".loc
                                )
                            }
                            add(
                                "轻点 + 附件菜单".loc to
                                    "默认拉起 4 键与快捷相册网格（支持横滑多选与批注）；可在「输入与交互」切换为轻量气泡菜单。".loc
                            )
                            add(
                                "输入 / 与 @".loc to
                                    "输入 / 调出内置斜杠命令与本地快捷模板；输入 @ 快速引用项目文件。".loc
                            )
                            add(
                                "追加或排队".loc to
                                    "运行中轻点遵循默认策略，长按发送键 0.38 秒蓄力可随时立即追加到本轮。".loc
                            )
                        },
                    "网络与本地存储".loc to
                        listOf(
                            "局域网与 E2EE 中继自动切换".loc to
                                "同局域网优先走 TLS 证书锁定直连，离开后自动切入端到端加密中继；可在「设置 → 网络」测速重连与导出脱敏诊断报告。".loc,
                            "本地滚动缓存管理".loc to
                                "可在「设置 → 文件与存储」自定义会话缓存保留时长与媒体缓存上限，或随时一键清空本机缓存。".loc,
                        ),
                )

            sections.forEach { (sectionTitle, entries) ->
                Heading(sectionTitle)
                Panel {
                    entries.forEachIndexed { i, (name, text) ->
                        if (i > 0) DividerLine(16)
                        Line(name, sub = text)
                    }
                }
            }
        }
    }
}
