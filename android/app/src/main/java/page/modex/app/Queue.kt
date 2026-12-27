package page.modex.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.*
import java.util.Locale
import kotlin.math.roundToInt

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
            room.s.notify(e.notice().loc)
        }
    }
}

/**
 * Inline upward-expanding Queue Card above composer (matching iOS `QueueCard`):
 * - Stationary bottom header so expanding/collapsing grows upward cleanly
 * - IME-aware list height cap (`96.dp` with keyboard, `180.dp` without)
 * - Tapping Edit loads the item back into the main composer (`room.beginEditingQueueItem`)
 */
@Composable
fun QueueCard(room: Room) {
    val items = room.queue["items"].rows()
    if (items.isEmpty()) return
    val expected = room.timeline.current
    val order = room.queue.str("order")
    var expanded by remember { mutableStateOf(true) }
    var removing by remember { mutableStateOf<Obj?>(null) }
    val imeOpen = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    val listMaxHeight = if (imeOpen) 96.dp else 180.dp

    Column(
        Modifier.fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 4.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(paint.card)
            .border(0.7.dp, paint.line, RoundedCornerShape(16.dp))
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        AnimatedVisibility(visible = expanded) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Column(
                    Modifier.fillMaxWidth()
                        .heightIn(max = listMaxHeight)
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    items.forEachIndexed { index, entry ->
                        val isEditing = room.editingQueueItem?.item?.id == entry.id
                        Row(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(11.dp))
                                .background(
                                    if (isEditing) paint.accent.copy(0.11f) else paint.soft
                                )
                                .border(
                                    if (isEditing) 0.8.dp else 0.dp,
                                    if (isEditing) paint.accent.copy(0.38f) else Color.Transparent,
                                    RoundedCornerShape(11.dp),
                                )
                                .clickable { room.page = "排队" }
                                .padding(horizontal = 9.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                Modifier.size(19.dp)
                                    .clip(CircleShape)
                                    .background(
                                        if (index == 0) paint.accent.copy(0.15f)
                                        else paint.line.copy(0.7f)
                                    ),
                                contentAlignment = Alignment.Center,
                            ) {
                                Label(
                                    "${index + 1}",
                                    10,
                                    if (index == 0) paint.accent else paint.sub,
                                    bold = true,
                                    mono = true,
                                )
                            }
                            Column(
                                Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Label(
                                    entry.str("text").replace('\n', ' '),
                                    13,
                                    paint.ink,
                                    lines = 2,
                                )
                                Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                    if (index == 0) {
                                        Box(
                                            Modifier.clip(CircleShape)
                                                .background(paint.accent.copy(0.13f))
                                                .padding(horizontal = 6.dp, vertical = 1.dp)
                                        ) {
                                            Label("下一条".loc, 10, paint.accent, bold = true)
                                        }
                                    }
                                    if (isEditing) {
                                        Box(
                                            Modifier.clip(CircleShape)
                                                .background(paint.amber.copy(0.16f))
                                                .padding(horizontal = 6.dp, vertical = 1.dp)
                                        ) {
                                            Label("编辑中".loc, 10, paint.amber, bold = true)
                                        }
                                    }
                                }
                            }
                            if (!room.timeline.live && index != 0 && room.ready) {
                                IconButton(
                                    onClick = { QueueOp("startQueued", expected, entry, order).apply(room) },
                                    modifier = Modifier.size(28.dp),
                                ) {
                                    Glyph(RI.PlayCircle, paint.accent, 20, "立即发送".loc)
                                }
                            }
                            if (entry.flag("editable") && room.ready) {
                                IconButton(
                                    onClick = { room.beginEditingQueueItem(entry, expected) },
                                    modifier = Modifier.size(28.dp),
                                ) {
                                    Glyph(
                                        RI.Edit,
                                        if (isEditing) paint.accent else paint.sub,
                                        18,
                                        "编辑".loc,
                                    )
                                }
                            }
                            if (room.ready) {
                                IconButton(
                                    onClick = { removing = entry },
                                    modifier = Modifier.size(28.dp),
                                ) {
                                    Glyph(RI.DeleteOutline, paint.red.copy(0.85f), 18, "移除".loc)
                                }
                            }
                        }
                    }
                }
                if (!room.timeline.live && items.size > 1) {
                    Label("发送后，其余消息可能按顺序自动运行。".loc, 11, paint.sub)
                }
                DividerLine()
            }
        }

        // Stationary bottom header
        Row(
            Modifier.fillMaxWidth().clickable { expanded = !expanded },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(RI.Queue, paint.accent, 17)
            Label("待发队列".loc, 13, paint.ink, bold = true)
            Box(
                Modifier.clip(CircleShape)
                    .background(paint.accent.copy(0.13f))
                    .padding(horizontal = 7.dp, vertical = 1.5.dp)
            ) {
                Label(
                    items.size.toString() + if (room.queue.flag("more")) "+" else "",
                    11,
                    paint.accent,
                    bold = true,
                    mono = true,
                )
            }
            Glyph(if (expanded) RI.ExpandMore else RI.ExpandLess, paint.sub, 16)
            Spacer(Modifier.weight(1f))
            if (!room.timeline.live && room.ready) {
                Pill("立即发送".loc, selected = true) {
                    QueueOp("startQueued", expected, items.first(), order).apply(room)
                }
            }
        }
    }

    removing?.let { target ->
        Confirm(
            "移除此条待发消息？".loc,
            target.str("text"),
            "移除".loc,
            { removing = null },
            danger = true,
        ) {
            removing = null
            if (room.editingQueueItem?.item?.id == target.id) room.cancelEditingQueueItem()
            QueueOp("deleteQueued", expected, target, order).apply(room)
        }
    }
}

