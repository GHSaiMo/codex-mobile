package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.MenuBook
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*

private val grants =
    listOf(
        "documents" to "回复中的文档和图片",
        "files" to "工作区文件名搜索",
        "workspace" to "工作区内容预览",
        "review" to "一次性命令审批与回答问题",
        "changes" to "会话改动与补丁",
        "patchApproval" to "文件改动审批",
        "goals" to "管理会话目标",
        "terminalCommands" to "查看后台命令",
        "terminalStop" to "停止后台命令",
        "compact" to "压缩上下文",
        "turnSpeed" to "单轮速度",
        "permissionModes" to "切换会话权限",
        "fullAccess" to "选择完全访问",
        "cockpitQuotas" to "Cockpit Tools 备用配额",
        "usageHistory" to "Token 历史",
        "mcpDetails" to "MCP 工具详情",
        "mcpAdmin" to "管理 MCP 配置",
        "skillAdmin" to "管理个人技能",
        "memoryAdmin" to "管理记忆偏好",
        "pluginAdmin" to "启停插件",
        "pluginLifecycle" to "安装与卸载插件",
        "schedules" to "读取定时任务",
        "scheduleAdmin" to "管理定时任务",
    )
private val Access.caption
    get() =
        when {
            changed -> "账号已变更"
            full -> "全部对话"
            scope.isBlank() -> "仅概览"
            else -> "指定对话"
        }

