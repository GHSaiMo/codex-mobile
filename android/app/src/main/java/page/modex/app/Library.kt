package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.*

private val tabs =
    linkedMapOf(
        "MCP" to "mcp",
        "技能" to "skills",
        "插件" to "plugins",
        "定时" to "scheduling",
        "任务" to "terminals",
    )
private val searchHints = listOf("MCP 服务或工具名称", "技能名称或描述", "插件名称或描述", "定时任务或提示词", "命令或会话标题")

@Composable
fun SkillsPicker(room: Room, close: () -> Unit) = LibrarySheet(room.s, room.row, close, room)

// Search, segments and the contextual skill picker follow Multigravity's
// McpSkillsSheet. Capabilities are supplied by the paired gateway.
@Composable
fun LibrarySheet(s: Session, chat: Obj?, close: () -> Unit, room: Room? = null) {
    var page by remember { mutableStateOf(if (room == null) "MCP" else "技能") }
    var market by remember(page) { mutableStateOf(false) }
    val kind = if (market) "market" else tabs.getValue(page)
    var serial by remember { mutableIntStateOf(0) }
    var q by remember(page) { mutableStateOf("") }
    val focus = LocalFocusManager.current
    val thread = chat?.id.orEmpty()
    Sheet(
        "工具与任务看板",
        close,
        trailing = { IconButton({ serial++ }) { Glyph(RI.Refresh, desc = "刷新看板") } },
    ) {
        if (!s.access.full) {
            EmptyView("此设备没有看板权限", icon = RI.Lock)
            return@Sheet
        }
        Segment(tabs.keys.toList(), page, Modifier.padding(horizontal = 16.dp, vertical = 7.dp)) {
            focus.clearFocus()
            page = it
        }
        if (page == "插件" && s.access.allows("pluginLifecycle")) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Pill("已安装", !market) { market = false }
                Pill("插件市场", market) { market = true }
            }
        }
        val term = q.trim()
        Box(Modifier.weight(1f).fillMaxWidth()) {
            key(kind, serial) {
                if (kind == "scheduling") ScrollBody { Schedules(s, chat, term) }
                else
                    Fetch(
                        s.revision,
                        {
                            s.library(
                                kind,
                                if (kind in setOf("mcp", "skills", "terminals")) thread else "",
                            )
                        },
                    ) { data ->
                        if (kind == "terminals")
                            ScrollBody { TerminalGroups(s, data.obj(), chat?.id, term) }
                        else ResourceList(s, thread, kind, data.rows(), term, room)
                    }
            }
        }
        if (room != null && kind == "skills" && room.skills.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 15.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Label("已选 ${room.skills.size} / 8", 14, paint.sub, modifier = Modifier.weight(1f))
                Pill("返回输入框", true) { close() }
            }
        }
        Input(
            q,
            { q = it },
            "搜索" + searchHints[tabs.keys.indexOf(page)],
            Modifier.padding(horizontal = 16.dp, vertical = 9.dp).fillMaxWidth(),
            search = true,
            background = paint.card,
        )
    }
}

internal fun Obj.resourceMatches(term: String): Boolean {
    if (term.isBlank() || label.contains(term, true) || str("detail").contains(term, true))
        return true
    val server = this["server"].obj()
    if (
        server["tools"].rows().any {
            it.label.contains(term, true) || it.str("description").contains(term, true)
        }
    )
        return true
    val plugin = this["plugin"].obj()
    return listOf("market", "developer", "category").any { plugin.str(it).contains(term, true) }
}

private fun Obj.serverState() =
    when (str("state")) {
        "connected" -> "已连接"
        "starting" -> "连接中"
        "notStarted" -> "未启动"
        "authenticationRequired" -> "需要登录"
        "failed" -> "连接失败"
        "cancelled" -> "已取消"
        "disabled" -> "已停用"
        else -> if (str("configured") == "false") "配置已停用" else "未报告状态"
    }

private fun Obj.origin() =
    when (str("skillScope")) {
        "user" -> "个人"
        "system" -> "内置"
        "repo" -> "项目"
        "admin" -> "组织"
        "plugin" -> "插件"
        else -> ""
    }

