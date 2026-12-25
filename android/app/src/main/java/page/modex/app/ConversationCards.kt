package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*

@Composable
fun MenuEntry(text: String, icon: ImageVector, danger: Boolean = false, action: () -> Unit) {
    DropdownMenuItem(
        text = { Label(text, 15, if (danger) paint.red else paint.ink) },
        leadingIcon = { Glyph(icon, if (danger) paint.red else paint.blue) },
        onClick = action,
    )
}

private fun projectKey(id: String) = id.ifEmpty { "_independent" }

fun projectRows(s: Session): List<Obj> {
    val top = s.prefs.list(s.key("pinnedProjects"))
    val order = s.prefs.list(s.key("projectOrder"))
    val entries =
        listOf(fields("id" to "", "name" to "独立会话")) +
            s.snapshot.projects.filter { it.id.isNotEmpty() }
    return entries
        .distinctBy { it.id }
        .sortedWith(
            compareByDescending<Obj> { projectKey(it.id) in top }
                .thenBy { order.indexOf(projectKey(it.id)).takeIf { i -> i >= 0 } ?: Int.MAX_VALUE }
        )
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun GroupLine(
    s: Session,
    id: String,
    rows: List<Obj>,
    project: Boolean,
    collapsed: Boolean,
    toggle: () -> Unit,
    filter: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    val pin = s.key("pinnedProjects")
    val key = projectKey(id)
    val pinned = key in s.prefs.list(pin)
    val projects = projectRows(s)
    val entry = projects.firstOrNull { it.id == id }
    val available = s.access.full && project && entry != null && !entry.flag("unavailable")
    val ids = projects.map { projectKey(it.id) }
    val index = ids.indexOf(key)
    fun move(offset: Int) {
        val next = ids.toMutableList()
        next.add(index + offset, next.removeAt(index))
        s.prefs.save(s.key("projectOrder"), next)
        menu = false
    }
    Box {
        Row(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(13.dp))
                .background(paint.soft)
                .combinedClickable(
                    onClick = toggle,
                    onLongClick = if (project) ({ menu = true }) else null,
                )
                .padding(horizontal = 7.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Glyph(if (collapsed) RI.ChevronRight else RI.ExpandMore, paint.sub)
            Glyph(if (!project) RI.Adjust else if (id.isBlank()) RI.Forum else RI.Folder, size = 16)
            if (pinned && project) Glyph(RI.PushPin, paint.orange, 14)
            Label(
                if (project) s.snapshot.projectName(id) else id,
                14,
                bold = true,
                lines = 1,
                modifier = Modifier.weight(1f, fill = false),
            )
            Label(rows.size.toString(), 11, paint.sub, true)
            Spacer(Modifier.weight(.1f))
            val unread = rows.count { it.flag("unread") }
            if (unread > 0 && collapsed) Label("$unread 未读", 12, paint.accent)
            if (available)
                Box(
                    Modifier.size(30.dp)
                        .clip(CircleShape)
                        .background(paint.blue.copy(.08f))
                        .clickable { s.draft(id) },
                    contentAlignment = Alignment.Center,
                ) {
                    Glyph(RI.Add, paint.blue, 17, "在当前项目新建会话")
                }
        }
        if (project)
            DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
                if (available)
                    MenuEntry("在此工作区新建会话", RI.AddComment) {
                        menu = false
                        s.draft(id)
                    }
                MenuEntry("仅看此工作区", RI.FilterList) {
                    menu = false
                    filter()
                }
                DividerLine()
                MenuEntry(if (pinned) "取消置顶" else "置顶工作区", RI.PushPin) {
                    s.prefs.toggle(pin, key)
                    menu = false
                }
                fun canMove(i: Int) = i in ids.indices && (ids[i] in s.prefs.list(pin)) == pinned
                if (index >= 0 && canMove(index - 1))
                    MenuEntry("上移工作区", RI.ArrowUpward) { move(-1) }
                if (index >= 0 && canMove(index + 1))
                    MenuEntry("下移工作区", RI.ArrowDownward) { move(1) }
            }
    }
}

