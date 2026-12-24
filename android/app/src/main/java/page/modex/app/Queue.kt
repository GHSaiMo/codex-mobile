package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*

internal fun queueEdit(
    queue: Obj,
    thread: String,
    change: String,
    turn: String,
    item: Obj,
    order: String,
    text: String = "",
): Obj {
    val rows = queue["items"].rows()
    val index = rows.indexOfFirst { it.id == item.id }
    if (thread.isBlank() || item.id.isBlank() || index < 0 || rows[index] != item)
        fail(Fault.CHANGED)
    val version =
        when (change) {
            "moveQueuedUp",
            "moveQueuedDown" -> {
                if (
                    order != queue.str("order") ||
                        (change == "moveQueuedUp" && index == 0) ||
                        (change == "moveQueuedDown" && index == rows.lastIndex)
                )
                    fail(Fault.CHANGED)
                order
            }
            "editQueued" -> {
                if (!item.flag("editable") || text.isBlank() || text.toByteArray().size > 64000)
                    fail(Fault.REJECTED)
                item.str("version")
            }
            "deleteQueued",
            "startQueued" -> item.str("version")
            else -> fail(Fault.REJECTED)
        }
    if (version.isBlank()) fail(Fault.CHANGED)
    return action(
        change,
        "thread" to thread,
        "turn" to turn,
        "entry" to item.id,
        "version" to version,
        "text" to text.takeIf { change == "editQueued" },
    )
}

private data class QueueOp(
    val kind: String,
    val turn: String,
    val row: Obj,
    val order: String = "",
) {
    fun apply(room: Room, text: String = "") {
        if (!room.valid(kind, turn)) return
        try {
            val change = queueEdit(room.queue, room.id, kind, turn, row, order, text)
            room.s.post(change) {
                if (kind == "startQueued" && room.current) {
                    room.follow = true
                    room.page = ""
                }
            }
        } catch (e: GatewayException) {
            room.s.notify(e.notice())
        }
    }
}

