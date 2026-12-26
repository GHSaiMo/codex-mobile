package page.modex.app

import android.text.format.Formatter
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
import androidx.compose.ui.unit.*
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun Terminals(s: Session, chat: Obj?, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    var serial by remember { mutableIntStateOf(0) }
    var q by remember { mutableStateOf("") }
    var report by remember { mutableStateOf<Obj?>(null) }
    var error by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(s.device.id, chat?.id, s.revision, serial) {
        suspend fun loadOnce(preserve: Boolean) {
            if (!preserve) error = null
            try {
                report =
                    if (s.access.full) {
                        s.library("terminals", chat?.id.orEmpty()).obj()
                    } else {
                        val item = requireNotNull(chat)
                        val data = s.read("details", "thread" to item.id).obj()
                        fields(
                            "sections" to listOf(fields("chat" to item, "tasks" to data["tasks"])),
                            "partial" to data.flag("moreTerminals"),
                        )
                    }
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!preserve || report == null) error = e.notice().loc
            }
        }

        loadOnce(preserve = report != null)
        while (true) {
            delay(6_000L)
            loadOnce(preserve = true)
        }
    }

    Sheet(
        "后台任务".loc,
        close,
        trailing = {
            IconButton(onClick = { serial++ }) { Glyph(RI.Refresh, desc = "刷新任务".loc) }
        },
    ) {
        ScrollBody {
            Input(
                q,
                { q = it },
                "搜索命令或会话".loc,
                Modifier.fillMaxWidth(),
                search = true,
                background = paint.card,
            )
            when {
                error != null && report == null ->
                    EmptyView("暂时无法加载".loc, error.orEmpty(), RI.CloudOff) { serial++ }
                report == null -> Busy()
                else ->
                    TerminalGroups(
                        s = s,
                        report = requireNotNull(report),
                        current = chat?.id,
                        q = q,
                        onOpen = { target ->
                            close()
                            s.open(target)
                        },
                        onRefresh = { serial++ },
                    )
            }
        }
    }
}

