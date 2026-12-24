package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.CallSplit
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.*
import kotlinx.coroutines.launch

@Composable
fun DetailsSheet(room: Room, close: () -> Unit) {
    val s = room.s
    val t = room.timeline
    val details = room.details
    var fork by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    Sheet(
        "会话详情",
        close,
        trailing = {
            if (!room.local)
                IconButton({
                    scope.launch {
                        room.reload("details")
                        room.reload("queue")
                    }
                }) {
                    Glyph(RI.Refresh, desc = "刷新详情")
                }
        },
    ) {
        ScrollBody {
            Panel {
                Line(
                    room.row.title,
                    icon =
                        if (room.feature("isFork")) Icons.AutoMirrored.Rounded.CallSplit
                        else RI.Forum,
                    sub = s.snapshot.projectName(room.row.str("project")),
                )
                DividerLine(14)
                if (room.full && !t.live)
                    Line("模型与强度", room.selected?.label ?: "默认", RI.Tune) { room.page = "模型" }
                else room.selected?.let { Line("模型", it.label, RI.Tune) }
                if (!room.local)
                    Line("上下文", t.usage.usagePercent()?.let { "$it%" }.orEmpty(), RI.DataUsage) {
                        room.page = "上下文"
                    }
            }
            if (!room.local) {
                Heading("本会话")
                Panel {
                    if (
                        room.feature("canReadChanges") ||
                            room.feature("canSearchFiles") ||
                            room.feature("canReadWorkspace")
                    )
                        Line("工作区改动与搜索", icon = RI.FolderOpen) {
                            room.page = if (room.feature("canReadChanges")) "改动" else "工作区"
                        }
                    if (details.flag("goalsEnabled"))
                        Line("会话目标", details["goal"].obj().goalState(), RI.Flag) {
                            room.page = "目标"
                        }
                    if ("items" in room.queue)
                        Line("待发消息", room.queue["items"].rows().size.toString(), RI.Queue) {
                            room.page = "排队"
                        }
                    Line(
                        "后台任务",
                        if ("tasks" in details) details["tasks"].rows().size.toString() else "",
                        RI.Terminal,
                    ) {
                        room.page = "任务"
                    }
                    if (
                        room.full &&
                            room.feature("canFork") &&
                            t.turns.lastOrNull()?.status == "completed"
                    )
                        Line("分叉新会话", icon = Icons.AutoMirrored.Rounded.CallSplit) {
                            fork = t.current
                        }
                }
                if (room.full) {
                    Heading("工具与用量")
                    Panel {
                        Line("工具与任务看板", icon = RI.Dashboard) { room.page = "工具" }
                        Line("定时任务", icon = RI.Schedule) { room.page = "定时" }
                        Line("账号与额度", icon = RI.Speed) { room.page = "配额" }
                    }
                }
                if ("memory" in details) {
                    Heading("此会话使用的记忆摘要")
                    Panel {
                        SelectionContainer {
                            Label(
                                details.str("memory").ifBlank { "当前没有可读摘要" },
                                14,
                                modifier = Modifier.padding(15.dp),
                            )
                        }
                    }
                }
            }
        }
        if (fork.isNotBlank()) ForkConfirm(room, fork) { fork = "" }
    }
}

@Composable
fun ForkConfirm(room: Room, turn: String, cancel: () -> Unit) {
    Confirm("在当前文件夹中分叉？", "将保留到所选轮次为止的历史，原会话可继续使用。", "分叉新会话", cancel) {
        cancel()
        if (
            room.ready &&
                room.full &&
                room.feature("canFork") &&
                room.timeline.turns.any { it.id == turn && it.status == "completed" }
        ) {
            room.s.post(action("fork", "thread" to room.id, "turn" to turn)) { result ->
                if (room.current)
                    room.s.chat =
                        fields(
                            "id" to result.str("thread"),
                            "title" to "分叉自「${room.row.title}」",
                            "project" to room.row.str("project"),
                            "fork" to true,
                            "active" to false,
                        )
            }
        } else room.s.notify(Fault.CHANGED.note)
    }
}

private fun Obj.goalState() =
    when (str("status")) {
        "active" -> "进行中"
        "paused" -> "已暂停"
        "blocked" -> "受阻"
        "usageLimited" -> "达到用量限制"
        "budgetLimited" -> "达到预算限制"
        "complete" -> "已完成"
        "" -> "未设置"
        else -> str("status")
    }