internal fun Snapshot.newChatTarget(filter: String?): String? =
    when {
        filter == null -> null
        filter.isEmpty() -> filter.takeUnless { raw.flag("projectsPartial") }
        else -> projects.find { it.id == filter && !it.flag("unavailable") }?.id
    }

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ConversationCard(
    s: Session,
    row: Obj,
    archived: Boolean,
    pinned: Boolean,
    tray: MutableState<String?>,
    filter: (String) -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf("") }
    val project = row.str("project")
    val title = row.title
    val badge = row.badge()
    val context = LocalContext.current
    val unread = row.flag("unread")
    CardSwipe(
        row.id,
        archived,
        s.access.full && !row.flag("active") && !s.busy,
        pinned,
        tray,
        pin = { confirm = "pin" },
        archive = { confirm = if (archived) "unarchive" else "archive" },
        delete = { confirm = "delete" },
    ) { closeTray ->
        Column(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(16.dp))
                .background(
                    if (archived) paint.card
                    else if (s.chat?.id == row.id) paint.accent.copy(.14f) else paint.soft
                )
                .combinedClickable(
                    onClick = {
                        if (!closeTray()) {
                            if (archived) menu = true else s.open(row)
                        }
                    },
                    onLongClick = {
                        closeTray()
                        menu = true
                    },
                )
                .padding(horizontal = 14.dp, vertical = 11.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                if (pinned && !archived) Glyph(RI.PushPin, paint.orange, 15)
                else if (row.flag("unread"))
                    Box(Modifier.size(7.dp).clip(CircleShape).background(paint.accent))
                if (row.flag("fork")) Glyph(RI.AccountTree, paint.accent, 15, "分支")
                if (!archived && s.drafts.contains(row)) Label("草稿", 12, paint.orange, true)
                Label(title, 16, bold = true, modifier = Modifier.weight(1f), lines = 1)
                if (badge.isNotBlank()) {
                    val tint =
                        when (badge) {
                            "异常" -> paint.red
                            "运行中" -> paint.green
                            else -> paint.blue
                        }
                    Label(
                        badge,
                        11,
                        tint,
                        true,
                        Modifier.clip(RoundedCornerShape(6.dp))
                            .background(tint.copy(.12f))
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                    )
                }
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Glyph(if (project.isBlank()) RI.Forum else RI.FolderOpen, paint.muted, 15)
                val branch =
                    row.str("branch").takeIf { s.prefs.bool("branches", true) && it.isNotBlank() }
                val caption =
                    listOfNotNull(s.snapshot.projectName(project), branch).joinToString(" · ")
                Label(
                    caption,
                    12,
                    paint.muted,
                    modifier =
                        Modifier.weight(1f)
                            .then(
                                if (s.prefs.bool("projectTap") && !archived)
                                    Modifier.clickable { filter(project) }
                                else Modifier
                            ),
                    lines = 1,
                )
                val model = row.str("model").takeIf { s.prefs.bool("showModel", true) }
                val meta =
                    listOfNotNull(model, compactTime(row.int("updated")))
                        .filter { it.isNotEmpty() }
                        .joinToString(" · ")
                Label(meta, 12, paint.muted, modifier = Modifier.widthIn(max = 188.dp), lines = 1)
            }
        }
        DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
            if (!archived) {
                MenuEntry(if (pinned) "取消置顶" else "置顶", RI.PushPin) {
                    s.prefs.toggle(s.key("pin"), row.id)
                    menu = false
                }
                if (s.access.full) {
                    MenuEntry("重命名", RI.DriveFileRenameOutline) {
                        confirm = "rename"
                        menu = false
                    }
                    if (!s.snapshot.raw.flag("projectsPartial"))
                        MenuEntry("移至项目", Icons.AutoMirrored.Rounded.DriveFileMove) {
                            confirm = "moveProject"
                            menu = false
                        }
                    if (!row.flag("active")) {
                        MenuEntry("归档", RI.Archive) {
                            confirm = "archive"
                            menu = false
                        }
                        MenuEntry(
                            if (unread) "标为已读" else "标为未读",
                            if (unread) RI.MarkEmailRead else RI.MarkEmailUnread,
                        ) {
                            s.post(
                                action(
                                    if (unread) "markRead" else "markUnread",
                                    "thread" to row.id,
                                )
                            )
                            menu = false
                        }
                    }
                }
                MenuEntry("仅看此工作区", RI.FilterList) {
                    filter(project)
                    menu = false
                }
            } else if (s.access.full && !row.flag("active")) {
                MenuEntry("取消归档", RI.Unarchive) {
                    confirm = "unarchive"
                    menu = false
                }
            }
            MenuEntry("复制会话 ID", RI.ContentCopy) {
                context.copyText(row.id)
                menu = false
            }
            MenuEntry("复制标题", RI.ContentCopy) {
                context.copyText(title)
                menu = false
            }
            if (s.access.full && !row.flag("active")) {
                MenuEntry("删除", RI.Delete, danger = true) {
                    confirm = "delete"
                    menu = false
                }
            }
        }
        when (confirm) {
            "rename" ->
                EditDialog("重命名会话", title, "输入新标题", { confirm = "" }) {
                    s.post(action("rename", "thread" to row.id, "text" to it))
                    confirm = ""
                }
            "moveProject" -> {
                val choices = projectRows(s).filter { !it.flag("unavailable") }
                AlertDialog(
                    onDismissRequest = { confirm = "" },
                    title = { Label("移至项目", 18, bold = true) },
                    text = {
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            choices.forEach { target ->
                                val isCurrent = target.id == project
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(RoundedCornerShape(10.dp))
                                        .clickable {
                                            confirm = ""
                                            if (!isCurrent) {
                                                s.post(
                                                    action(
                                                        "moveProject",
                                                        "thread" to row.id,
                                                        "project" to target.id,
                                                    )
                                                )
                                            }
                                        }
                                        .padding(horizontal = 10.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Glyph(
                                        if (target.id.isEmpty()) RI.Forum else RI.Folder,
                                        if (isCurrent) paint.brand else paint.sub,
                                        18,
                                    )
                                    Label(
                                        if (target.id.isEmpty()) "移出项目（独立会话）" else target.label,
                                        15,
                                        bold = isCurrent,
                                        modifier = Modifier.weight(1f),
                                        lines = 1,
                                    )
                                    if (isCurrent) Glyph(RI.Check, paint.brand, 17)
                                }
                            }
                        }
                    },
                    confirmButton = {
                        TextButton(onClick = { confirm = "" }) { Text("取消") }
                    },
                    containerColor = paint.card,
                )
            }
            "pin" ->
                Confirm(
                    if (pinned) "确定取消置顶此会话吗？" else "确定置顶此会话吗？",
                    if (pinned) title else "置顶后该会话将固定显示在会话列表顶部。",
                    if (pinned) "取消置顶" else "置顶会话",
                    { confirm = "" },
                ) {
                    s.prefs.toggle(s.key("pin"), row.id)
                    confirm = ""
                }
            "delete" ->
                Confirm(
                    if (archived) "确定永久删除此归档会话吗？" else "确定删除此会话吗？",
                    "此操作将永久删除会话记录且无法撤销。",
                    "删除",
                    { confirm = "" },
                    danger = true,
                ) {
                    s.post(action("delete", "thread" to row.id)) {
                        if (s.chat?.id == row.id) s.chat = null
                    }
                    confirm = ""
                }
            "archive", "unarchive" ->
                Confirm(
                    if (archived) "确定取消归档此会话吗？" else "确定归档此会话吗？",
                    if (archived) title else "归档后该会话将移入「已归档」，随时可查看或恢复。",
                    if (archived) "取消归档" else "归档会话",
                    { confirm = "" },
                ) {
                    s.post(action(confirm, "thread" to row.id)) {
                        if (!archived && s.chat?.id == row.id) s.chat = null
                    }
                    confirm = ""
                }
        }
    }
}

