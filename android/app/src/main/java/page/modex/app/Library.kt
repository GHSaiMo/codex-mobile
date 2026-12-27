package page.modex.app

import android.widget.Toast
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private val tabKeys = listOf("mcp", "skills", "plugins", "scheduling", "terminals")

private fun tabLabel(key: String): String =
    when (key) {
        "mcp" -> "MCP"
        "skills" -> "技能".loc
        "plugins" -> "插件".loc
        "scheduling" -> "定时".loc
        "terminals" -> "任务".loc
        else -> key
    }

private fun tabSearchHint(key: String): String =
    when (key) {
        "mcp" -> "搜索 MCP 服务或工具名称".loc
        "skills" -> "搜索技能名称或描述".loc
        "plugins" -> "搜索插件名称或描述".loc
        "scheduling" -> "搜索定时任务或提示词".loc
        "terminals" -> "搜索命令或会话标题".loc
        else -> "搜索".loc
    }

@Composable
fun SkillsPicker(room: Room, close: () -> Unit) = LibrarySheet(room.s, room.row, close, room)

// Search, segments and the contextual skill picker follow Multigravity's
// McpSkillsSheet. Capabilities are supplied by the paired gateway.
@Composable
fun LibrarySheet(s: Session, chat: Obj?, close: () -> Unit, room: Room? = null) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var tabKey by remember { mutableStateOf(if (room == null) "mcp" else "skills") }
    var market by remember(tabKey) { mutableStateOf(false) }
    val kind = if (market) "market" else tabKey
    var serial by remember { mutableIntStateOf(0) }
    var q by remember(tabKey) { mutableStateOf("") }
    var reloadingMcp by remember { mutableStateOf(false) }
    var mcpReloadNotice by remember(tabKey) { mutableStateOf<Pair<String, Boolean>?>(null) }
    val focus = LocalFocusManager.current
    val thread = chat?.id.orEmpty()

    val canReloadMcp = kind == "mcp" && s.access.full && s.access.allows("mcpAdmin")

    fun triggerReloadMcp() {
        if (!canReloadMcp || reloadingMcp) return
        scope.launch {
            reloadingMcp = true
            mcpReloadNotice = null
            try {
                s.postDirect(action("reloadMCP"))
                mcpReloadNotice = "已重载 MCP 服务".loc to true
                Toast.makeText(context, "已重载 MCP 服务".loc, Toast.LENGTH_SHORT).show()
                serial++
            } catch (e: CancellationException) {
                throw e
            } catch (e: GatewayException) {
                val msg =
                    when (e.fault) {
                        Fault.DENIED -> "当前无法重载 MCP 服务，请更新电脑端 Modex 网关后重试。".loc
                        Fault.REJECTED ->
                            "当前桌面网关暂不支持远程重载 MCP 服务，请更新网关或在电脑端刷新。".loc
                        else -> e.notice().loc
                    }
                mcpReloadNotice = msg to false
            } catch (e: Exception) {
                mcpReloadNotice = e.notice().loc to false
            } finally {
                reloadingMcp = false
            }
        }
    }

    val activeTargetRoom = room ?: chat?.let { c -> s.room?.takeIf { it.current && it.id == c.id } }
    val prepareScheduleAction: (() -> Unit)? =
        activeTargetRoom?.let { targetRoom ->
            {
                val prefix = "请先拟定本对话的定时任务，等我确认后再创建或启用。".loc
                if (!targetRoom.draft.startsWith(prefix)) {
                    targetRoom.draft =
                        if (targetRoom.draft.isBlank()) prefix else "$prefix\n${targetRoom.draft}"
                }
                close()
            }
        }

    Sheet(
        "工具与任务看板".loc,
        close,
        trailing = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (canReloadMcp) {
                    IconButton(
                        onClick = { triggerReloadMcp() },
                        enabled = !reloadingMcp,
                    ) {
                        if (reloadingMcp) {
                            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                        } else {
                            Glyph(RI.Sync, paint.accent, desc = "重载 MCP 服务".loc)
                        }
                    }
                }
                IconButton({ serial++ }) { Glyph(RI.Refresh, desc = "刷新看板".loc) }
            }
        },
    ) {
        if (!s.access.full) {
            EmptyView("请更新电脑上的 Modex 网关以查看看板".loc, icon = RI.Lock)
            return@Sheet
        }
        val labels = tabKeys.map(::tabLabel)
        val currentLabel = tabLabel(tabKey)
        Segment(labels, currentLabel, Modifier.padding(horizontal = 16.dp, vertical = 7.dp)) { picked ->
            focus.clearFocus()
            val idx = labels.indexOf(picked)
            if (idx in tabKeys.indices) tabKey = tabKeys[idx]
        }
        if (tabKey == "plugins" && s.access.allows("pluginLifecycle")) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Pill("已安装".loc, !market) { market = false }
                Pill("插件市场".loc, market) { market = true }
            }
        }
        if (kind == "mcp") {
            mcpReloadNotice?.let { (msg, ok) ->
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Glyph(
                        if (ok) RI.CheckCircle else RI.Warning,
                        if (ok) paint.green else paint.orange,
                        15,
                    )
                    Label(msg, 12, if (ok) paint.sub else paint.orange)
                }
            }
        }
        val term = q.trim()
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when (kind) {
                "scheduling" ->
                    key(serial) {
                        ScrollBody {
                            Schedules(s, chat, term, prepareSchedule = prepareScheduleAction)
                        }
                    }
                "terminals" ->
                    AutoRefreshTerminalsTab(
                        s = s,
                        chat = chat,
                        q = term,
                        serial = serial,
                        onOpen = { target ->
                            close()
                            s.open(target)
                        },
                    )
                else ->
                    key(kind, serial) {
                        Fetch(
                            s.revision,
                            {
                                s.library(
                                    kind,
                                    if (kind in setOf("mcp", "skills")) thread else "",
                                )
                            },
                        ) { data ->
                            ResourceList(s, thread, kind, data.rows(), term, room)
                        }
                    }
            }
        }
        if (room != null && kind == "skills" && room.skills.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 15.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Label(
                    "已选 %d / 8".loc(room.skills.size),
                    14,
                    paint.sub,
                    modifier = Modifier.weight(1f),
                )
                Pill("返回输入框".loc, true) { close() }
            }
        }
        Input(
            q,
            { q = it },
            tabSearchHint(tabKey),
            Modifier.padding(horizontal = 16.dp, vertical = 9.dp).fillMaxWidth(),
            search = true,
            background = paint.card,
        )
    }
}