@Composable
fun GoalSheet(room: Room, close: () -> Unit) {
    val details = room.details
    val version = details.str("goalVersion")
    val goal = details["goal"].obj()
    val status = goal.str("status")
    val editable = status in setOf("paused", "blocked", "usageLimited", "budgetLimited")
    val canWrite = room.s.access.allows("goals") && version.isNotBlank()
    val scope = rememberCoroutineScope()
    var editing by remember(version) { mutableStateOf(false) }
    var text by remember(version) { mutableStateOf(goal.str("objective")) }
    var budget by remember(version) { mutableStateOf(goal.str("tokenBudget")) }
    var op by remember(version) { mutableStateOf("") }
    val limit = budget.toLongOrNull()
    val valid =
        text.isNotBlank() &&
            text.toByteArray().size <= 16000 &&
            (budget.isBlank() || (limit ?: 0) > 0)
    val used = goal.int("tokensUsed")
    val currentBudget = goal.int("tokenBudget")
    Sheet(
        "会话目标",
        close,
        trailing = {
            IconButton({ scope.launch { room.reload("details") } }) {
                Glyph(RI.Refresh, desc = "刷新目标")
            }
        },
    ) {
        ScrollBody {
            if (!details.flag("goalsEnabled")) EmptyView("此会话暂不支持目标", icon = RI.Flag)
            else {
                Panel {
                    Line("状态", goal.goalState(), RI.Flag)
                    if (goal.isNotEmpty()) {
                        SelectionContainer {
                            Label(goal.str("objective"), modifier = Modifier.padding(14.dp))
                        }
                        used?.let { Line("已用 Token", "%,d".format(it)) }
                        currentBudget?.let { Line("预算", "%,d".format(it)) }
                        goal.int("timeUsedSeconds")?.let {
                            Line("运行时间", "%02d:%02d:%02d".format(it / 3600, it / 60 % 60, it % 60))
                        }
                    }
                }
                if (!canWrite) Foot("当前仅可查看，调整目标需要在电脑网关中单独授权。")
                else if (editing) {
                    Heading("目标与预算")
                    Input(
                        text,
                        { text = it },
                        "描述希望 Codex 持续完成的任务",
                        Modifier.fillMaxWidth(),
                        9,
                        background = paint.card,
                    )
                    Input(
                        budget,
                        { if (it.length <= 18 && it.all(Char::isDigit)) budget = it },
                        "Token 预算，留空表示无限制",
                        Modifier.fillMaxWidth(),
                        background = paint.card,
                        keyboard = KeyboardOptions(keyboardType = KeyboardType.Number),
                    )
                    Solid("保存目标", Modifier.fillMaxWidth(), enabled = valid && room.ready) {
                        op = "save"
                    }
                    Solid("取消编辑", Modifier.fillMaxWidth(), filled = false) { editing = false }
                } else {
                    if (goal.isEmpty() || editable)
                        Solid(
                            if (goal.isEmpty()) "设置目标" else "编辑目标和预算",
                            Modifier.fillMaxWidth(),
                            RI.Edit,
                            room.ready,
                        ) {
                            editing = true
                        }
                    if (editable) {
                        if (currentBudget != null && used != null && currentBudget <= used)
                            Foot("已达到预算上限，请先调整预算。")
                        else
                            Solid("启动目标", Modifier.fillMaxWidth(), RI.PlayArrow, room.ready) {
                                op = "activate"
                            }
                    }
                    if (status == "active")
                        Solid("暂停目标", Modifier.fillMaxWidth(), RI.Pause, room.ready) {
                            op = "pause"
                        }
                    if (editable || status == "complete")
                        Solid(
                            "移除目标",
                            Modifier.fillMaxWidth(),
                            RI.DeleteOutline,
                            room.ready,
                            paint.red,
                            false,
                        ) {
                            op = "clear"
                        }
                }
            }
        }
        if (op.isNotEmpty()) {
            val (label, note) =
                when (op) {
                    "clear" -> "移除目标" to "目标和预算将从电脑移除，聊天记录保留。"
                    "pause" -> "暂停目标" to "正在运行的任务可能仍需单独中断。"
                    "activate" -> "启动目标" to "Codex 可能持续执行任务，使用工具并消耗用量。"
                    else -> "保存目标" to "会话目标将保存在电脑上。启动前请核对预算。"
                }
            Confirm("$label？", note, label, { op = "" }, op == "clear") {
                val operation = op
                op = ""
                if (
                    canWrite &&
                        room.ready &&
                        room.details.str("goalVersion") == version &&
                        (operation != "save" || valid)
                ) {
                    val payload =
                        fields(
                            "operation" to operation,
                            "version" to version,
                            "objective" to text.trim().takeIf { operation == "save" },
                            "budget" to limit?.takeIf { operation == "save" },
                        )
                    room.s.post(action("goal", "thread" to room.id, "goal" to payload)) {
                        editing = false
                    }
                } else room.s.notify(Fault.CHANGED.note)
            }
        }
    }
}