@Composable
fun NewChat(s: Session, dismiss: () -> Unit) {
    val projects = projectRows(s)
    val counts = s.snapshot.chats.groupingBy { it.str("project") }.eachCount()
    Sheet("新建会话", dismiss) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 19.dp, vertical = 12.dp)) {
            Label("选择项目或工作区发起新会话", 13, paint.sub, modifier = Modifier.weight(1f))
            Label("${projects.size - 1} 个项目", 13, paint.sub)
        }
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(horizontal = 15.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(projects, key = { projectKey(it.id) }) { project ->
                val solo = project.id.isBlank()
                val disabled = project.flag("unavailable")
                val tint = if (solo) paint.accent else paint.blue
                Row(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(17.dp))
                        .background(paint.card)
                        .clickable(enabled = !disabled) { s.draft(project.id) }
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(13.dp),
                ) {
                    Box(
                        Modifier.size(41.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(tint.copy(.1f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Glyph(if (solo) RI.Forum else RI.Folder, tint, 21)
                    }
                    Column(Modifier.weight(1f)) {
                        Label(project.label, 16, bold = true, lines = 1)
                        Label(
                            when {
                                disabled -> "工作目录暂不可用"
                                s.drafts.newIn(project.id) -> "有未发送的草稿"
                                solo -> "不关联已有项目"
                                else -> "已载入 ${counts[project.id] ?: 0} 条会话"
                            },
                            12,
                            paint.sub,
                        )
                    }
                    Glyph(
                        if (disabled) RI.Lock else RI.AddCircle,
                        if (disabled) paint.muted else tint,
                    )
                }
            }
            if (s.snapshot.raw.flag("projectsPartial")) item { Foot("项目列表未完整载入，请返回首页下拉刷新。") }
        }
    }
}