@Composable
fun TerminalGroups(
    s: Session,
    report: Obj,
    current: String?,
    q: String,
    onOpen: ((Obj) -> Unit)? = null,
    onRefresh: (() -> Unit)? = null,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val scope = rememberCoroutineScope()
    var confirmStopAll by remember { mutableStateOf(false) }
    var stoppingAll by remember { mutableStateOf(false) }
    var batchError by remember { mutableStateOf<String?>(null) }

    val openHandler: (Obj) -> Unit = onOpen ?: { target -> s.open(target) }
    val active =
        s.snapshot.chats.filter {
            it.flag("active") && s.access.permits(it.id) && it.title.contains(q, true)
        }
    val groups =
        report["sections"]
            .rows()
            .mapNotNull { g ->
                val chat = g["chat"].obj()
                val tasks =
                    g["tasks"].rows().filter {
                        it.str("command").contains(q, true) || chat.title.contains(q, true)
                    }
                if (tasks.isEmpty()) null else chat to tasks
            }
            .sortedByDescending { it.first.id == current }

    val stoppable: List<Pair<Obj, Obj>> =
        if (!s.access.allows("terminalStop")) emptyList()
        else
            groups.flatMap { (chat, tasks) ->
                tasks.mapNotNull { task ->
                    if (
                        task.id.isNotEmpty() &&
                            task.str("thread") == chat.id &&
                            task.str("version").isNotEmpty()
                    ) {
                        chat to task
                    } else null
                }
            }

    if (report.flag("partial")) {
        Foot("仅显示已读取的任务。可在对应会话中查看后台终端。".loc)
    }
    if (!batchError.isNullOrBlank()) {
        Label(
            batchError.orEmpty(),
            12,
            paint.orange,
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
        )
    }

    if (stoppable.size >= 2) {
        Panel {
            Row(
                Modifier.fillMaxWidth()
                    .clickable(enabled = !stoppingAll) { confirmStopAll = true }
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (stoppingAll) {
                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    Label("正在停止后台任务…".loc, 15, paint.sub, bold = true)
                } else {
                    Glyph(RI.StopCircle, paint.red, 19)
                    Label(
                        "全部停止后台任务 (%d)".loc(stoppable.size),
                        15,
                        paint.red,
                        bold = true,
                    )
                }
            }
        }
    }

    if (active.isNotEmpty()) {
        Heading("%s · %d".loc("运行中的对话".loc, active.size))
        Panel {
            active.forEachIndexed { idx, chat ->
                if (idx > 0) DividerLine(16)
                Line(
                    chat.title,
                    if (chat.id == current) "当前会话".loc else "",
                    RI.PlayCircle,
                    click = if (chat.id == current) null else ({ openHandler(chat) }),
                )
            }
        }
    }

    if (groups.isEmpty() && active.isEmpty()) {
        EmptyView(
            if (q.isEmpty()) "当前没有正在运行的后台任务".loc else "未找到匹配的后台任务".loc,
            "汇总当前账号已加载会话中的后台命令和运行中的对话。".loc,
            RI.Terminal,
        )
    }

    val currentGroup = groups.firstOrNull { it.first.id == current }
    val otherGroups = groups.filterNot { it.first.id == current }

    if (currentGroup != null) {
        Heading("当前会话任务 (%d)".loc(currentGroup.second.size))
        Panel {
            currentGroup.second.forEachIndexed { i, task ->
                if (i > 0) DividerLine(16)
                TerminalTask(
                    s = s,
                    chat = currentGroup.first,
                    task = task,
                    index = i,
                    isCurrent = true,
                    onOpen = openHandler,
                    onStopped = onRefresh,
                )
            }
        }
    }

    if (otherGroups.isNotEmpty()) {
        val count = otherGroups.sumOf { it.second.size }
        Heading(
            if (current == null) "正在运行的后台任务 (%d)".loc(count)
            else "其他会话任务 (%d)".loc(count)
        )
        otherGroups.forEach { (chat, tasks) ->
            Panel {
                tasks.forEachIndexed { i, task ->
                    if (i > 0) DividerLine(16)
                    TerminalTask(
                        s = s,
                        chat = chat,
                        task = task,
                        index = i,
                        isCurrent = false,
                        onOpen = openHandler,
                        onStopped = onRefresh,
                    )
                }
            }
        }
    }

    if (confirmStopAll) {
        val targets = stoppable
        Confirm(
            title = "停止全部 %d 个后台任务？".loc(targets.size),
            body = "将逐一停止当前列出的 %d 个后台终端命令，未保存的运行结果可能丢失。".loc(targets.size),
            accept = "全部停止".loc,
            cancel = { confirmStopAll = false },
            danger = true,
        ) {
            confirmStopAll = false
            scope.launch {
                stoppingAll = true
                batchError = null
                var failed = 0
                try {
                    for ((chat, task) in targets) {
                        try {
                            s.postDirect(
                                action(
                                    "stopTerminal",
                                    "thread" to chat.id,
                                    "entry" to task.id,
                                    "version" to task.str("version"),
                                )
                            )
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            failed++
                        }
                    }
                    if (failed > 0) {
                        batchError = "有 %d 个任务未能确认停止，请刷新核对。".loc(failed)
                    }
                    s.mobile.refreshNow()
                    onRefresh?.invoke()
                } finally {
                    stoppingAll = false
                }
            }
        }
    }
}

private fun commandHeading(command: String, index: Int): String {
    val firstToken = command.trim().split(Regex("\\s+")).firstOrNull().orEmpty()
    val base = firstToken.substringAfterLast('/').substringAfterLast('\\').trim()
    return if (base.isEmpty()) "后台终端 %d".loc(index + 1) else "运行 %s".loc(base)
}

