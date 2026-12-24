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
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import java.util.Locale

@Composable
fun Terminals(s: Session, chat: Obj?, close: () -> Unit) {
    var serial by remember { mutableIntStateOf(0) }
    var q by remember { mutableStateOf("") }
    Sheet(
        "后台任务",
        close,
        trailing = { IconButton(onClick = { serial++ }) { Glyph(RI.Refresh, desc = "刷新任务") } },
    ) {
        ScrollBody {
            Input(
                q,
                { q = it },
                "搜索命令或会话",
                Modifier.fillMaxWidth(),
                search = true,
                background = paint.card,
            )
            Fetch(
                serial to s.revision,
                {
                    if (s.access.full) s.library("terminals", chat?.id.orEmpty())
                    else {
                        val item = requireNotNull(chat)
                        val data = s.read("details", "thread" to item.id).obj()
                        fields(
                            "sections" to listOf(fields("chat" to item, "tasks" to data["tasks"])),
                            "partial" to data.flag("moreTerminals"),
                        )
                    }
                },
            ) { data ->
                TerminalGroups(s, data.obj(), chat?.id, q)
            }
        }
    }
}

@Composable
fun TerminalGroups(s: Session, report: Obj, current: String?, q: String) {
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
    if (report.flag("partial")) Foot("当前只显示已读取的任务。")
    if (active.isNotEmpty()) {
        Heading("运行中会话 · ${active.size}")
        Panel {
            active.forEach { chat ->
                Line(
                    chat.title,
                    if (chat.id == current) "当前会话" else "",
                    RI.PlayCircle,
                    click = if (chat.id == current) null else ({ s.open(chat) }),
                )
            }
        }
    }
    if (groups.isEmpty() && active.isEmpty())
        EmptyView(
            if (q.isEmpty()) "没有正在运行的后台任务" else "没有匹配的任务",
            "仅汇总已载入会话中的后台命令和运行中的对话。",
            RI.Terminal,
        )
    groups.forEach { (chat, tasks) ->
        Heading(chat.title)
        Panel {
            tasks.forEachIndexed { i, task ->
                if (i > 0) DividerLine(16)
                TerminalTask(s, chat, task)
            }
        }
    }
}

@Composable
fun TerminalTask(s: Session, chat: Obj, task: Obj) {
    val context = LocalContext.current
    var confirm by remember(task) { mutableStateOf(false) }
    val command = task.str("command")
    val cpu = task.str("cpu").toDoubleOrNull()?.let { String.format(Locale.ROOT, "CPU %.1f%%", it) }
    val rss = task.int("rss")?.let { Formatter.formatShortFileSize(context, it * 1024) }
    Column(
        Modifier.fillMaxWidth().padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val tag = if (task.id.isNotEmpty()) "#" + task.id.take(6).uppercase() else "后台命令"
        Label(listOfNotNull(tag, cpu, rss).joinToString(" · "), 13, paint.sub, true)
        if (command.isNotEmpty()) SelectionContainer { Label(command, 13, mono = true) }
        else Label("未授权查看命令内容", 13, paint.sub)
        Row(horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            if (command.isNotBlank())
                Pill("复制命令", icon = RI.ContentCopy) { context.copyText(command) }
            if (
                s.access.allows("terminalStop") &&
                    task.id.isNotEmpty() &&
                    task.str("thread") == chat.id &&
                    task.str("version").isNotEmpty()
            ) {
                Pill("停止命令", color = paint.red, icon = RI.Stop) { confirm = true }
            }
        }
        if (confirm)
            Confirm(
                "停止所选后台命令？",
                "${chat.title} · $tag\n$command\n未保存的结果可能丢失。",
                "确认停止",
                { confirm = false },
                true,
            ) {
                confirm = false
                s.post(
                    action(
                        "stopTerminal",
                        "thread" to chat.id,
                        "entry" to task.id,
                        "version" to task.str("version"),
                    )
                )
            }
    }
}