@Composable
private fun ResourceList(
    s: Session,
    thread: String,
    kind: String,
    data: List<Obj>,
    term: String,
    room: Room?,
) {
    val visible = remember(data, term) { data.filter { it.resourceMatches(term) } }
    var selected by remember { mutableStateOf<Obj?>(null) }
    var memory by remember { mutableStateOf(false) }
    val icon =
        when (kind) {
            "skills" -> RI.AutoAwesome
            "mcp" -> RI.Hub
            else -> RI.Extension
        }
    val noun =
        when (kind) {
            "skills" -> "技能"
            "mcp" -> "MCP 服务"
            "market" -> "可安装插件"
            else -> "已安装插件"
        }
    val tint =
        when (kind) {
            "skills" -> paint.orange
            "mcp" -> paint.accent
            else -> paint.blue
        }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (kind == "skills" && term.isEmpty())
            item {
                Panel {
                    Line("记忆", icon = RI.Psychology, tint = paint.accent, sub = "查看索引与使用偏好") {
                        memory = true
                    }
                }
            }
        item { Heading("$noun · ${visible.size}") }
        if (visible.isEmpty())
            item { EmptyView(if (term.isBlank()) "暂无$noun" else "未找到匹配项", icon = icon) }
        items(visible) { row ->
            val server = row["server"].obj()
            val plugin = row["plugin"].obj()
            val status =
                when {
                    kind == "mcp" && server.isNotEmpty() -> server.serverState()
                    kind == "market" && !plugin.flag("installed") -> "可安装"
                    row.flag("enabled") -> "已启用"
                    else -> "已停用"
                }
            val details =
                when (kind) {
                    "skills" -> row.origin()
                    "mcp" -> server.str("release")
                    else -> plugin.str("market")
                }
            val picked = kind == "skills" && room?.skills?.any { it.id == row.id } == true
            Panel {
                Column(
                    Modifier.fillMaxWidth().clickable { selected = row }.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Box(
                            Modifier.size(31.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .background(tint.copy(.11f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Glyph(icon, tint, 17)
                        }
                        Label(row.label, 15, bold = true, modifier = Modifier.weight(1f), lines = 2)
                        if (picked) Glyph(RI.CheckCircle, paint.accent, 20, "已选择")
                        Pill(
                            status,
                            color =
                                when (status) {
                                    "已连接",
                                    "已启用" -> paint.green
                                    "连接失败",
                                    "需要登录" -> paint.orange
                                    else -> paint.sub
                                },
                        )
                        Glyph(RI.ChevronRight, paint.muted, 16)
                    }
                    if (row.str("detail").isNotBlank())
                        Label(row.str("detail"), 13, paint.sub, lines = 3)
                    if (details.isNotEmpty()) Label(details, 12, tint, true, lines = 1)
                    if (kind == "mcp") {
                        val tools =
                            server["tools"].rows().filter { it.label.contains(term, true) }.take(4)
                        if (tools.isNotEmpty())
                            Row(
                                Modifier.horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                tools.forEach { Pill(it.label, color = paint.sub) }
                            }
                    }
                }
            }
        }
    }
    if (memory) MemorySheet(s) { memory = false }
    selected?.let { item -> ResourceDetail(s, thread, kind, item, term, room) { selected = null } }
}

internal data class ResourceOp(val key: String, val label: String, val warning: String)

internal fun resourceActions(a: Access, kind: String, row: Obj): List<ResourceOp> = buildList {
    if (!a.full || row.id.isBlank() || row.str("version").isBlank()) return@buildList
    fun toggle(suffix: String, on: Boolean, body: String) {
        add(ResourceOp((if (on) "disable" else "enable") + suffix, if (on) "停用" else "启用", body))
    }
    when (kind) {
        "mcp" -> {
            val configured = row["server"].obj().str("configured").toBooleanStrictOrNull()
            if (a.allows("mcpAdmin") && configured != null)
                toggle("MCP", configured, "这会修改主机上的 MCP 配置。运行中的服务可能要重新连接才会生效。")
        }
        "skills" ->
            if (a.allows("skillAdmin"))
                toggle("Skill", row.flag("enabled"), "这会改变主机上的技能设置，可能影响其他会话。")
        "plugins",
        "market" -> {
            val info = row["plugin"].obj()
            val installed = info.flag("installed")
            if (installed && a.allows("pluginAdmin") && info.flag("toggle"))
                toggle("Plugin", row.flag("enabled"), "插件可提供工具、技能或自动运行的操作。更改会影响主机上的其他会话。")
            if (a.allows("pluginLifecycle") && info.flag("package")) {
                if (installed)
                    add(ResourceOp("uninstallPlugin", "卸载", "主机上的其他会话也将失去这个插件。请确认相关任务已结束。"))
                else add(ResourceOp("installPlugin", "安装", "插件可能在主机上执行代码、访问文件或连接外部服务。请确认来源可信。"))
            }
        }
    }
}

@Composable
private fun ResourceDetail(
    s: Session,
    thread: String,
    kind: String,
    item: Obj,
    search: String,
    room: Room?,
    close: () -> Unit,
) {
    val server = item["server"].obj()
    val plugin = item["plugin"].obj()
    val ops = resourceActions(s.access, kind, item)
    var op by remember { mutableStateOf<ResourceOp?>(null) }
    var filter by remember {
        mutableStateOf(
            if (
                !item.label.contains(search, true) &&
                    server["tools"].rows().any { it.label.contains(search, true) }
            )
                search
            else ""
        )
    }
    val threads = kind == "skills" || kind == "mcp"
    Sheet(item.label, close) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            item {
                Panel {
                    if (item.str("detail").isNotEmpty())
                        SelectionContainer {
                            Label(item.str("detail"), 15, modifier = Modifier.padding(14.dp))
                        }
                    if (kind == "skills") {
                        Line("范围", item.origin().ifBlank { "未报告" }, RI.AutoAwesome)
                        Line("状态", if (item.flag("enabled")) "已启用" else "已停用")
                    }
                    if (kind == "mcp") {
                        Line("连接", server.serverState(), RI.Hub)
                        server.str("configured").toBooleanStrictOrNull()?.let {
                            Line("配置", if (it) "开启" else "关闭")
                        }
                        if (server.str("release").isNotBlank()) Line("版本", server.str("release"))
                    }
                    if (plugin.isNotEmpty()) {
                        Line(
                            "状态",
                            if (!plugin.flag("installed")) "未安装"
                            else if (item.flag("enabled")) "已启用" else "已停用",
                        )
                        for ((key, label) in
                            listOf(
                                "market" to "来源",
                                "release" to "版本",
                                "available" to "可用版本",
                                "developer" to "开发者",
                                "category" to "分类",
                                "restriction" to "限制",
                            )) if (plugin.str(key).isNotBlank()) Line(label, plugin.str(key))
                    }
                }
            }
            if (room != null && kind == "skills" && item.flag("enabled"))
                item {
                    val picked = room.skills.any { it.id == item.id }
                    Solid(
                        if (picked) "从输入框移除" else "添加到输入框",
                        Modifier.fillMaxWidth(),
                        RI.AutoAwesome,
                        room.ready && (picked || room.skills.size < 8),
                    ) {
                        room.skills =
                            if (picked) room.skills.filterNot { it.id == item.id }
                            else room.skills + item
                        close()
                    }
                }
            if (ops.isNotEmpty())
                item {
                    Panel {
                        ops.forEach { action ->
                            Line(
                                action.label,
                                icon =
                                    if (action.key.contains("install", true)) RI.Extension
                                    else RI.PowerSettingsNew,
                                tint =
                                    if (action.key == "uninstallPlugin") paint.red else paint.accent,
                            ) {
                                op = action
                            }
                        }
                    }
                }
            if (kind == "mcp") {
                if ("tools" !in server) item { Foot("电脑未返回工具明细。请在网关核对 MCP 详情权限。") }
                else {
                    val tools =
                        server["tools"].rows().filter {
                            it.label.contains(filter, true) ||
                                it.str("description").contains(filter, true)
                        }
                    item {
                        Heading("工具 · ${tools.size}")
                        Input(
                            filter,
                            { filter = it },
                            "搜索此服务的工具",
                            Modifier.fillMaxWidth(),
                            search = true,
                            background = paint.card,
                        )
                    }
                    items(tools) { tool -> MCPTool(tool) }
                }
            }
        }
        op?.let { choice ->
            Confirm(
                "${choice.label}「${item.label}」？",
                choice.warning,
                choice.label,
                { op = null },
                choice.key == "uninstallPlugin",
            ) {
                op = null
                if (!s.busy && choice in resourceActions(s.access, kind, item)) {
                    s.post(
                        action(
                            choice.key,
                            "thread" to thread.takeIf { threads },
                            "entry" to item.id,
                            "version" to item.str("version"),
                        )
                    ) { receipt ->
                        if (choice.key == "disableSkill" && room != null)
                            room.skills = room.skills.filterNot { it.id == item.id }
                        if (receipt.flag("needsLogin")) s.notify("请在电脑完成插件的账号授权。")
                        close()
                    }
                }
            }
        }
    }
}

