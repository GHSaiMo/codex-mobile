package page.modex.app

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.List
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.*
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

fun compactTime(timestamp: Long?): String {
    if (timestamp == null || timestamp <= 0) return ""
    val delta = (System.currentTimeMillis() / 1000 - timestamp).coerceAtLeast(0)
    return when {
        delta < 60 -> "刚刚"
        delta < 3600 -> "${delta / 60} 分钟前"
        delta < 86400 -> "${delta / 3600} 小时前"
        else -> clock(timestamp, "MM-dd")
    }
}

fun clock(time: Long?, pattern: String = "HH:mm"): String {
    if (time == null || time <= 0) return ""
    return runCatching {
            Instant.ofEpochSecond(time)
                .atZone(ZoneId.systemDefault())
                .format(DateTimeFormatter.ofPattern(pattern))
        }
        .getOrDefault("")
}

fun Obj.badge() =
    when (str("state")) {
        "question" -> "等待回答"
        "approval" -> "等待审批"
        "error" -> "异常"
        else -> if (flag("active")) "运行中" else ""
    }

fun Obj.category() =
    when (badge()) {
        "等待审批",
        "等待回答" -> "待处理"
        "" -> "空闲"
        else -> badge()
    }

fun Obj.matches(filter: String) =
    when (filter) {
        "全部" -> true
        "未读" -> flag("unread")
        else -> category() == filter
    }

private class Browser(private val s: Session, val query: String, val archived: Boolean) {
    var extra by mutableStateOf<List<Obj>>(emptyList())
    var cursor by mutableStateOf<String?>(null)
    var error by mutableStateOf<String?>(null)
    var loading by mutableStateOf(false)
    val remote
        get() = s.access.full && (archived || query.isNotBlank())

    val next
        get() = cursor ?: if (remote) "" else s.snapshot.cursor

    fun chats(): List<Obj> {
        val first = if (archived) emptyList() else s.snapshot.chats
        val filtered =
            if (query.isEmpty()) first
            else
                first.filter {
                    it.title.contains(query, true) ||
                        s.snapshot.projectName(it.str("project")).contains(query, true)
                }
        return (filtered + extra).distinctBy { it.id }
    }

    suspend fun fetch() {
        val from = next
        if (!s.access.full || loading || (from.isBlank() && (!remote || cursor != null))) return
        loading = true
        error = null
        try {
            val value =
                s.read(
                        "threads",
                        "archived" to if (archived) "1" else "0",
                        "search" to query,
                        "cursor" to from,
                    )
                    .obj()
            extra = (extra + value["chats"].rows()).distinctBy { it.id }
            cursor = value.str("cursor").takeUnless { it == from }.orEmpty()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice()
        } finally {
            loading = false
        }
    }
}

@Composable
fun MainPages(s: Session) {
    val row = s.chat
    val state = remember { HomeState() }
    val metrics = androidx.compose.ui.platform.LocalConfiguration.current
    val wide = metrics.screenWidthDp >= 840 && metrics.smallestScreenWidthDp >= 600
    if (row != null) BackHandler { s.leaveRoom() }
    if (wide)
        Row(Modifier.fillMaxSize()) {
            Box(Modifier.width((metrics.screenWidthDp * .35f).dp.coerceIn(328.dp, 415.dp))) {
                HomePage(s, state = state)
            }
            VerticalDivider(thickness = .6.dp, color = paint.line)
            Box(Modifier.weight(1f).fillMaxHeight(), contentAlignment = Alignment.Center) {
                if (row != null) key(s.room) { ChatPage(s, row) }
                else
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(15.dp),
                    ) {
                        Logo(73)
                        Label("选择一条会话", 21, bold = true)
                        Label("从左侧打开会话，继续电脑上的工作。", 14, paint.sub)
                        if (s.access.full) Pill("新建会话", true, icon = RI.Add) { s.modal = "new" }
                    }
            }
        }
    else if (row == null) HomePage(s, state = state) else key(s.room) { ChatPage(s, row) }
    fun close() {
        s.modal = ""
    }
    when (s.modal) {
        "settings" -> Settings(s, ::close)
        "hosts" -> HostsSheet(s.mobile, ::close)
        "new" -> NewChat(s, ::close)
        "limits" -> QuotaSheet(s, ::close)
        "tasks" -> Terminals(s, null, ::close)
        "archive" -> Sheet("已归档", ::close) { HomePage(s, archived = true) }
    }
}