@Composable
fun TerminalTask(
    s: Session,
    chat: Obj,
    task: Obj,
    index: Int = 0,
    isCurrent: Boolean = false,
    onOpen: ((Obj) -> Unit)? = null,
    onStopped: (() -> Unit)? = null,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var confirm by remember(task) { mutableStateOf(false) }
    var stopping by remember(task) { mutableStateOf(false) }
    var stopError by remember(task) { mutableStateOf<String?>(null) }

    val command = task.str("command")
    val title = commandHeading(command, index)
    val tag = if (task.id.isNotEmpty()) "#" + task.id.take(6).uppercase() else ""
    val cpu = task.str("cpu").toDoubleOrNull()?.let { String.format(Locale.ROOT, "CPU %.1f%%", it) }
    val rss = task.int("rss")?.let { Formatter.formatShortFileSize(context, it * 1024) }
    val canStop =
        s.access.allows("terminalStop") &&
            task.id.isNotEmpty() &&
            task.str("thread") == chat.id &&
            task.str("version").isNotEmpty()
    val canJump = !isCurrent && s.access.permits(chat.id)
    val jumpHandler: () -> Unit = { (onOpen ?: { target -> s.open(target) }).invoke(chat) }

    Column(
        Modifier.fillMaxWidth().padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                Modifier.clip(CircleShape)
                    .background(paint.accent.copy(alpha = 0.12f))
                    .padding(horizontal = 7.dp, vertical = 2.dp)
            ) {
                Label("后台命令".loc, 10, paint.accent, bold = true, lines = 1)
            }
            Label(title, 14, bold = true, modifier = Modifier.weight(1f), lines = 1)
            if (tag.isNotEmpty()) {
                Box(
                    Modifier.clip(CircleShape)
                        .background(paint.soft)
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                ) {
                    Label(tag, 10, paint.sub, mono = true, lines = 1)
                }
            }
            if (canStop) {
                if (stopping) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                } else {
                    Glyph(
                        RI.StopCircle,
                        paint.red,
                        22,
                        desc = "停止命令".loc,
                        modifier = Modifier.clickable { confirm = true },
                    )
                }
            }
        }

        if (cpu != null || rss != null) {
            Label(listOfNotNull(cpu, rss).joinToString(" · "), 11, paint.sub, mono = true)
        }

        // Per-card session context / jump row
        Row(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .background(paint.accent.copy(alpha = 0.08f))
                .then(if (canJump) Modifier.clickable(onClick = jumpHandler) else Modifier)
                .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(if (isCurrent) RI.ChatBubble else RI.Folder, paint.accent, 13)
            Label(chat.title, 12, paint.sub, modifier = Modifier.weight(1f), lines = 1)
            if (canJump) {
                Label("跳转会话".loc, 11, paint.accent, bold = true, lines = 1)
                Glyph(RI.ChevronRight, paint.accent, 14)
            }
        }

        if (command.isNotEmpty()) {
            Box(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(paint.soft)
                    .padding(10.dp)
            ) {
                SelectionContainer { Label(command, 12, mono = true) }
            }
        } else {
            Label("未授权查看命令内容".loc, 13, paint.sub)
        }

        Row(horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            if (command.isNotBlank()) {
                Pill("复制命令".loc, icon = RI.ContentCopy) { context.copyText(command) }
            }
            if (canStop) {
                Pill("停止命令".loc, color = paint.red, icon = RI.Stop) {
                    if (!stopping) confirm = true
                }
            }
        }

        if (!stopError.isNullOrBlank()) {
            Label(stopError.orEmpty(), 12, paint.orange)
        }

        if (confirm) {
            Confirm(
                "停止所选后台命令？".loc,
                "${chat.title} · ${tag.ifEmpty { title }}\n$command\n${"未保存的结果可能丢失。".loc}",
                "确认停止".loc,
                { confirm = false },
                true,
            ) {
                confirm = false
                scope.launch {
                    stopping = true
                    stopError = null
                    try {
                        s.postDirect(
                            action(
                                "stopTerminal",
                                "thread" to chat.id,
                                "entry" to task.id,
                                "version" to task.str("version"),
                            )
                        )
                        s.mobile.refreshNow()
                        onStopped?.invoke()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        stopError = e.notice().loc
                    } finally {
                        stopping = false
                    }
                }
            }
        }
    }
}