@Composable
private fun AutoRefreshTerminalsTab(
    s: Session,
    chat: Obj?,
    q: String,
    serial: Int,
    onOpen: (Obj) -> Unit,
) {
    var report by remember { mutableStateOf<Obj?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var refreshTick by remember { mutableIntStateOf(0) }

    LaunchedEffect(s.device.id, chat?.id, s.revision, serial, refreshTick) {
        suspend fun fetchOnce(preserve: Boolean) {
            if (!preserve) error = null
            try {
                report = s.library("terminals", chat?.id.orEmpty()).obj()
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!preserve || report == null) {
                    error = e.notice().loc
                }
            }
        }

        fetchOnce(preserve = report != null)
        // Silent 6-second auto-refresh matching Modex iOS LibraryScreen Tasks tab.
        while (true) {
            delay(6_000L)
            fetchOnce(preserve = true)
        }
    }

    when {
        error != null && report == null ->
            EmptyView("暂时无法加载".loc, error.orEmpty(), RI.CloudOff) { refreshTick++ }
        report == null -> Busy()
        else ->
            ScrollBody {
                TerminalGroups(
                    s = s,
                    report = requireNotNull(report),
                    current = chat?.id,
                    q = q,
                    onOpen = onOpen,
                    onRefresh = { refreshTick++ },
                )
            }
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
        "connected" -> "已连接".loc
        "starting" -> "连接中".loc
        "notStarted" -> "未启动".loc
        "authenticationRequired" -> "需要登录".loc
        "failed" -> "连接失败".loc
        "cancelled" -> "已取消".loc
        "disabled" -> "已停用".loc
        else -> if (str("configured") == "false") "配置已停用".loc else "未报告状态".loc
    }

private fun Obj.origin() =
    when (str("skillScope")) {
        "user" -> "个人".loc
        "system" -> "内置".loc
        "repo" -> "项目".loc
        "admin" -> "组织".loc
        "plugin" -> "插件".loc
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
            "skills" -> "技能".loc
            "mcp" -> "MCP 服务".loc
            "market" -> "可安装插件".loc
            else -> "已安装插件".loc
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
                    Line(
                        "记忆".loc,
                        icon = RI.Psychology,
                        tint = paint.accent,
                        sub = "查看索引与使用偏好".loc,
                    ) {
                        memory = true
                    }
                }
            }
        item { Heading("$noun · ${visible.size}") }
        if (visible.isEmpty())
            item {
                EmptyView(
                    if (term.isBlank()) "暂无%s".loc(noun) else "未找到匹配项".loc,
                    icon = icon,
                )
            }
        items(visible) { row ->
            val server = row["server"].obj()
            val plugin = row["plugin"].obj()
            val status =
                when {
                    kind == "mcp" && server.isNotEmpty() -> server.serverState()
                    kind == "market" && !plugin.flag("installed") -> "可安装".loc
                    row.flag("enabled") -> "已启用".loc
                    else -> "已停用".loc
                }
            val isPositiveStatus =
                (kind == "mcp" && server.str("state") == "connected") ||
                    (kind != "mcp" && !(kind == "market" && !plugin.flag("installed")) && row.flag("enabled"))
            val isWarnStatus =
                kind == "mcp" &&
                    server.str("state") in setOf("failed", "authenticationRequired")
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
                        if (picked) Glyph(RI.CheckCircle, paint.accent, 20, "已选择".loc)
                        Pill(
                            status,
                            color =
                                when {
                                    isPositiveStatus -> paint.green
                                    isWarnStatus -> paint.orange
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
        add(
            ResourceOp(
                (if (on) "disable" else "enable") + suffix,
                if (on) "停用".loc else "启用".loc,
                body,
            )
        )
    }
    when (kind) {
        "mcp" -> {
            val configured = row["server"].obj().str("configured").toBooleanStrictOrNull()
            if (a.allows("mcpAdmin") && configured != null)
                toggle(
                    "MCP",
                    configured,
                    "这会修改主机上的 MCP 配置。运行中的服务可能要重新连接才会生效。".loc,
                )
        }
        "skills" ->
            if (a.allows("skillAdmin"))
                toggle(
                    "Skill",
                    row.flag("enabled"),
                    "这会改变主机上的技能设置，可能影响其他会话。".loc,
                )
        "plugins",
        "market" -> {
            val info = row["plugin"].obj()
            val installed = info.flag("installed")
            if (installed && a.allows("pluginAdmin") && info.flag("toggle"))
                toggle(
                    "Plugin",
                    row.flag("enabled"),
                    "插件可提供工具、技能或自动运行的操作。更改会影响主机上的其他会话。".loc,
                )
            if (a.allows("pluginLifecycle") && info.flag("package")) {
                if (installed)
                    add(
                        ResourceOp(
                            "uninstallPlugin",
                            "卸载".loc,
                            "主机上的其他会话也将失去这个插件。请确认相关任务已结束。".loc,
                        )
                    )
                else
                    add(
                        ResourceOp(
                            "installPlugin",
                            "安装".loc,
                            "插件可能在主机上执行代码、访问文件或连接外部服务。请确认来源可信。".loc,
                        )
                    )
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
                        Line("范围".loc, item.origin().ifBlank { "未报告".loc }, RI.AutoAwesome)
                        Line("状态".loc, if (item.flag("enabled")) "已启用".loc else "已停用".loc)
                    }
                    if (kind == "mcp") {
                        Line("连接".loc, server.serverState(), RI.Hub)
                        server.str("configured").toBooleanStrictOrNull()?.let {
                            Line("配置".loc, if (it) "开启".loc else "关闭".loc)
                        }
                        if (server.str("release").isNotBlank()) Line("版本".loc, server.str("release"))
                    }
                    if (plugin.isNotEmpty()) {
                        Line(
                            "状态".loc,
                            if (!plugin.flag("installed")) "未安装".loc
                            else if (item.flag("enabled")) "已启用".loc else "已停用".loc,
                        )
                        for ((key, label) in
                            listOf(
                                "market" to "来源".loc,
                                "release" to "版本".loc,
                                "available" to "可用版本".loc,
                                "developer" to "开发者".loc,
                                "category" to "分类".loc,
                                "restriction" to "限制".loc,
                            )) if (plugin.str(key).isNotBlank()) Line(label, plugin.str(key))
                    }
                }
            }
            if (room != null && kind == "skills" && item.flag("enabled"))
                item {
                    val picked = room.skills.any { it.id == item.id }
                    Solid(
                        if (picked) "从输入框移除".loc else "添加到输入框".loc,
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
                if ("tools" !in server)
                    item { Foot("电脑未返回工具明细，请更新电脑端网关或刷新重试。".loc) }
                else {
                    val tools =
                        server["tools"].rows().filter {
                            it.label.contains(filter, true) ||
                                it.str("description").contains(filter, true)
                        }
                    item {
                        Heading("%s · %d".loc("工具".loc, tools.size))
                        Input(
                            filter,
                            { filter = it },
                            "搜索此服务的工具".loc,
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
                "%s「%s」？".loc(choice.label, item.label),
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
                        if (receipt.flag("needsLogin")) s.notify("请在电脑完成插件的账号授权。".loc)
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
                    parameter.str("type") +
                        if (parameter.flag("required")) " · %s".loc("必填".loc) else "",
                )
            }
            if (tool.flag("limited")) Foot("参数说明不完整，请在电脑核对。".loc)
        }
    }
}

private val memoryKeys = listOf("feature", "use", "generate")

private fun memoryName(key: String): String =
    when (key) {
        "feature" -> "记忆功能".loc
        "use" -> "使用已有记忆".loc
        "generate" -> "生成新记忆".loc
        else -> key
    }

private fun Obj.preferenceKey(key: String) =
    when (str(key)) {
        "true" -> "on"
        "false" -> "off"
        else -> "inherit"
    }

private fun preferenceLabel(prefKey: String) =
    when (prefKey) {
        "on" -> "开启".loc
        "off" -> "关闭".loc
        else -> "继承".loc
    }

@Composable
fun MemorySheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    var serial by remember { mutableIntStateOf(0) }
    Sheet(
        "全局记忆".loc,
        close,
        trailing = { IconButton({ serial++ }) { Glyph(RI.Refresh, desc = "刷新记忆状态".loc) } },
    ) {
        ScrollBody {
            Fetch(serial to s.revision, { s.library("memory") }) { data ->
                val row = data.rows().firstOrNull { it.id == "memory" }
                val memory = row?.get("memory").obj()
                if (row == null || memory.isEmpty()) {
                    EmptyView("电脑未提供记忆状态".loc, icon = RI.Psychology)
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
                        "索引状态".loc,
                        when (memory.str("ready")) {
                            "true" -> "已就绪".loc
                            "false" -> "准备中".loc
                            else -> "未知".loc
                        },
                        RI.Psychology,
                    )
                    memory.int("count")?.let { Line("记忆条目".loc, it.toString()) }
                }
                Heading("主机偏好".loc)
                memoryKeys.forEach { key ->
                    val name = memoryName(key)
                    val currentPref = user.preferenceKey(key)
                    Panel {
                        Line(
                            name,
                            preferenceLabel(currentPref),
                            sub =
                                actual
                                    .str(key)
                                    .toBooleanStrictOrNull()
                                    ?.let {
                                        "当前生效 · %s".loc(if (it) "开启".loc else "关闭".loc)
                                    }
                                    .orEmpty(),
                        )
                        if (admin)
                            Row(
                                Modifier.padding(start = 14.dp, bottom = 12.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                listOf("inherit", "on", "off").forEach { optionKey ->
                                    Pill(preferenceLabel(optionKey), currentPref == optionKey) {
                                        if (currentPref != optionKey) choice = key to optionKey
                                    }
                                }
                            }
                    }
                }
                Foot(
                    if (admin) "修改会影响主机上的 Codex，关闭记忆不会删除已保存的内容。".loc
                    else "当前设备仅可查看主机的记忆设置。".loc
                )
                choice?.let { (key, optionKey) ->
                    Confirm(
                        "更改「%s」？".loc(memoryName(key)),
                        "电脑偏好将变为「%s」。该设置可能影响其他对话。".loc(preferenceLabel(optionKey)),
                        "确认更改".loc,
                        { choice = null },
                    ) {
                        choice = null
                        val change =
                            when (optionKey) {
                                "on" -> "enableMemory"
                                "off" -> "disableMemory"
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
