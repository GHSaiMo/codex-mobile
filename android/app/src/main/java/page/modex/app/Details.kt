package page.modex.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.CallSplit
import androidx.compose.material.icons.automirrored.rounded.FormatListBulleted
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.*
import kotlinx.coroutines.launch

/**
 * Top-right Conversation Hub popover matching Modex iOS `ConversationHub.swift`:
 * - Embedded active background tasks (up to 3) with inline stop + strict Confirm dialog
 * - Embedded live diff stats pill (`本会话改动 · N 项`, `+A / -R`)
 * - Quick navigation to Outline, Workspace/Changes, Tasks, Tools, `"在此工作区新开会话"`, Context, Details
 * - Latest reply quick doc/share card actions
 */
@Composable
fun ConversationHub(
    room: Room,
    visible: Boolean,
    onDismiss: () -> Unit,
    onOpenLatestDoc: (String, Obj) -> Unit,
    onOpenLatestShareCard: (String, Obj) -> Unit,
) {
    val t = room.timeline
    val tasks = remember(room.details) { room.details["tasks"].rows() }
    val latestReplyPair =
        remember(t.turns) {
            t.turns.asReversed().firstNotNullOfOrNull { turn ->
                val item =
                    turn.items.lastOrNull {
                        it.str("role") in setOf("assistant", "plan") && it.str("text").isNotBlank()
                    }
                if (item != null) turn.id to item else null
            }
        }
    var stoppingTask by remember { mutableStateOf<Obj?>(null) }

    LaunchedEffect(visible) {
        if (visible && !room.local && !room.archived) {
            room.refreshHubSummary()
        }
    }

    AnimatedVisibility(
        visible = visible,
        enter = fadeIn(tween(130)),
        exit = fadeOut(tween(110)),
        modifier = Modifier.fillMaxSize(),
    ) {
        Box(Modifier.fillMaxSize()) {
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = if (paint.dark) 0.34f else 0.14f))
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                    ) { onDismiss() }
            )

            Box(
                Modifier.align(Alignment.TopEnd)
                    .padding(top = 56.dp, end = 12.dp, start = 12.dp)
            ) {
                AnimatedVisibility(
                    visible = visible,
                    enter =
                        fadeIn(tween(150)) +
                            scaleIn(
                                initialScale = 0.90f,
                                animationSpec = spring(dampingRatio = 0.86f, stiffness = Spring.StiffnessMedium),
                                transformOrigin = TransformOrigin(1f, 0f),
                            ),
                    exit =
                        fadeOut(tween(110)) +
                            scaleOut(targetScale = 0.92f, transformOrigin = TransformOrigin(1f, 0f)),
                ) {
                    val shape = RoundedCornerShape(20.dp)
                    Column(
                        Modifier.widthIn(max = 318.dp)
                            .fillMaxWidth(0.88f)
                            .shadow(16.dp, shape, ambientColor = Color.Black.copy(0.24f))
                            .clip(shape)
                            .background(paint.card)
                            .border(0.8.dp, paint.line, shape)
                            .clickable(
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                            ) {}
                    ) {
                        // Header
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Label("概览".loc, 13, paint.sub, bold = true, modifier = Modifier.weight(1f))
                            Row(
                                Modifier.clip(CircleShape)
                                    .background(paint.soft)
                                    .padding(horizontal = 8.dp, vertical = 3.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Glyph(
                                    if (room.archived) RI.Inventory2 else RI.Shield,
                                    paint.sub,
                                    12,
                                )
                                Label(
                                    when {
                                        room.archived -> "已归档只读".loc
                                        room.full -> "全部对话".loc
                                        else -> "当前对话".loc
                                    },
                                    11,
                                    paint.sub,
                                )
                            }
                            Box(
                                Modifier.size(26.dp)
                                    .clip(CircleShape)
                                    .background(paint.soft)
                                    .clickable(onClick = onDismiss),
                                contentAlignment = Alignment.Center,
                            ) {
                                Glyph(RI.ExpandLess, paint.sub, 16, "收起概览".loc)
                            }
                        }

                        DividerLine()

                        Column(
                            Modifier.fillMaxWidth()
                                .heightIn(max = 460.dp)
                                .verticalScroll(rememberScrollState())
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            // Live Background Tasks
                            if (tasks.isNotEmpty() && !room.archived) {
                                Column(
                                    Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 4.dp),
                                    verticalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Row(
                                        Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    ) {
                                        Box(Modifier.size(7.dp).clip(CircleShape).background(paint.green))
                                        Label(
                                            "后台终端 (%d)".loc(tasks.size),
                                            12,
                                            paint.sub,
                                            bold = true,
                                            modifier = Modifier.weight(1f),
                                        )
                                        TextButton(
                                            onClick = {
                                                onDismiss()
                                                room.page = "任务"
                                            },
                                            contentPadding = PaddingValues(horizontal = 6.dp, vertical = 0.dp),
                                        ) {
                                            Label("全部".loc, 11, paint.accent, bold = true)
                                        }
                                    }
                                    tasks.take(3).forEachIndexed { idx, task ->
                                        val cmd = task.str("command").trim().ifEmpty { "后台终端 %d".loc(idx + 1) }
                                        val canStop =
                                            room.s.access.allows("terminalStop") &&
                                                task.id.isNotEmpty() &&
                                                task.str("thread") == room.id &&
                                                task.str("version").isNotEmpty()
                                        Row(
                                            Modifier.fillMaxWidth()
                                                .clip(RoundedCornerShape(10.dp))
                                                .background(paint.soft)
                                                .padding(horizontal = 9.dp, vertical = 7.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(7.dp),
                                        ) {
                                            Glyph(RI.Terminal, paint.teal, 14)
                                            Label(cmd, 12, paint.ink, mono = true, modifier = Modifier.weight(1f), lines = 1)
                                            if (canStop) {
                                                IconButton(
                                                    onClick = { stoppingTask = task },
                                                    modifier = Modifier.size(24.dp),
                                                ) {
                                                    Glyph(RI.StopCircle, paint.red, 17, "停止后台任务".loc)
                                                }
                                            }
                                        }
                                    }
                                }
                                DividerLine(6)
                            }

                            // Live Diff Summary Pill
                            if (room.feature("canReadChanges") && room.liveDiffCount > 0) {
                                Row(
                                    Modifier.fillMaxWidth()
                                        .padding(horizontal = 4.dp, vertical = 4.dp)
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(paint.accent.copy(alpha = 0.10f))
                                        .clickable {
                                            onDismiss()
                                            room.page = "改动"
                                        }
                                        .padding(horizontal = 10.dp, vertical = 9.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Glyph(RI.Difference, paint.accent, 16)
                                    Label(
                                        "本会话改动 · %d 项".loc(room.liveDiffCount),
                                        13,
                                        paint.ink,
                                        bold = true,
                                        modifier = Modifier.weight(1f),
                                        lines = 1,
                                    )
                                    Label("+${room.liveDiffAdded}", 11, paint.green, bold = true, mono = true)
                                    Label("-${room.liveDiffRemoved}", 11, paint.red, bold = true, mono = true)
                                    Glyph(RI.ChevronRight, paint.sub, 15)
                                }
                            }

                            HubRow(
                                icon = Icons.AutoMirrored.Rounded.FormatListBulleted,
                                title = "对话导航".loc,
                                detail = if (room.total > 0) "%d 轮".loc(room.total) else "",
                            ) {
                                onDismiss()
                                room.page = "大纲"
                            }

                            if (room.feature("canReadChanges") || room.feature("canSearchFiles") || room.feature("canReadWorkspace")) {
                                HubRow(
                                    icon = RI.FolderOpen,
                                    title =
                                        if (room.feature("canReadChanges")) "工作区改动与搜索".loc
                                        else "项目文件".loc,
                                ) {
                                    onDismiss()
                                    room.page = if (room.feature("canReadChanges")) "改动" else "工作区"
                                }
                            }

                            if (!room.archived) {
                                HubRow(
                                    icon = RI.Terminal,
                                    title = "后台任务".loc,
                                    badge =
                                        if (tasks.isNotEmpty()) "%d 个后台".loc(tasks.size)
                                        else if (t.live) "运行中".loc
                                        else null,
                                    badgeColor = paint.green,
                                ) {
                                    onDismiss()
                                    room.page = "任务"
                                }
                            }

                            if (room.full && !room.archived) {
                                HubRow(icon = RI.Dashboard, title = "工具与任务看板".loc) {
                                    onDismiss()
                                    room.page = "工具"
                                }
                                HubRow(
                                    icon = RI.AddComment,
                                    title = "在此工作区新开会话".loc,
                                    tint = paint.accent,
                                ) {
                                    onDismiss()
                                    room.openNewSessionInWorkspace()
                                }
                            }

                            if (!room.archived) {
                                HubRow(
                                    icon = RI.DataUsage,
                                    title = "上下文用量".loc,
                                    detail = t.usage.usagePercent()?.let { "$it%" }.orEmpty(),
                                ) {
                                    onDismiss()
                                    room.page = "上下文"
                                }
                            }

                            HubRow(icon = RI.Info, title = "会话详情".loc) {
                                onDismiss()
                                room.page = "详情"
                            }

                            if (latestReplyPair != null) {
                                DividerLine(6)
                                HubRow(icon = RI.Description, title = "查看与分享最新回复".loc) {
                                    onDismiss()
                                    onOpenLatestDoc(latestReplyPair.first, latestReplyPair.second)
                                }
                                HubRow(icon = RI.AddPhotoAlternate, title = "分享长图".loc) {
                                    onDismiss()
                                    onOpenLatestShareCard(latestReplyPair.first, latestReplyPair.second)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    stoppingTask?.let { task ->
        Confirm(
            "停止此后台任务？".loc,
            task.str("command").ifBlank { "此后台终端将被终止。".loc },
            "停止任务".loc,
            { stoppingTask = null },
            danger = true,
        ) {
            val target = task
            stoppingTask = null
            room.s.post(
                action(
                    "stopTerminal",
                    "thread" to room.id,
                    "entry" to target.id,
                    "version" to target.str("version"),
                )
            )
        }
    }
}

@Composable
private fun HubRow(
    icon: ImageVector,
    title: String,
    detail: String = "",
    badge: String? = null,
    badgeColor: Color = paint.accent,
    tint: Color = paint.ink,
    onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Glyph(icon, if (tint == paint.ink) paint.accent else tint, 17)
        Label(title, 14, tint, modifier = Modifier.weight(1f), lines = 1)
        if (!badge.isNullOrBlank()) {
            Box(
                Modifier.clip(CircleShape)
                    .background(badgeColor.copy(0.13f))
                    .padding(horizontal = 7.dp, vertical = 2.dp)
            ) {
                Label(badge, 11, badgeColor, bold = true)
            }
        } else if (detail.isNotBlank()) {
            Label(detail, 12, paint.sub)
        }
        Glyph(RI.ChevronRight, paint.muted, 16)
    }
}

@Composable
fun DetailsSheet(room: Room, close: () -> Unit) {
    val s = room.s
    val t = room.timeline
    val details = room.details
    var fork by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    Sheet(
        "会话详情".loc,
        close,
        trailing = {
            if (!room.local && !room.archived)
                IconButton({
                    scope.launch {
                        room.reload("details")
                        room.reload("queue")
                    }
                }) {
                    Glyph(RI.Refresh, desc = "刷新详情".loc)
                }
        },
    ) {
        ScrollBody {
            Panel {
                Line(
                    room.displayTitle,
                    icon =
                        if (room.feature("isFork") || t.forkParentId.isNotBlank())
                            Icons.AutoMirrored.Rounded.CallSplit
                        else RI.Forum,
                    sub = s.snapshot.projectName(room.row.str("project")),
                )
                DividerLine(14)
                if (room.full && !t.live && !room.archived)
                    Line("模型与强度".loc, room.selected?.label ?: "默认".loc, RI.Tune) { room.page = "模型" }
                else room.selected?.let { Line("模型".loc, it.label, RI.Tune) }
                if (!room.local && !room.archived)
                    Line("上下文".loc, t.usage.usagePercent()?.let { "$it%" }.orEmpty(), RI.DataUsage) {
                        room.page = "上下文"
                    }
            }
            if (!room.local && !room.archived) {
                Heading("本会话".loc)
                Panel {
                    if (
                        room.feature("canReadChanges") ||
                            room.feature("canSearchFiles") ||
                            room.feature("canReadWorkspace")
                    )
                        Line("工作区改动与搜索".loc, icon = RI.FolderOpen) {
                            room.page = if (room.feature("canReadChanges")) "改动" else "工作区"
                        }
                    if (details.flag("goalsEnabled"))
                        Line("会话目标".loc, details["goal"].obj().goalState(), RI.Flag) {
                            room.page = "目标"
                        }
                    if ("items" in room.queue)
                        Line("待发消息".loc, room.queue["items"].rows().size.toString(), RI.Queue) {
                            room.page = "排队"
                        }
                    Line(
                        "后台任务".loc,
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
                        Line("分叉新会话".loc, icon = Icons.AutoMirrored.Rounded.CallSplit) {
                            fork = t.current
                        }
                    if (room.full)
                        Line("在此工作区新开会话".loc, icon = RI.AddComment) {
                            close()
                            room.openNewSessionInWorkspace()
                        }
                }
                if (room.full) {
                    Heading("工具与用量".loc)
                    Panel {
                        Line("工具与任务看板".loc, icon = RI.Dashboard) { room.page = "工具" }
                        Line("定时任务".loc, icon = RI.Schedule) { room.page = "定时" }
                        Line("账号与额度".loc, icon = RI.Speed) { room.page = "配额" }
                    }
                }
                if ("memory" in details) {
                    Heading("此会话使用的记忆摘要".loc)
                    Panel {
                        SelectionContainer {
                            Label(
                                details.str("memory").ifBlank { "当前没有可读摘要".loc },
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
    Confirm("在当前文件夹中分叉？".loc, "将保留到所选轮次为止的历史，原会话可继续使用。".loc, "分叉新会话".loc, cancel) {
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
                            "title" to "分叉自「%s」".loc(room.displayTitle),
                            "project" to room.row.str("project"),
                            "fork" to true,
                            "active" to false,
                        )
            }
        } else room.s.notify(Fault.CHANGED.note.loc)
    }
}

private fun Obj.goalState() =
    when (str("status")) {
        "active" -> "进行中".loc
        "paused" -> "已暂停".loc
        "blocked" -> "受阻".loc
        "usageLimited" -> "达到用量限制".loc
        "budgetLimited" -> "达到预算限制".loc
        "complete" -> "已完成".loc
        "" -> "未设置".loc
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
        "会话目标".loc,
        close,
        trailing = {
            IconButton({ scope.launch { room.reload("details") } }) {
                Glyph(RI.Refresh, desc = "刷新目标".loc)
            }
        },
    ) {
        ScrollBody {
            if (!details.flag("goalsEnabled")) EmptyView("此会话暂不支持目标".loc, icon = RI.Flag)
            else {
                Panel {
                    Line("状态".loc, goal.goalState(), RI.Flag)
                    if (goal.isNotEmpty()) {
                        SelectionContainer {
                            Label(goal.str("objective"), modifier = Modifier.padding(14.dp))
                        }
                        used?.let { Line("已用 Token".loc, "%,d".format(it)) }
                        currentBudget?.let { Line("预算".loc, "%,d".format(it)) }
                        goal.int("timeUsedSeconds")?.let {
                            Line("运行时间".loc, "%02d:%02d:%02d".format(it / 3600, it / 60 % 60, it % 60))
                        }
                    }
                }
                if (!canWrite) Foot("当前仅可查看，更新电脑端网关后可调整目标。".loc)
                else if (editing) {
                    Heading("目标与预算".loc)
                    Input(
                        text,
                        { text = it },
                        "描述希望 Codex 持续完成的任务".loc,
                        Modifier.fillMaxWidth(),
                        9,
                        background = paint.card,
                    )
                    Input(
                        budget,
                        { if (it.length <= 18 && it.all(Char::isDigit)) budget = it },
                        "Token 预算，留空表示无限制".loc,
                        Modifier.fillMaxWidth(),
                        background = paint.card,
                        keyboard = KeyboardOptions(keyboardType = KeyboardType.Number),
                    )
                    Solid("保存目标".loc, Modifier.fillMaxWidth(), enabled = valid && room.ready) {
                        op = "save"
                    }
                    Solid("取消编辑".loc, Modifier.fillMaxWidth(), filled = false) { editing = false }
                } else {
                    if (goal.isEmpty() || editable)
                        Solid(
                            if (goal.isEmpty()) "设置目标".loc else "编辑目标和预算".loc,
                            Modifier.fillMaxWidth(),
                            RI.Edit,
                            room.ready,
                        ) {
                            editing = true
                        }
                    if (editable) {
                        if (currentBudget != null && used != null && currentBudget <= used)
                            Foot("已达到预算上限，请先调整预算。".loc)
                        else
                            Solid("启动目标".loc, Modifier.fillMaxWidth(), RI.PlayArrow, room.ready) {
                                op = "activate"
                            }
                    }
                    if (status == "active")
                        Solid("暂停目标".loc, Modifier.fillMaxWidth(), RI.Pause, room.ready) {
                            op = "pause"
                        }
                    if (editable || status == "complete")
                        Solid(
                            "移除目标".loc,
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
                    "clear" -> "移除目标".loc to "目标和预算将从电脑移除，聊天记录保留。".loc
                    "pause" -> "暂停目标".loc to "正在运行的任务可能仍需单独中断。".loc
                    "activate" -> "启动目标".loc to "Codex 可能持续执行任务，使用工具并消耗用量。".loc
                    else -> "保存目标".loc to "会话目标将保存在电脑上。启动前请核对预算。".loc
                }
            Confirm("%s？".loc(label), note, label, { op = "" }, op == "clear") {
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
                } else room.s.notify(Fault.CHANGED.note.loc)
            }
        }
    }
}