@Composable
fun QueueStrip(room: Room) = QueueCard(room)

@Composable
fun QueueSheet(room: Room, close: () -> Unit) {
    val rows = room.queue["items"].rows()
    val order = room.queue.str("order")
    val expected = room.timeline.current
    var pending by remember { mutableStateOf<QueueOp?>(null) }
    var full by remember { mutableStateOf("") }
    val ctx = LocalContext.current
    Sheet("待发消息".loc, close) {
        LazyColumn(
            Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(9.dp),
            contentPadding = PaddingValues(16.dp),
        ) {
            when {
                !room.timeline.online || room.queue.isEmpty() ->
                    item { EmptyView("暂时无法读取队列".loc, icon = RI.CloudOff) }
                rows.isEmpty() -> item { EmptyView("没有待发消息".loc, "在任务进行时，可选择把下一条消息加入队列。".loc, RI.Queue) }
                else ->
                    item {
                        Foot(
                            if (room.queue.flag("more")) "共 %d 条，仅显示部分消息".loc(rows.size)
                            else "共 %d 条".loc(rows.size)
                        )
                    }
            }
            itemsIndexed(rows) { index, entry ->
                fun op(kind: String) = QueueOp(kind, expected, entry, order)
                Panel {
                    Row(
                        Modifier.padding(start = 13.dp, end = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Label("第 %d 条".loc(index + 1), 14, paint.sub, true, Modifier.weight(1f))
                        if (order.isNotEmpty() && rows.size > 1) {
                            IconButton(
                                { op("moveQueuedUp").apply(room) },
                                enabled = room.ready && index > 0,
                            ) {
                                Glyph(
                                    RI.ArrowUpward,
                                    if (index > 0) paint.accent else paint.muted,
                                    desc = "上移一位".loc,
                                )
                            }
                            IconButton(
                                { op("moveQueuedDown").apply(room) },
                                enabled = room.ready && index < rows.lastIndex,
                            ) {
                                Glyph(
                                    RI.ArrowDownward,
                                    if (index < rows.lastIndex) paint.accent else paint.muted,
                                    desc = "下移一位".loc,
                                )
                            }
                        }
                        IconButton({ ctx.copyText(entry.str("text")) }) {
                            Glyph(RI.ContentCopy, desc = "复制".loc)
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
                            Pill("编辑".loc, icon = RI.Edit) {
                                close()
                                room.beginEditingQueueItem(entry, expected)
                            }
                        Pill("移除".loc, color = paint.red, icon = RI.DeleteOutline) {
                            pending = op("deleteQueued")
                        }
                        Spacer(Modifier.weight(1f))
                        if (room.ready && !room.timeline.live)
                            Pill("立即发送".loc, true) { op("startQueued").apply(room) }
                    }
                }
            }
        }
        pending?.let { op ->
            Confirm("移除此条待发消息？".loc, op.row.str("text"), "移除".loc, { pending = null }, true) {
                pending = null
                op.apply(room)
            }
        }
    }
}

internal fun compactTokenCount(count: Long): String =
    when {
        count >= 1_000_000L -> String.format(Locale.US, "%.2fM", count / 1_000_000.0)
        count >= 10_000L -> String.format(Locale.US, "%.1fk", count / 1_000.0)
        count >= 1_000L -> String.format(Locale.US, "%.2fk", count / 1_000.0)
        else -> count.toString()
    }

internal fun Obj.cacheHitPercent(): Int? {
    val input = int("input")?.takeIf { it > 0 } ?: return null
    val cached = int("cached")?.takeIf { it >= 0 } ?: return null
    return ((100.0 * cached / input).roundToInt()).coerceIn(0, 100)
}

/**
 * Header / ContextSheet usage ring pill:
 * - <70% green, 70..89% orange, >=90% pulsing red!
 */
@Composable
fun ContextRingBadge(
    usage: Obj,
    online: Boolean,
    onClick: (() -> Unit)? = null,
) {
    val pct = usage.usagePercent()
    val isHighRisk = online && (pct ?: 0) >= 90
    val ringColor =
        when {
            !online -> paint.orange
            pct == null -> paint.green
            pct >= 90 -> paint.red
            pct >= 70 -> paint.orange
            else -> paint.green
        }
    val pulseAlpha =
        if (isHighRisk) {
            val inf = rememberInfiniteTransition(label = "ctx_ring_pulse")
            inf.animateFloat(
                initialValue = 1.0f,
                targetValue = 0.52f,
                animationSpec =
                    infiniteRepeatable(
                        animation = tween(850),
                        repeatMode = RepeatMode.Reverse,
                    ),
                label = "ctx_ring_alpha",
            ).value
        } else 1.0f

    Row(
        Modifier.alpha(pulseAlpha)
            .clip(CircleShape)
            .background(ringColor.copy(alpha = 0.12f))
            .border(0.6.dp, ringColor.copy(alpha = 0.36f), CircleShape)
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
            .padding(horizontal = 7.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (pct != null && online) {
            CircularProgressIndicator(
                progress = { pct / 100f },
                modifier = Modifier.size(12.dp),
                color = ringColor,
                strokeWidth = 2.dp,
                trackColor = ringColor.copy(alpha = 0.22f),
            )
        } else {
            Box(Modifier.size(6.dp).clip(CircleShape).background(ringColor))
        }
        Label(
            when {
                !online -> "连接中".loc
                pct == null -> "已连接".loc
                else -> "$pct%"
            },
            11,
            ringColor,
            bold = true,
            mono = pct != null && online,
        )
    }
}

internal fun compactBlocked(t: Timeline, queue: Obj, sent: String?): String? =
    when {
        !t.online -> "请先连接共享桌面。".loc
        "canCompact" !in t.features -> "当前网关暂不支持压缩会话上下文，请更新电脑端网关。".loc
        t.live -> "请等待当前任务结束。".loc
        t.turns.isEmpty() -> "发送第一条消息后可以压缩上下文。".loc
        t.turns.last().status == "completed" &&
            t.turns.last().items.any { it.str("role") == "compaction" } -> "上下文已压缩，继续对话后可再次压缩。".loc
        sent == t.current -> "已提交压缩请求，请在对话中查看进度。".loc
        "items" !in queue -> "暂时无法确认队列状态。".loc
        queue.flag("more") || queue["items"].rows().isNotEmpty() -> "请先处理队列中的待发消息。".loc
        else -> null
    }

@Composable
fun ContextSheet(room: Room, close: () -> Unit) {
    val t = room.timeline
    val usage = t.usage
    val pct = usage.usagePercent()
    val cacheHit = usage.cacheHitPercent()
    val problem = compactBlocked(t, room.queue, room.compactSent)
    var expected by remember { mutableStateOf<String?>(null) }
    var detail by remember { mutableStateOf(false) }
    var expanded by remember { mutableStateOf(false) }

    Sheet("上下文详情".loc, close, full = expanded) {
        ScrollBody {
            if (pct != null && pct >= 95) {
                ContextWarningBanner(
                    icon = RI.ErrorOutline,
                    title = "上下文即将溢出 (%d%%)".loc(pct),
                    detail = "继续发送可能触发上下文超限错误，建议立即压缩或开启新会话。".loc,
                    color = paint.red,
                )
            } else if (pct != null && pct >= 75) {
                ContextWarningBanner(
                    icon = RI.WarningAmber,
                    title = "上下文占用较高 (%d%%)".loc(pct),
                    detail = "适时压缩上下文有助于保持推理准确度与响应速度。".loc,
                    color = paint.orange,
                )
            }

            Panel {
                Column(
                    Modifier.fillMaxWidth().padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (pct != null) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Label("上下文占用".loc, 15, bold = true, modifier = Modifier.weight(1f))
                            if (cacheHit != null) {
                                Row(
                                    Modifier.clip(CircleShape)
                                        .background(paint.teal.copy(0.13f))
                                        .padding(horizontal = 7.dp, vertical = 2.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    Glyph(RI.Bolt, paint.teal, 12)
                                    Label("缓存 %d%%".loc(cacheHit), 11, paint.teal, bold = true, mono = true)
                                }
                            }
                            ContextRingBadge(usage, t.online)
                        }
                        val barColor =
                            when {
                                pct >= 95 -> paint.red
                                pct >= 75 -> paint.orange
                                else -> paint.green
                            }
                        Track(pct / 100f, barColor, Modifier.fillMaxWidth(), height = 6)

                        // Compact k/M summary tiles
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            usage.int("tokens")?.let { tok ->
                                ContextCompactTile("当前占用".loc, compactTokenCount(tok), barColor, Modifier.weight(1f))
                            }
                            usage.int("window")?.let { win ->
                                ContextCompactTile("窗口上限".loc, compactTokenCount(win), paint.accent, Modifier.weight(1f))
                            }
                            usage.int("total")?.let { tot ->
                                ContextCompactTile("累计消耗".loc, compactTokenCount(tot), paint.blue, Modifier.weight(1f))
                            }
                        }
                    } else {
                        Foot("电脑尚未上报本轮的上下文占用。".loc)
                    }
                }
                DividerLine(14)
                for ((key, label) in
                    listOf(
                        "tokens" to "最近上报 Token".loc,
                        "window" to "上下文窗口".loc,
                        "total" to "会话累计用量".loc,
                    )) {
                    usage.int(key)?.let { v ->
                        Line(label, "${compactTokenCount(v)}  (%,d)".format(v))
                    }
                }
                if ("input" in usage || "output" in usage) {
                    DividerLine(14)
                    Line(
                        "最近一次请求明细".loc,
                        icon = if (detail) RI.ExpandLess else RI.ExpandMore,
                        tint = paint.accent,
                    ) {
                        detail = !detail
                        if (detail) expanded = true
                    }
                    if (detail) {
                        for ((key, name) in
                            listOf(
                                "input" to "输入".loc,
                                "cached" to "其中缓存命中".loc,
                                "output" to "输出".loc,
                                "reasoning" to "其中推理".loc,
                            )) {
                            usage.int(key)?.let { v ->
                                Line(name, "%,d".format(v))
                            }
                        }
                    }
                }
            }

            if (problem != null) Foot(problem)

            Row(
                Modifier.fillMaxWidth().padding(top = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (room.feature("canCompact")) {
                    Solid(
                        "一键压缩上下文".loc,
                        Modifier.weight(1f),
                        RI.Compress,
                        enabled = room.ready && problem == null,
                    ) {
                        expected = t.current
                    }
                }
                if (room.full && !room.archived) {
                    Solid(
                        "开启新会话".loc,
                        Modifier.weight(1f),
                        RI.AddComment,
                        filled = !room.feature("canCompact"),
                    ) {
                        close()
                        room.openNewSessionInWorkspace()
                    }
                }
            }
        }
        expected?.let { turn ->
            Confirm(
                "压缩当前会话的上下文？".loc,
                "Codex 会生成摘要，可能丢失早期细节并消耗用量。操作与电脑同步。".loc,
                "开始压缩".loc,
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

@Composable
private fun ContextWarningBanner(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    detail: String,
    color: Color,
) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(color.copy(alpha = 0.10f))
            .border(0.8.dp, color.copy(alpha = 0.34f), RoundedCornerShape(14.dp))
            .padding(12.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Glyph(icon, color, 18)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Label(title, 14, color, bold = true)
            Label(detail, 12, paint.sub)
        }
    }
}

@Composable
private fun ContextCompactTile(
    label: String,
    value: String,
    accent: Color,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier
            .clip(RoundedCornerShape(12.dp))
            .background(paint.soft)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Label(label, 11, paint.sub, lines = 1)
        Label(value, 16, accent, bold = true, mono = true, lines = 1)
    }
}