private class HomeState {
    val list = LazyListState()
    val search = mutableStateOf("")
    val status = mutableStateOf("全部")
    val project = mutableStateOf<String?>(null)
    val hidden = mutableStateOf(setOf<String>())
    var filter: List<Any?>? = null
    var pages: Browser? = null
    var version: List<Any?>? = null
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun HomePage(
    s: Session,
    archived: Boolean = false,
    state: HomeState = remember { HomeState() },
) {
    val vm = s.mobile
    val p = s.prefs
    val snap = s.snapshot
    val list = state.list
    val scope = rememberCoroutineScope()
    var search by state.search
    var status by state.status
    var project by state.project
    var expanded by remember { mutableStateOf(false) }
    val tray = remember { mutableStateOf<String?>(null) }
    LaunchedEffect(list.isScrollInProgress) { if (list.isScrollInProgress) tray.value = null }
    var hidden by state.hidden
    var refreshing by remember { mutableStateOf(false) }
    var cycle by remember { mutableIntStateOf(0) }
    val q = search.trim()
    val browser =
        remember(q, archived, cycle, s.revision) {
            val next = listOf(q, archived, cycle, s.revision)
            state.pages?.takeIf { state.version == next }
                ?: Browser(s, q, archived).also {
                    state.pages = it
                    state.version = next
                }
        }
    LaunchedEffect(browser) {
        if (browser.remote && browser.cursor == null) {
            if (q.isNotEmpty()) delay(300)
            browser.fetch()
        }
    }
    val grouping = if (archived) "不分组" else p.text("grouping", "不分组")
    val filters = p.bool("statusBar") && !archived
    val all = browser.chats()
    val pins = p.list(s.key("pin"))
    val ordered =
        all.filter {
                (project == null || it.str("project") == project) &&
                    (!filters || it.matches(status))
            }
            .sortedByDescending { it.id in pins }
    val projects = projectRows(s)
    val buckets =
        ordered.groupBy {
            when (grouping) {
                "项目" -> it.str("project")
                "状态" -> it.category()
                else -> ""
            }
        }
    val groups =
        if (grouping == "项目") {
            val order = projects.map { it.id } + buckets.keys
            order.distinct().filter { it in buckets }
        } else buckets.keys.toList()
    LaunchedEffect(q, status, project, grouping) {
        val filter = listOf(q, status, project, grouping)
        if (state.filter != filter) {
            state.filter = filter
            list.scrollToItem(0)
        }
    }
    val focus = LocalFocusManager.current
    val jump by remember {
        derivedStateOf { list.canScrollForward && list.layoutInfo.totalItemsCount > 5 }
    }
    val statusLabels = listOf("全部", "运行中", "待处理", "异常", "未读", "空闲")
    Column(Modifier.fillMaxSize()) {
        if (!archived)
            Row(
                Modifier.fillMaxWidth()
                    .padding(start = 17.dp, end = 17.dp, top = 6.dp, bottom = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RoundButton(RI.Settings, "设置") { s.modal = "settings" }
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    if (list.firstVisibleItemIndex > 0)
                        HostTitle(vm, collapsed = true) { s.modal = "hosts" }
                }
                Box(
                    Modifier.size(43.dp)
                        .clip(CircleShape)
                        .background(paint.card)
                        .border(.65.dp, paint.line, CircleShape)
                        .combinedClickable(
                            onClick = {
                                focus.clearFocus()
                                val target = snap.newChatTarget(project)
                                when {
                                    !s.access.full -> s.notify("新建会话需要电脑端授权「对话控制 · 全部」。")
                                    target != null -> s.draft(target)
                                    else -> s.modal = "new"
                                }
                            },
                            onLongClick = {
                                if (s.access.full) s.draft("") else s.notify(Fault.DENIED.note)
                            },
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    Glyph(RI.Add, if (s.access.full) paint.accent else paint.muted, 26, "新建会话")
                }
            }
        PullToRefreshBox(
            isRefreshing = refreshing,
            onRefresh = {
                scope.launch {
                    refreshing = true
                    try {
                        vm.refresh(true)
                        cycle++
                    } finally {
                        refreshing = false
                    }
                }
            },
            modifier = Modifier.fillMaxSize(),
        ) {
            LazyColumn(
                Modifier.fillMaxSize(),
                state = list,
                contentPadding = PaddingValues(16.dp, 3.dp, 16.dp, 96.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (!archived) {
                    item("main") { HostTitle(vm) { s.modal = "hosts" } }
                    if (s.access.full) item("quota") { QuotaStrip(s) { s.modal = "limits" } }
                    else
                        item("access") {
                            Line(
                                if (s.access.changed) "对话访问已暂停"
                                else if (s.access.scope.isEmpty()) "仅概览 · 在电脑上授权后即可操作对话"
                                else "仅控制指定会话",
                                icon = RI.VerifiedUser,
                                tint = paint.sub,
                            ) {
                                s.modal = "settings"
                            }
                        }
                    vm.issue?.let { item("offline") { Label(it, 13, paint.orange) } }
                    if (snap.raw.flag("projectsPartial"))
                        item("partial") { Label("项目列表未完整载入，请下拉刷新。", 13, paint.orange) }
                    if (s.access.full && all.any { it.flag("active") })
                        item("running") {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(CircleShape)
                                    .background(paint.soft)
                                    .clickable { s.modal = "tasks" }
                                    .padding(horizontal = 13.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Glyph(RI.Terminal, size = 16)
                                Label(
                                    "  ${all.count { it.flag("active") }} 个会话正在运行",
                                    13,
                                    modifier = Modifier.weight(1f),
                                )
                                Label("管理  ›", 13, paint.accent)
                            }
                        }
                    if (filters)
                        item("filters") {
                            Row(
                                Modifier.horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(7.dp),
                            ) {
                                statusLabels.forEach { name ->
                                    val count = all.count { it.matches(name) }
                                    val suffix =
                                        if (count == 0) ""
                                        else
                                            " $count" +
                                                if (name == "全部" && browser.next.isNotBlank()) "+"
                                                else ""
                                    Pill(
                                        name + suffix,
                                        name == status,
                                        if (name == status) paint.accent else paint.sub,
                                    ) {
                                        status = if (name == status) "全部" else name
                                    }
                                }
                            }
                        }
                    if (project != null)
                        item("project") {
                            Pill(snap.projectName(project.orEmpty()), true, icon = RI.Close) {
                                project = null
                            }
                        }
                }
                if (grouping != "不分组" && buckets.isNotEmpty())
                    item("allgroups") {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Label("$grouping 分组", 13, paint.accent, true, Modifier.weight(1f))
                            Label(
                                if (hidden.isEmpty()) "全部收起" else "全部展开",
                                13,
                                paint.accent,
                                modifier =
                                    Modifier.clickable {
                                            hidden =
                                                if (hidden.isEmpty()) buckets.keys else emptySet()
                                        }
                                        .padding(4.dp),
                            )
                        }
                    }
                for (group in groups) {
                    val rows = buckets.getValue(group)
                    if (grouping != "不分组")
                        item("group:$group") {
                            GroupLine(
                                s,
                                group,
                                rows,
                                grouping == "项目",
                                group in hidden,
                                toggle = {
                                    hidden = if (group in hidden) hidden - group else hidden + group
                                },
                                filter = { project = group },
                            )
                        }
                    if (grouping == "不分组" || group !in hidden)
                        items(rows, key = { "row:" + it.id }) { row ->
                            ConversationCard(s, row, archived, row.id in pins, tray) {
                                project = it
                            }
                        }
                }
                if (
                    !archived &&
                        s.access.full &&
                        browser.next.isBlank() &&
                        q.isEmpty() &&
                        !browser.loading
                ) {
                    item("archived") {
                        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                            TextButton(onClick = { s.modal = "archive" }) {
                                Glyph(RI.Archive, paint.sub, 17)
                                Spacer(Modifier.width(6.dp))
                                Label("已归档会话", 14, paint.sub)
                            }
                        }
                    }
                }
                item("footer") {
                    when {
                        browser.loading -> Busy()
                        browser.error != null ->
                            EmptyView("暂时无法读取会话", browser.error.orEmpty()) {
                                scope.launch { browser.fetch() }
                            }
                        browser.next.isNotBlank() ->
                            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                TextButton(onClick = { scope.launch { browser.fetch() } }) {
                                    Text("加载更多会话")
                                }
                            }
                        ordered.isEmpty() ->
                            EmptyView(
                                if (archived && q.isEmpty()) "暂无已归档会话" else "没有匹配的会话",
                                if (all.isEmpty() && q.isEmpty() && !archived)
                                    "从右上角新建，或在电脑上打开 Codex"
                                else "",
                            )
                    }
                }
            }
            if (jump && p.bool("jump", true))
                Box(Modifier.align(Alignment.BottomEnd).padding(end = 17.dp, bottom = 72.dp)) {
                    RoundButton(RI.KeyboardDoubleArrowDown, "跳到末尾", paint.blue, 40) {
                        scope.launch {
                            list.animateScrollToItem(
                                (list.layoutInfo.totalItemsCount - 1).coerceAtLeast(0)
                            )
                        }
                    }
                }
            Box(
                Modifier.align(Alignment.BottomCenter).padding(horizontal = 22.dp, vertical = 12.dp)
            ) {
                Input(
                    search,
                    { search = it },
                    if (archived) "搜索已归档会话…" else "搜索会话或工作区…",
                    Modifier.fillMaxWidth()
                        .shadow(10.dp, CircleShape, spotColor = Color.Black.copy(.15f)),
                    search = true,
                    background = paint.card.copy(.965f),
                ) {
                    if (!archived) {
                        Box {
                            Glyph(
                                RI.FilterList,
                                paint.blue,
                                23,
                                "项目筛选",
                                Modifier.clickable {
                                    focus.clearFocus()
                                    expanded = true
                                },
                            )
                            DropdownMenu(
                                expanded,
                                { expanded = false },
                                modifier = Modifier.heightIn(max = 460.dp),
                                containerColor = paint.card,
                            ) {
                                listOf("不分组", "项目", "状态").forEach { group ->
                                    MenuEntry(
                                        group,
                                        if (group == grouping) RI.Check
                                        else Icons.AutoMirrored.Rounded.List,
                                    ) {
                                        p.set("grouping", group)
                                        expanded = false
                                        hidden = emptySet()
                                    }
                                }
                                DividerLine()
                                MenuEntry("全部项目", RI.Apps) {
                                    project = null
                                    expanded = false
                                }
                                projects.forEach { row ->
                                    MenuEntry(
                                        row.label,
                                        if (row.id == project) RI.Check else RI.FolderOpen,
                                    ) {
                                        project = row.id
                                        expanded = false
                                    }
                                }
                                if (s.access.full)
                                    MenuEntry("已归档", RI.Archive) {
                                        s.modal = "archive"
                                        expanded = false
                                    }
                            }
                        }
                    }
                }
            }
        }
    }
}