@Composable
private fun MCPTool(tool: Obj) {
    var expanded by remember(tool) { mutableStateOf(false) }
    Panel {
        Line(
            tool.label,
            icon = RI.Build,
            sub = if (expanded) "" else tool.str("description"),
            end = { Glyph(if (expanded) RI.ExpandLess else RI.ExpandMore, paint.muted) },
        ) {
            expanded = !expanded
        }
        if (expanded) {
            if (tool.str("description").isNotBlank())
                SelectionContainer {
                    Label(
                        tool.str("description"),
                        14,
                        paint.sub,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 5.dp),
                    )
                }
            for (parameter in tool["parameters"].rows()) {
                DividerLine(12)
                Line(
                    parameter.label,
                    parameter.str("type") + if (parameter.flag("required")) " · 必填" else "",
                )
            }
            if (tool.flag("limited")) Foot("参数说明不完整，请在电脑核对。")
        }
    }
}

private val memoryNames = mapOf("feature" to "记忆功能", "use" to "使用已有记忆", "generate" to "生成新记忆")

private fun Obj.preference(key: String) =
    when (str(key)) {
        "true" -> "开启"
        "false" -> "关闭"
        else -> "继承"
    }

@Composable
fun MemorySheet(s: Session, close: () -> Unit) {
    var serial by remember { mutableIntStateOf(0) }
    Sheet(
        "记忆",
        close,
        trailing = { IconButton({ serial++ }) { Glyph(RI.Refresh, desc = "刷新记忆状态") } },
    ) {
        ScrollBody {
            Fetch(serial to s.revision, { s.library("memory") }) { data ->
                val row = data.rows().firstOrNull { it.id == "memory" }
                val memory = row?.get("memory").obj()
                if (row == null || memory.isEmpty()) {
                    EmptyView("电脑未提供记忆状态", icon = RI.Psychology)
                    return@Fetch
                }
                val actual = memory["effective"].obj()
                val user = memory["user"].obj()
                val admin =
                    s.access.allows("memoryAdmin") &&
                        row.str("version").isNotBlank() &&
                        "user" in memory
                var choice by remember { mutableStateOf<Pair<String, String>?>(null) }
                Panel {
                    Line(
                        "索引状态",
                        when (memory.str("ready")) {
                            "true" -> "已就绪"
                            "false" -> "准备中"
                            else -> "未知"
                        },
                        RI.Psychology,
                    )
                    memory.int("count")?.let { Line("记忆条目", it.toString()) }
                }
                Heading("主机偏好")
                memoryNames.forEach { (key, name) ->
                    Panel {
                        Line(
                            name,
                            user.preference(key),
                            sub =
                                actual
                                    .str(key)
                                    .toBooleanStrictOrNull()
                                    ?.let { "当前生效 · " + if (it) "开启" else "关闭" }
                                    .orEmpty(),
                        )
                        if (admin)
                            Row(
                                Modifier.padding(start = 14.dp, bottom = 12.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                listOf("继承", "开启", "关闭").forEach { label ->
                                    Pill(label, user.preference(key) == label) {
                                        if (user.preference(key) != label) choice = key to label
                                    }
                                }
                            }
                    }
                }
                Foot(if (admin) "修改会影响主机上的 Codex，关闭记忆不会删除已保存的内容。" else "当前设备仅可查看主机的记忆设置。")
                choice?.let { (key, label) ->
                    Confirm(
                        "更改「${memoryNames[key]}」？",
                        "电脑偏好将变为「$label」。该设置可能影响其他对话。",
                        "确认更改",
                        { choice = null },
                    ) {
                        choice = null
                        val change =
                            when (label) {
                                "开启" -> "enableMemory"
                                "关闭" -> "disableMemory"
                                else -> "inheritMemory"
                            }
                        if (admin)
                            s.post(action(change, "entry" to key, "version" to row.str("version")))
                    }
                }
            }
        }
    }
}