@Composable
fun Settings(s: Session, dismiss: () -> Unit) {
    val p = s.prefs
    val context = LocalContext.current
    var page by remember { mutableStateOf("") }
    val close = { page = "" }
    Sheet("设置", dismiss) {
        ScrollBody {
            Heading("设备配对")
            Panel {
                Line(
                    "已配对主机",
                    s.host,
                    end = {
                        Glyph(
                            RI.CheckCircle,
                            if (s.mobile.issue == null) paint.green else paint.orange,
                            16,
                        )
                        Glyph(RI.ChevronRight, paint.muted)
                    },
                ) {
                    page = "主机"
                }
                DividerLine(15)
                Line("连接与权限", s.access.caption) { page = "连接与权限" }
            }
            if (s.access.full) {
                Heading("模型")
                Panel {
                    listOf("首选模型", "次选模型").forEachIndexed { index, label ->
                        val choice = s.favorites.getOrNull(index)
                        Line(
                            label,
                            choice?.label ?: "未选择",
                            detailTint = paint.accent,
                            end = { Glyph(RI.UnfoldMore, paint.accent, 16) },
                        ) {
                            page = label
                        }
                        DividerLine(15)
                    }
                    Line("可用模型", s.models.size.takeIf { it > 0 }?.toString().orEmpty()) {
                        page = "可用模型"
                    }
                }
                Foot("新会话默认使用首选模型。轻点底部胶囊切换常用模型，长按上滑选择模型，向右选择强度。")
                Heading("扩展与能力")
                Panel {
                    Line("工具与任务看板", "MCP · 技能 · 插件") { page = "工具" }
                    DividerLine(15)
                    Line("全局记忆") { page = "记忆" }
                    DividerLine(15)
                    Line("账户与配额") { page = "配额" }
                    DividerLine(15)
                    Line("已归档会话") { s.modal = "archive" }
                }
            }
            Heading("外观与界面")
            Panel {
                Segment(
                    listOf("跟随系统", "浅色", "深色"),
                    p.text("theme", "跟随系统"),
                    Modifier.padding(13.dp),
                ) {
                    p.set("theme", it)
                }
                DividerLine(15)
                for (entry in listOf("首页界面", "对话界面", "输入与交互")) {
                    Line(entry) { page = entry }
                    if (entry != "输入与交互") DividerLine(15)
                }
            }
            Heading("帮助")
            Panel {
                Line("功能速查与手势指南", icon = RI.Lightbulb) { page = "指南" }
                DividerLine(15)
                Line("使用指南", icon = Icons.AutoMirrored.Rounded.MenuBook) {
                    context.openSite(
                        "https://github.com/GHSaiMo/codex-mobile/blob/main/docs/GUIDE_ZH.md"
                    )
                }
            }
            Heading("关于")
            Panel {
                Line("Modex", BuildConfig.VERSION_NAME + " (" + BuildConfig.VERSION_CODE + ")")
                DividerLine(15)
                Line("GitHub 项目") { context.openSite("https://github.com/GHSaiMo/codex-mobile") }
                DividerLine(15)
                Line("Multigravity", "兄弟产品") {
                    context.openSite("https://github.com/GHSaiMo/antigravity-mobile")
                }
                DividerLine(15)
                Line("开源许可") { page = "许可" }
            }
        }
        when (page) {
            "主机" -> HostsSheet(s.mobile, close)
            "配额" -> QuotaSheet(s, close)
            "连接与权限" -> AccessSheet(s, close)
            "首选模型",
            "次选模型",
            "可用模型" -> {
                val index = listOf("首选模型", "次选模型").indexOf(page)
                ModelsSheet(
                    s,
                    page,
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
            "首页界面",
            "对话界面",
            "输入与交互" -> DisplaySheet(p, page, close)
            "指南" -> GuideSheet(close)
            "许可" ->
                Sheet("开源许可", close) {
                    ScrollBody {
                        Heading("Modex 与 Multigravity")
                        Foot("Modex 使用 Multigravity 的原生交互和部分界面实现。以下许可随应用分发。")
                        for (file in
                            listOf("LICENSE.txt", "Multigravity-LICENSE.txt", "Apache-2.0.txt")) {
                            val text =
                                remember(file) {
                                    context.assets.open(file).bufferedReader().use { it.readText() }
                                }
                            Heading(file)
                            SelectionContainer { Label(text, 12, paint.sub) }
                        }
                    }
                }
        }
    }
}

@Composable
fun AccessSheet(s: Session, close: () -> Unit) {
    Sheet("连接与权限", close) {
        ScrollBody {
            Heading("当前电脑")
            Panel {
                Line("主机", s.host)
                DividerLine(16)
                Line("共享桌面", s.mobile.issue ?: "已连接")
                DividerLine(16)
                Line("对话控制", s.access.caption)
                if (s.access.scope.isNotEmpty() && !s.access.full) {
                    val row = s.snapshot.chats.find { it.id == s.access.scope }
                    if (row != null) Line("指定对话", row.title)
                }
            }
            Foot("在这台电脑的 Modex 网关打开「已配对设备」，选中本机并保存权限。手机不能自行提高权限。")
            Solid(
                "刷新连接状态",
                Modifier.fillMaxWidth(),
                RI.Refresh,
                !s.mobile.loading,
                filled = false,
            ) {
                s.mobile.refreshNow()
            }
            Heading("已授权能力")
            Panel {
                for ((key, title) in grants) {
                    val allowed = s.access.allows(key)
                    Line(
                        title,
                        end = {
                            if (allowed) Glyph(RI.CheckCircle, paint.green, 17, "已授权")
                            else Glyph(RI.Lock, paint.muted, 16, "未授权")
                        },
                    )
                    if (key != grants.last().first) DividerLine(16)
                }
            }
            Foot("对话内文档和图片预览随对话控制默认开放。跨网络使用请先连接可访问主机局域网地址的 Tailscale 子网。")
        }
    }
}

@Composable
private fun DisplaySheet(p: Preferences, title: String, close: () -> Unit) {
    @Composable
    fun option(key: String, name: String, initial: Boolean, sub: String = "") {
        Toggle(name, p.bool(key, initial), sub) { p.set(key, it) }
    }
    @Composable
    fun options(key: String, group: String, values: List<String>, default: String) {
        Heading(group)
        Panel { Segment(values, p.text(key, default), Modifier.padding(13.dp)) { p.set(key, it) } }
    }
    Sheet(title, close) {
        ScrollBody {
            when (title) {
                "首页界面" -> {
                    options("grouping", "列表分组", listOf("不分组", "项目", "状态"), "不分组")
                    Heading("会话列表")
                    Panel {
                        option("statusBar", "状态筛选", false, "显示已加载的状态、数量和未读标记。")
                        DividerLine(16)
                        option("branches", "分支标签", true)
                        DividerLine(16)
                        option("showModel", "显示模型", true)
                        DividerLine(16)
                        option("projectTap", "轻点项目名筛选", false)
                        DividerLine(16)
                        option("hostTitle", "首页显示当前主机名", true, "配对多台电脑后生效。")
                        DividerLine(16)
                        option("jump", "显示跳到末尾按钮", true)
                    }
                }
                "对话界面" -> {
                    options("tools", "多轮工具调用", listOf("单行摘要", "展开", "省略"), "单行摘要")
                    Foot("仅影响消息流里的工具记录，不会隐藏待回答问题或审批。")
                    options("bubble", "我的消息气泡", listOf("薄荷", "靛蓝", "浅灰"), "薄荷")
                    options("font", "正文字号", listOf("小", "标准", "大", "特大"), "标准")
                    Heading("阅读")
                    Panel {
                        option("rail", "轮次导轨", true)
                        DividerLine(16)
                        option("time", "轮次时间", true)
                        DividerLine(16)
                        option("inline", "预览本地回复图片", true, "仅通过已配对网关读取，外部图片不会自动加载。")
                    }
                }
                else -> {
                    options("delivery", "运行中发送消息", listOf("追加到本轮", "排队等待"), "追加到本轮")
                    Foot("长按发送按钮可临时切换本次操作。")
                    Panel {
                        option("enterSend", "外接键盘回车发送", false, "Shift + Enter 换行。")
                        DividerLine(16)
                        option("haptic", "选择时轻触反馈", true)
                    }
                }
            }
        }
    }
}

@Composable
private fun GuideSheet(close: () -> Unit) {
    Sheet("功能速查与手势指南", close) {
        ScrollBody {
            listOf(
                    "主机与会话" to
                        listOf(
                            "轻点标题" to "切换或添加电脑。也可长按下滑选择主机，或左右轻扫切换。",
                            "长按右上角加号" to "直接创建独立会话。短按选择项目或工作区，发送首条消息后才在电脑新建。",
                            "长按会话卡片" to "置顶、归档、重命名或筛选工作区，具体选项取决于权限。",
                        ),
                    "对话" to
                        listOf(
                            "轻点标题第二行" to "打开轮次大纲，搜索提问或回复。拖动右侧导轨快速定位。",
                            "长按消息" to "复制、选取或引用内容。运行中的问题可以直接在输入区上方回答。",
                            "模型胶囊" to "短按切换两个常用模型，长按上滑选模型，再向右选择推理强度。",
                            "追加与排队" to "追加只发给正在运行的原轮次。排队后可在电脑或手机管理。",
                        ),
                    "权限与恢复" to
                        listOf(
                            "电脑端授权" to "只有电脑能扩大访问范围。额外能力可在「连接与权限」核对。",
                            "连接中断" to "重新进入前台会自动获取状态和最新消息。没有收到回执时请先核对电脑。",
                        ),
                )
                .forEach { (section, entries) ->
                    Heading(section)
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