@Composable
fun QueueStrip(room: Room) {
    val items = room.queue["items"].rows()
    val first = items.firstOrNull() ?: return
    val expected = room.timeline.current
    Row(
        Modifier.fillMaxWidth()
            .background(paint.soft)
            .clickable { room.page = "排队" }
            .padding(horizontal = 14.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Glyph(RI.Queue, paint.sub, 17)
        Label("待发 ${items.size}" + if (room.queue.flag("more")) "+" else "", 13, bold = true)
        Label(first.str("text"), 13, paint.sub, modifier = Modifier.weight(1f), lines = 1)
        if (!room.timeline.live && room.ready)
            Pill("立即发送", true) { QueueOp("startQueued", expected, first).apply(room) }
        else Glyph(RI.ChevronRight, paint.muted, 18)
    }
}

@Composable
fun QueueSheet(room: Room, close: () -> Unit) {
    val rows = room.queue["items"].rows()
    val order = room.queue.str("order")
    val expected = room.timeline.current
    var pending by remember { mutableStateOf<QueueOp?>(null) }
    var full by remember { mutableStateOf("") }
    val ctx = LocalContext.current
    Sheet("待发消息", close) {
        LazyColumn(
            Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(9.dp),
            contentPadding = PaddingValues(16.dp),
        ) {
            when {
                !room.timeline.online || room.queue.isEmpty() ->
                    item { EmptyView("暂时无法读取队列", icon = RI.CloudOff) }
                rows.isEmpty() -> item { EmptyView("没有待发消息", "在任务进行时，可选择把下一条消息加入队列。", RI.Queue) }
                else ->
                    item {
                        Foot("共 ${rows.size} 条" + if (room.queue.flag("more")) "，仅显示部分消息" else "")
                    }
            }
            itemsIndexed(rows) { index, entry ->
                fun op(kind: String) = QueueOp(kind, expected, entry, order)
                Panel {
                    Row(
                        Modifier.padding(start = 13.dp, end = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Label("第 ${index+1} 条", 14, paint.sub, true, Modifier.weight(1f))
                        if (order.isNotEmpty() && rows.size > 1) {
                            IconButton(
                                { op("moveQueuedUp").apply(room) },
                                enabled = room.ready && index > 0,
                            ) {
                                Glyph(
                                    RI.ArrowUpward,
                                    if (index > 0) paint.accent else paint.muted,
                                    desc = "上移一位",
                                )
                            }
                            IconButton(
                                { op("moveQueuedDown").apply(room) },
                                enabled = room.ready && index < rows.lastIndex,
                            ) {
                                Glyph(
                                    RI.ArrowDownward,
                                    if (index < rows.lastIndex) paint.accent else paint.muted,
                                    desc = "下移一位",
                                )
                            }
                        }
                        IconButton({ ctx.copyText(entry.str("text")) }) {
                            Glyph(RI.ContentCopy, desc = "复制")
                        }
                    }
                    Box(
                        Modifier.fillMaxWidth()
                            .clickable { full = if (full == entry.id) "" else entry.id }
                            .padding(horizontal = 14.dp, vertical = 5.dp)
                    ) {
                        Label(entry.str("text"), lines = if (full == entry.id) Int.MAX_VALUE else 6)
                    }
                    Row(
                        Modifier.fillMaxWidth().padding(12.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (entry.flag("editable"))
                            Pill("编辑", icon = RI.Edit) { pending = op("editQueued") }
                        Pill("移除", color = paint.red, icon = RI.DeleteOutline) {
                            pending = op("deleteQueued")
                        }
                        Spacer(Modifier.weight(1f))
                        if (room.ready && !room.timeline.live)
                            Pill("立即发送", true) { op("startQueued").apply(room) }
                    }
                }
            }
        }
        pending?.let { op ->
            if (op.kind == "editQueued")
                EditDialog("编辑待发消息", op.row.str("text"), "输入内容", { pending = null }, 64000, true) {
                    text ->
                    pending = null
                    op.apply(room, text)
                }
            else
                Confirm("移除此条待发消息？", op.row.str("text"), "移除", { pending = null }, true) {
                    pending = null
                    op.apply(room)
                }
        }
    }
}

internal fun compactBlocked(t: Timeline, queue: Obj, sent: String?): String? =
    when {
        !t.online -> "请先连接共享桌面。"
        "canCompact" !in t.features -> "请在网关允许此设备压缩会话上下文。"
        t.live -> "请等待当前任务结束。"
        t.turns.isEmpty() -> "发送第一条消息后可以压缩上下文。"
        t.turns.last().status == "completed" &&
            t.turns.last().items.any { it.str("role") == "compaction" } -> "上下文已压缩，继续对话后可再次压缩。"
        sent == t.current -> "已提交压缩请求，请在对话中查看进度。"
        "items" !in queue -> "暂时无法确认队列状态。"
        queue.flag("more") || queue["items"].rows().isNotEmpty() -> "请先处理队列中的待发消息。"
        else -> null
    }

@Composable
fun ContextSheet(room: Room, close: () -> Unit) {
    val t = room.timeline
    val usage = t.usage
    val pct = usage.usagePercent()
    val problem = compactBlocked(t, room.queue, room.compactSent)
    var expected by remember { mutableStateOf<String?>(null) }
    var detail by remember { mutableStateOf(false) }
    var expanded by remember { mutableStateOf(false) }
    Sheet("上下文详情", close, full = expanded) {
        ScrollBody {
            Panel {
                if (pct != null) {
                    Line("上下文占用", "$pct%", RI.DataUsage)
                    Track(
                        pct / 100f,
                        if (pct >= 90) paint.orange else paint.accent,
                        Modifier.padding(horizontal = 16.dp),
                    )
                } else Foot("电脑尚未上报本轮的上下文占用。")
                for ((key, label) in
                    listOf("tokens" to "最近上报的 Token", "window" to "上下文窗口", "total" to "会话累计用量")) {
                    usage.int(key)?.let { Line(label, "%,d".format(it)) }
                }
                if ("input" in usage || "output" in usage) {
                    Line(
                        "用量明细",
                        icon = if (detail) RI.ExpandLess else RI.ExpandMore,
                        tint = paint.accent,
                    ) {
                        detail = !detail
                        if (detail) expanded = true
                    }
                    if (detail)
                        for ((key, name) in
                            listOf(
                                "input" to "输入",
                                "cached" to "其中缓存命中",
                                "output" to "输出",
                                "reasoning" to "其中推理",
                            )) usage.int(key)?.let { Line(name, "%,d".format(it)) }
                }
            }
            if (problem != null) Foot(problem)
            if (room.feature("canCompact"))
                Solid(
                    "压缩上下文",
                    Modifier.fillMaxWidth(),
                    RI.Compress,
                    enabled = room.ready && problem == null,
                ) {
                    expected = t.current
                }
        }
        expected?.let { turn ->
            Confirm(
                "压缩当前会话的上下文？",
                "Codex 会生成摘要，可能丢失早期细节并消耗用量。操作与电脑同步。",
                "开始压缩",
                { expected = null },
            ) {
                expected = null
                if (
                    room.valid("compact", turn) &&
                        compactBlocked(room.timeline, room.queue, room.compactSent) == null
                ) {
                    room.s.post(action("compact", "thread" to room.id, "turn" to turn)) {
                        room.compactSent = turn
                        if (room.current) close()
                    }
                }
            }
        }
    }
}
