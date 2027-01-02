package page.modex.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.CallSplit
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.*
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal fun Preferences.bodySize(): Int {
    val scale = fontScaleMultiplier
    if (text("fontSizeScale").isNotBlank()) {
        return (16f * scale).roundToInt()
    }
    return when (text("font")) {
        "小" -> 14
        "大" -> 18
        "特大" -> 21
        else -> 16
    }
}

internal fun Obj.isActivityFailed(): Boolean =
    str("status") in setOf("failed", "declined", "denied", "error") ||
        (int("toolExitCode")?.let { it != 0L } == true)

private fun Obj.activityIcon(): ImageVector {
    if (flag("changes")) return RI.Difference
    when (str("toolKind")) {
        "command", "commandExecution" -> return RI.Terminal
        "webSearch", "web" -> return RI.Public
        "mcp", "mcpToolCall", "dynamicTool" -> return RI.Extension
        "subAgent", "subagent", "collabAgentToolCall", "subAgentActivity" -> return RI.Groups
    }
    return when (str("text")) {
        "运行命令" -> RI.Terminal
        "读取文件" -> RI.Description
        "浏览目录" -> RI.FolderOpen
        "搜索代码" -> RI.Search
        "查看图像", "生成图像" -> RI.Image
        "搜索网页" -> RI.Public
        "等待" -> RI.Schedule
        "子代理任务" -> RI.Groups
        else -> RI.Extension
    }
}

private fun formatDurationMs(ms: Long?): String? {
    if (ms == null || ms < 0L) return null
    if (ms < 1000L) return "${ms}ms"
    val secs = ms / 1000.0
    if (secs < 60.0) return "%.1fs".format(secs)
    val totalS = (ms / 1000L).toInt()
    return "${totalS / 60}m${totalS % 60}s"
}

private fun estimatedVisualLines(body: String): Int {
    if (body.isEmpty()) return 0
    return body.split('\n').sumOf { line ->
        if (line.isEmpty()) 1 else max(1, ceil(line.length / 24.0).toInt())
    }
}

@Composable
fun TurnContent(
    room: Room,
    turn: Turn,
    highlightedTurnId: String? = null,
) {
    val tools = room.s.prefs.text("tools", "单行摘要")
    val pending = room.timeline.reviews.map { it.str("sourceItem") }.toSet()
    val steps = room.timeline.steps[turn.id]
    val items =
        turn.items.filterNot { turn.live && it.str("role") == "assistant" && it.id in pending }
    val scope = rememberCoroutineScope()
    val loadingEarlierSteps = turn.id in room.loadingTurnItems
    var pendingOlderBanner = turn.hasMoreItems && !room.archived

    Column(
        Modifier.fillMaxWidth().padding(start = 15.dp, end = 19.dp),
        verticalArrangement = Arrangement.spacedBy(11.dp),
    ) {
        if (room.s.prefs.bool("time", true) && turn.startedAt > 0) {
            Label(
                clock(turn.startedAt),
                11,
                paint.muted,
                modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                center = true,
            )
        }
        if (pendingOlderBanner && items.firstOrNull()?.str("role") != "user") {
            LoadOlderTurnItemsPill(loadingEarlierSteps) {
                scope.launch { room.loadOlderItems(turn.id) }
            }
            pendingOlderBanner = false
        }
        var idx = 0
        while (idx < items.size) {
            val isLeadingUser = idx == 0 && items[idx].str("role") == "user"
            val item = items[idx]
            val role = item.str("role")
            if (role == "activity") {
                val start = idx
                do {
                    idx++
                } while (idx < items.size && items[idx].str("role") == "activity")
                if (tools != "省略") {
                    val run = items.subList(start, idx)
                    if (tools == "展开") {
                        var j = 0
                        while (j < run.size) {
                            val cur = run[j]
                            val isImg =
                                cur.str("text") in setOf("查看图像", "生成图像") &&
                                    cur["images"].rows().isNotEmpty()
                            if (isImg) {
                                val kStart = j
                                val label = cur.str("text")
                                do {
                                    j++
                                } while (
                                    j < run.size &&
                                        run[j].str("text") == label &&
                                        run[j]["images"].rows().isNotEmpty()
                                )
                                key(cur.id) { ImageViewStrip(room, turn.id, run.subList(kStart, j)) }
                            } else {
                                val kStart = j
                                do {
                                    j++
                                } while (
                                    j < run.size &&
                                        !(run[j].str("text") in setOf("查看图像", "生成图像") &&
                                            run[j]["images"].rows().isNotEmpty())
                                )
                                key(cur.id) {
                                    ActivityRows(room, turn.id, run.subList(kStart, j), true)
                                }
                            }
                        }
                    } else {
                        val viewed =
                            run.filter {
                                it.str("text") == "查看图像" && it["images"].rows().isNotEmpty()
                            }
                        val generated =
                            run.filter {
                                it.str("text") == "生成图像" && it["images"].rows().isNotEmpty()
                            }
                        val nonImages =
                            run.filterNot {
                                it.str("text") in setOf("查看图像", "生成图像") &&
                                    it["images"].rows().isNotEmpty()
                            }
                        // Never collapse failed or file-change activities into summary!
                        val prominent = nonImages.filter { it.flag("changes") || it.isActivityFailed() }
                        val collapsible = nonImages.filterNot { it.flag("changes") || it.isActivityFailed() }
                        if (collapsible.isNotEmpty()) {
                            key("sum_" + collapsible.first().id) {
                                ActivityRows(room, turn.id, collapsible, false)
                            }
                        }
                        if (prominent.isNotEmpty()) {
                            key("prom_" + prominent.first().id) {
                                ActivityRows(room, turn.id, prominent, true)
                            }
                        }
                        if (viewed.isNotEmpty()) {
                            key("viewed_" + run.first().id) { ImageViewStrip(room, turn.id, viewed) }
                        }
                        if (generated.isNotEmpty()) {
                            key("gen_" + run.first().id) { ImageViewStrip(room, turn.id, generated) }
                        }
                    }
                }
            } else {
                idx++
                key(item.id) {
                    when (role) {
                        "compaction" -> Pill(item.str("text").ifBlank { "上下文已压缩".loc }, icon = RI.Compress)
                        "reasoning" -> {
                            val isLastItem = idx == items.size
                            ReasoningAccordionRow(
                                item = item,
                                streaming = turn.live && isLastItem,
                            )
                        }
                        else ->
                            Bubble(
                                room = room,
                                turn = turn,
                                item = item,
                                isHighlighted = highlightedTurnId == turn.id && role == "user",
                            )
                    }
                }
                if (isLeadingUser && pendingOlderBanner) {
                    LoadOlderTurnItemsPill(loadingEarlierSteps) {
                        scope.launch { room.loadOlderItems(turn.id) }
                    }
                    pendingOlderBanner = false
                }
            }
        }
        if (!steps.isNullOrEmpty()) {
            Panel(color = paint.soft) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    val done = steps.count { it.str("status") == "completed" }
                    Label("执行计划  %1\$d/%2\$d".loc(done, steps.size), 14, bold = true)
                    Track(done.toFloat() / steps.size, paint.accent, Modifier.fillMaxWidth())
                    steps.forEach {
                        val state = it.str("status")
                        Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                            Glyph(
                                when (state) {
                                    "completed" -> RI.CheckCircle
                                    "inProgress" -> RI.Timelapse
                                    else -> RI.RadioButtonUnchecked
                                },
                                when (state) {
                                    "completed" -> paint.green
                                    "inProgress" -> paint.blue
                                    else -> paint.sub
                                },
                                16,
                            )
                            Label(it.str("step"), 14)
                        }
                    }
                }
            }
        }
        if (turn.status == "failed") {
            TurnErrorRescueCard(room, turn)
        } else if (turn.status == "interrupted") {
            Row(
                Modifier.fillMaxWidth().padding(vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Glyph(RI.StopCircle, paint.sub, 14)
                Label("本轮已中断".loc, 12, paint.sub)
            }
        }
    }
}

@Composable
fun ActiveTurnStatusPill(turn: Turn, hasReviews: Boolean) {
    var nowSec by remember { mutableLongStateOf(System.currentTimeMillis() / 1000L) }
    LaunchedEffect(turn.id, turn.startedAt) {
        while (true) {
            nowSec = System.currentTimeMillis() / 1000L
            delay(1000L)
        }
    }
    val elapsed =
        remember(nowSec, turn.startedAt) {
            if (turn.startedAt <= 0L) null
            else {
                val secs = (nowSec - turn.startedAt).coerceAtLeast(0L).toInt()
                when {
                    secs < 2 -> null
                    secs >= 3600 -> "%d时%d分".loc(secs / 3600, (secs % 3600) / 60)
                    secs >= 60 -> "%d分%d秒".loc(secs / 60, secs % 60)
                    else -> "%d秒".loc(secs)
                }
            }
        }
    val phase =
        remember(turn.items, hasReviews) {
            if (hasReviews) return@remember "等待确认".loc
            val last = turn.items.lastOrNull() ?: return@remember "处理中".loc
            when (last.str("role")) {
                "compaction" -> "正在压缩上下文".loc
                "reasoning" -> "正在深度思考".loc
                "activity" ->
                    if (last.str("status") == "inProgress") {
                        when (last.str("text")) {
                            "运行命令" -> "正在运行命令".loc
                            "读取文件" -> "正在读取文件".loc
                            "浏览目录" -> "正在浏览目录".loc
                            "搜索代码" -> "正在搜索代码".loc
                            "查看图像" -> "正在查看图像".loc
                            "生成图像" -> "正在生成图像".loc
                            "搜索网页" -> "正在搜索网页".loc
                            "子代理任务" -> "子代理运行中".loc
                            else -> "运行中".loc
                        }
                    } else "处理中".loc
                else -> "处理中".loc
            }
        }

    Row(
        Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
            .clip(CircleShape)
            .background(paint.soft)
            .border(0.6.dp, paint.line, CircleShape)
            .padding(horizontal = 11.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp, color = paint.accent)
        Label(phase, 12, paint.ink, bold = true)
        if (elapsed != null) {
            Label("·", 12, paint.muted)
            Label(elapsed, 11, paint.sub, mono = true)
        }
    }
}

@Composable
private fun ReasoningAccordionRow(item: Obj, streaming: Boolean) {
    val cleaned = remember(item) { item.str("text").trim() }
    if (cleaned.isEmpty() && !streaming) return
    var expanded by remember(item.id) { mutableStateOf(false) }
    val previewLine =
        remember(cleaned) {
            cleaned.lines().asReversed().firstOrNull { it.isNotBlank() }?.trim().orEmpty()
        }
    val scale = LocalFontScale.current

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier.clip(CircleShape)
                .background(paint.accent.copy(alpha = if (streaming) 0.12f else 0.08f))
                .clickable { expanded = !expanded }
                .padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (streaming) {
                CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 1.6.dp, color = paint.accent)
            } else {
                Glyph(RI.Psychology, paint.accent, 14)
            }
            Label(
                if (streaming) "正在思考…".loc else "已思考 · %d 字".loc(cleaned.length),
                12,
                if (streaming) paint.accent else paint.sub,
                bold = true,
            )
            Glyph(
                if (expanded) RI.ExpandLess else RI.ExpandMore,
                paint.sub,
                15,
            )
        }

        if (streaming && !expanded && previewLine.isNotEmpty()) {
            Box(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(paint.soft.copy(alpha = 0.72f))
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            ) {
                Label(previewLine, 12, paint.sub, lines = 2)
            }
        }

        AnimatedVisibility(visible = expanded && cleaned.isNotEmpty()) {
            Box(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(paint.soft.copy(alpha = 0.76f))
                    .border(0.7.dp, paint.accent.copy(0.20f), RoundedCornerShape(12.dp))
                    .padding(11.dp)
            ) {
                RichText(
                    text = cleaned,
                    font = (14f * scale).roundToInt(),
                    color = paint.sub,
                    streaming = streaming,
                    selectCode = false,
                ) {}
            }
        }
    }
}

@Composable
private fun TurnErrorRescueCard(room: Room, turn: Turn) {
    val kind = turn.errorKind
    when (kind) {
        "context_overflow" -> {
            Column(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(paint.orange.copy(alpha = 0.09f))
                    .border(0.9.dp, paint.orange.copy(alpha = 0.36f), RoundedCornerShape(14.dp))
                    .padding(13.dp),
                verticalArrangement = Arrangement.spacedBy(9.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Glyph(RI.WarningAmber, paint.orange, 18)
                    Label("上下文窗口已满".loc, 14, paint.ink, bold = true)
                }
                Label(
                    "本轮消息超出模型上下文上限。可先压缩历史上下文继续当前会话，或在同工作区开启全新会话。".loc,
                    12,
                    paint.sub,
                )
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (room.feature("canCompact")) {
                        Solid(
                            "一键压缩上下文".loc,
                            Modifier.weight(1f),
                            RI.Compress,
                            color = paint.orange,
                        ) {
                            room.page = "上下文"
                        }
                    }
                    if (room.full && !room.archived) {
                        Solid(
                            "开启新会话".loc,
                            Modifier.weight(1f),
                            RI.AddComment,
                            filled = false,
                        ) {
                            room.openNewSessionInWorkspace()
                        }
                    }
                }
            }
        }
        "rate_limit", "auth_required", "network" -> {
            val (icon, title, detail, color) =
                when (kind) {
                    "rate_limit" ->
                        Quad(
                            RI.Speed,
                            "已触发请求速率限制".loc,
                            "请稍候片刻再重试，或切换其他可用模型。".loc,
                            paint.orange,
                        )
                    "auth_required" ->
                        Quad(
                            RI.ManageAccounts,
                            "电脑端需要重新登录".loc,
                            "请在电脑端 Codex 客户端完成账号授权后再继续。".loc,
                            paint.red,
                        )
                    else ->
                        Quad(
                            RI.WifiOff,
                            "网络请求中断".loc,
                            "请检查电脑端网络连接与代理状态后重试。".loc,
                            paint.orange,
                        )
                }
            Row(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(color.copy(alpha = 0.09f))
                    .border(0.8.dp, color.copy(alpha = 0.30f), RoundedCornerShape(12.dp))
                    .padding(11.dp),
                horizontalArrangement = Arrangement.spacedBy(9.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Glyph(icon, color, 17)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Label(title, 13, color, bold = true)
                    Label(detail, 12, paint.sub)
                }
            }
        }
        else -> {
            Label(
                "本轮执行失败".loc,
                12,
                paint.sub,
                modifier = Modifier.fillMaxWidth(),
                center = true,
            )
        }
    }
}

private data class Quad<A, B, C, D>(val a: A, val b: B, val c: C, val d: D)

@Composable
fun OptimisticUserBubbleRow(preview: SendingPreview, prefs: Prefs) {
    val scale = LocalFontScale.current
    val style = UserBubbleStyle.fromKey(prefs.userBubbleStyle).colors(paint.dark)
    val parsed = remember(preview.text) { QuotedText.extractLeadingQuotes(preview.text) }

    Column(
        Modifier.fillMaxWidth().padding(start = 15.dp, end = 19.dp),
        horizontalAlignment = Alignment.End,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (preview.thumbnails.isNotEmpty()) {
            LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                items(preview.thumbnails) { bmp ->
                    Image(
                        bmp.asImageBitmap(),
                        "发送中图片".loc,
                        Modifier.size(72.dp).clip(RoundedCornerShape(11.dp)),
                        contentScale = ContentScale.Crop,
                    )
                }
            }
        }
        if (preview.files.isNotEmpty()) {
            Column(
                horizontalAlignment = Alignment.End,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                preview.files.forEach { file ->
                    MessageFileCard(file = file, onClick = null)
                }
            }
        }
        if (preview.text.isNotBlank()) {
            BoxWithConstraints(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterEnd) {
                Column(
                    Modifier.widthIn(max = maxWidth * 0.89f)
                        .clip(RoundedCornerShape(18.dp))
                        .background(style.background.copy(alpha = 0.88f))
                        .then(
                            if (style.border != null)
                                Modifier.border(0.65.dp, style.border, RoundedCornerShape(18.dp))
                            else Modifier
                        )
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    parsed.quotes.forEach { q ->
                        UserBubbleQuotedTextCard(q, scale, style)
                    }
                    if (parsed.body.isNotEmpty()) {
                        Text(
                            parsed.body,
                            color = style.foreground,
                            fontSize = (15.5f * scale).sp,
                            lineHeight = (22f * scale).sp,
                        )
                    }
                }
            }
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            CircularProgressIndicator(Modifier.size(11.dp), strokeWidth = 1.6.dp, color = paint.accent)
            Label(if (preview.confirming) "同步确认中…".loc else "发送中…".loc, 11, paint.sub)
        }
    }
}

private fun summarizeActivities(entries: List<Obj>): String {
    var cmd = 0
    var read = 0
    var search = 0
    var image = 0
    var web = 0
    var subagent = 0
    var other = 0
    for (entry in entries) {
        when (entry.str("text")) {
            "运行命令" -> cmd++
            "读取文件", "浏览目录" -> read++
            "搜索代码" -> search++
            "查看图像", "生成图像" -> image++
            "搜索网页" -> web++
            "子代理任务" -> subagent++
            else -> other++
        }
    }
    val parts = buildList {
        if (cmd > 0) add("运行 %d 条命令".loc(cmd))
        if (read > 0) add("探索 %d 处文件".loc(read))
        if (search > 0) add("检索 %d 次".loc(search))
        if (image > 0) add("查看 %d 张图像".loc(image))
        if (web > 0) add("搜索网页 %d 次".loc(web))
        if (subagent > 0) add("子代理 %d 次".loc(subagent))
        if (other > 0) add("%d 项工具".loc(other))
    }
    val running = entries.any { it.str("status") == "inProgress" }
    val joined = parts.joinToString(" · ")
    return if (running) "正在%s…".loc(joined) else "已%s".loc(joined)
}

@Composable
private fun ActivityRows(room: Room, turn: String, entries: List<Obj>, expand: Boolean) {
    var open by remember(expand) { mutableStateOf(expand) }
    var target by remember { mutableStateOf<Obj?>(null) }
    val hasChanges = entries.any { it.flag("changes") } && room.feature("canReadChanges")
    if (!open && entries.size > 1) {
        Row(
            Modifier.fillMaxWidth().clickable { open = true }.padding(vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(RI.Terminal, paint.muted, 16)
            Label(
                summarizeActivities(entries) + if (hasChanges) " · " + "有文件改动".loc else "",
                13,
                paint.sub,
            )
            Glyph(RI.ExpandMore, paint.muted, 15)
        }
    } else {
        if (entries.size > 1 && !expand) {
            Pill("收起工具调用".loc, icon = RI.ExpandLess) { open = false }
        }
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            entries.forEach { item ->
                key(item.id) {
                    ActivityRow(
                        room = room,
                        turnId = turn,
                        item = item,
                        onOpenDiff = { target = item },
                    )
                }
            }
        }
    }
    target?.let { item -> ChangeDetail(room, turn, item.id) { target = null } }
}

@Composable
private fun LoadOlderTurnItemsPill(loading: Boolean, onClick: () -> Unit) {
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Row(
            Modifier.clip(CircleShape)
                .background(paint.soft)
                .border(0.6.dp, paint.line, CircleShape)
                .clickable(enabled = !loading, onClick = onClick)
                .padding(horizontal = 12.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (loading) {
                CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 1.6.dp, color = paint.accent)
            } else {
                Glyph(RI.History, paint.accent, 14)
            }
            Label("展开更早的过程记录".loc, 12, paint.accent, bold = true)
        }
    }
}

@Composable
private fun ActivityRow(
    room: Room,
    turnId: String,
    item: Obj,
    onOpenDiff: () -> Unit,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val failed = item.isActivityFailed()
    val status = item.str("status")
    val diff = item.flag("changes") && room.feature("canReadChanges")
    val subtitle =
        item.str("toolQuery").trim().ifEmpty { item.str("toolDetail").trim() }.ifEmpty { null }
    val outputDeferred = item.flag("outputDeferred")
    var loadedOutput by remember(item.id) { mutableStateOf<String?>(null) }
    var loadingOutput by remember(item.id) { mutableStateOf(false) }
    val output = item.str("toolOutput").ifBlank { loadedOutput.orEmpty() }.trim()
    val hasOutput = output.isNotEmpty() || outputDeferred
    val exitCode = item.int("toolExitCode")
    val duration = formatDurationMs(item.int("toolDurationMs"))
    var outputExpanded by remember(item.id) { mutableStateOf(false) }

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        val rowModifier =
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .then(
                    when {
                        diff -> Modifier.clickable(onClick = onOpenDiff)
                        hasOutput ->
                            Modifier.clickable {
                                val next = !outputExpanded
                                outputExpanded = next
                                if (next && output.isEmpty() && outputDeferred && !loadingOutput) {
                                    loadingOutput = true
                                    scope.launch {
                                        val fetched = room.loadItemOutput(turnId, item.id)
                                        if (fetched != null) loadedOutput = fetched
                                        loadingOutput = false
                                    }
                                }
                            }
                        else -> Modifier
                    }
                )
                .padding(horizontal = 6.dp, vertical = 4.dp)

        Row(
            rowModifier,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val iconTint =
                when {
                    failed -> paint.orange
                    diff -> paint.blue
                    else -> paint.muted
                }
            Glyph(item.activityIcon(), iconTint, 16)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Label(
                        item.str("text").ifBlank { "工具调用".loc }.loc,
                        13,
                        if (failed) paint.ink else if (diff) paint.blue else paint.sub,
                        bold = subtitle != null || failed || diff,
                        lines = 1,
                    )
                    if (exitCode != null) {
                        val ecColor = if (exitCode == 0L) paint.green else paint.orange
                        Box(
                            Modifier.clip(CircleShape)
                                .background(ecColor.copy(0.13f))
                                .padding(horizontal = 5.dp, vertical = 1.dp)
                        ) {
                            Label("exit $exitCode", 10, ecColor, bold = true, mono = true)
                        }
                    }
                    if (duration != null) {
                        Label(duration, 10, paint.muted, mono = true)
                    }
                }
                if (subtitle != null) {
                    Label(
                        subtitle,
                        11,
                        paint.sub,
                        mono = true,
                        lines = if (outputExpanded) 4 else 1,
                    )
                }
            }

            when {
                status == "inProgress" ->
                    CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 1.6.dp, color = paint.accent)
                failed -> {
                    Box(
                        Modifier.clip(CircleShape)
                            .background(paint.orange.copy(0.14f))
                            .padding(horizontal = 6.dp, vertical = 2.dp)
                    ) {
                        Label(
                            if (status in setOf("declined", "denied")) "已拒绝".loc else "失败".loc,
                            10,
                            paint.orange,
                            bold = true,
                        )
                    }
                }
                status == "completed" -> Glyph(RI.Check, paint.green.copy(0.85f), 14, "已完成".loc)
            }
            if (diff) Glyph(RI.ChevronRight, paint.blue, 17)
            else if (hasOutput)
                Glyph(if (outputExpanded) RI.ExpandLess else RI.ExpandMore, paint.muted, 15)
        }

        AnimatedVisibility(visible = outputExpanded && hasOutput) {
            Column(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 6.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(paint.soft)
                    .border(0.7.dp, paint.line, RoundedCornerShape(10.dp))
            ) {
                Row(
                    Modifier.fillMaxWidth()
                        .background(paint.card.copy(alpha = 0.7f))
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Label("输出详情".loc, 11, paint.sub, bold = true, modifier = Modifier.weight(1f))
                    if (output.isNotEmpty()) {
                        Row(
                            Modifier.clip(CircleShape)
                                .clickable { ctx.copyText(output) }
                                .padding(horizontal = 6.dp, vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Glyph(RI.ContentCopy, paint.sub, 13)
                            Label("复制".loc, 11, paint.sub)
                        }
                    }
                }
                DividerLine()
                if (loadingOutput && output.isEmpty()) {
                    Row(
                        Modifier.fillMaxWidth().padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.6.dp, color = paint.accent)
                        Label("正在加载输出…".loc, 12, paint.sub)
                    }
                } else {
                    Box(
                        Modifier.fillMaxWidth()
                            .heightIn(max = 220.dp)
                            .verticalScroll(rememberScrollState())
                            .horizontalScroll(rememberScrollState())
                            .padding(10.dp)
                    ) {
                        Label(output, 11, paint.ink, mono = true)
                    }
                }
            }
        }
    }
}

@Composable
private fun Bubble(
    room: Room,
    turn: Turn,
    item: Obj,
    isHighlighted: Boolean = false,
) {
    val ctx = LocalContext.current
    val prefs = room.s.prefs
    val scale = LocalFontScale.current
    val role = item.str("role")
    val user = role == "user"
    val isPlan = role == "plan"
    val isAssistantLike = role in setOf("assistant", "plan")
    val text = item.str("text")
    val font = (16f * scale).roundToInt()

    val isDark = paint.dark
    val userColors = remember(prefs.userBubbleStyle, isDark) {
        UserBubbleStyle.fromKey(prefs.userBubbleStyle).colors(isDark)
    }
    val background = if (user) userColors.background else paint.soft
    val ink = if (user) userColors.foreground else paint.ink

    val highlightRingColor by
        animateColorAsState(
            targetValue = if (isHighlighted) paint.accent else Color.Transparent,
            animationSpec = tween(320),
            label = "jump_ring",
        )

    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    var menu by remember { mutableStateOf(false) }
    var fork by remember(turn.id) { mutableStateOf(false) }
    var revertConfirm by remember(turn.id) { mutableStateOf(false) }
    var sheet by remember { mutableStateOf("") }
    var website by remember { mutableStateOf("") }
    var longPromptExpanded by remember(item.id) { mutableStateOf(false) }

    fun openLink(raw: String) {
        if (raw.startsWith("https://") || raw.startsWith("http://")) {
            website = raw
            return
        }
        val path = documentPath(raw)
        if (path == null) {
            room.s.notify("不支持此链接。".loc)
            return
        }
        if (!room.feature("canReadDocuments") && !room.feature("canReadWorkspace")) {
            room.s.notify(Fault.DENIED.note.loc)
            return
        }
        val ext = path.substringAfterLast('.').lowercase()
        if (ext in setOf("png", "jpg", "jpeg", "gif", "webp") && room.feature("canReadDocuments")) {
            val doc = Document(path, turn.id, item.id)
            room.galleryState = GalleryState(listOf(GalleryItem(path.substringAfterLast('/'), doc)), 0)
        } else {
            room.target = Document(path, turn.id, item.id, line = documentLine(raw))
        }
    }

    val photos = item["images"].rows()
    val parsedBlock = remember(text, user) { if (user) AttachmentRules.parseBlock(text) else null }
    val parsedUser =
        remember(parsedBlock, user) {
            if (user && parsedBlock != null) QuotedText.extractLeadingQuotes(parsedBlock.body)
            else null
        }
    val userFiles = parsedBlock?.files.orEmpty()
    val hasUserTextBubble =
        if (user && parsedUser != null) parsedUser.quotes.isNotEmpty() || parsedUser.body.isNotEmpty()
        else text.isNotBlank()

    Column(
        Modifier.fillMaxWidth(),
        horizontalAlignment = if (user) Alignment.End else Alignment.Start,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        // User attached photos render cleanly above the text bubble
        if (user && photos.isNotEmpty()) {
            UserBubblePhotos(room, turn.id, item.id, photos)
        }

        // User attached files (WeChat ZIP archives, PDFs, Office docs, code, media)
        if (user && userFiles.isNotEmpty()) {
            Column(
                horizontalAlignment = Alignment.End,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                userFiles.forEach { file ->
                    MessageFileCard(
                        file = file,
                        onClick =
                            if (!file.attachmentId.isNullOrBlank()) {
                                { room.previewAttachment = file }
                            } else null,
                    )
                }
            }
        }

        if (hasUserTextBubble || (!user && photos.isNotEmpty())) {
            BoxWithConstraints(
                Modifier.fillMaxWidth(),
                contentAlignment = if (user) Alignment.CenterEnd else Alignment.CenterStart,
            ) {
                val shape = RoundedCornerShape(18.dp)
                val borderModifier =
                    when {
                        isHighlighted -> Modifier.border(2.dp, highlightRingColor, shape)
                        isPlan -> Modifier.border(1.dp, paint.accent.copy(alpha = 0.55f), shape)
                        user && userColors.border != null -> Modifier.border(0.65.dp, userColors.border, shape)
                        else -> Modifier
                    }

                val userBody = parsedUser?.body.orEmpty()
                val rawLines = remember(userBody) { if (userBody.isEmpty()) 0 else userBody.count { it == '\n' } + 1 }
                val visualLines = remember(userBody) { estimatedVisualLines(userBody) }
                val isLongPrompt = user && visualLines > 8 && userBody.length > 160

                Column(
                    Modifier.widthIn(max = maxWidth * if (user) .89f else .965f)
                        .clip(shape)
                        .background(background)
                        .then(borderModifier)
                        .pointerInput(item.id) {
                            detectTapGestures(
                                onLongPress = {
                                    if (prefs.bool("haptic", true))
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    menu = true
                                }
                            )
                        }
                        .padding(
                            start = 14.dp,
                            end = 14.dp,
                            top = 10.dp,
                            bottom = if (isLongPrompt) 4.dp else 10.dp,
                        ),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (isPlan) {
                        Row(
                            Modifier.clip(CircleShape)
                                .background(paint.accent.copy(alpha = 0.14f))
                                .padding(horizontal = 8.dp, vertical = 3.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Glyph(RI.Checklist, paint.accent, 13)
                            Label("执行计划".loc, 11, paint.accent, bold = true)
                        }
                    }

                    if (user && parsedUser != null) {
                        parsedUser.quotes.forEach { q ->
                            UserBubbleQuotedTextCard(q, scale, userColors)
                        }
                        if (userBody.isNotEmpty()) {
                            if (isLongPrompt && !longPromptExpanded) {
                                Box(Modifier.fillMaxWidth().heightIn(max = (146f * scale).dp)) {
                                    Text(
                                        userBody,
                                        color = ink,
                                        fontSize = (15.5f * scale).sp,
                                        lineHeight = (22f * scale).sp,
                                    )
                                    Box(
                                        Modifier.align(Alignment.BottomCenter)
                                            .fillMaxWidth()
                                            .height((44f * scale).dp)
                                            .background(
                                                Brush.verticalGradient(
                                                    listOf(
                                                        Color.Transparent,
                                                        background.copy(alpha = 0.78f),
                                                        background,
                                                    )
                                                )
                                            )
                                    )
                                }
                            } else {
                                Text(
                                    userBody,
                                    color = ink,
                                    fontSize = (15.5f * scale).sp,
                                    lineHeight = (22f * scale).sp,
                                )
                            }
                        }
                        if (isLongPrompt) {
                            HorizontalDivider(
                                thickness = 0.5.dp,
                                color = ink.copy(alpha = if (userColors.isLightSurface) 0.14f else 0.22f),
                            )
                            Row(
                                Modifier.fillMaxWidth()
                                    .clickable { longPromptExpanded = !longPromptExpanded }
                                    .padding(vertical = 5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Label(
                                    "%d 行 · %d 字".loc(max(rawLines, visualLines), userBody.length),
                                    11,
                                    ink.copy(alpha = 0.74f),
                                    mono = true,
                                    modifier = Modifier.weight(1f),
                                )
                                Row(
                                    Modifier.clip(CircleShape)
                                        .background(
                                            ink.copy(alpha = if (userColors.isLightSurface) 0.10f else 0.18f)
                                        )
                                        .padding(horizontal = 9.dp, vertical = 3.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    Label(
                                        if (longPromptExpanded) "收起".loc else "展开全文".loc,
                                        11,
                                        ink,
                                        bold = true,
                                    )
                                    Glyph(
                                        if (longPromptExpanded) RI.ExpandLess else RI.ExpandMore,
                                        ink,
                                        13,
                                    )
                                }
                            }
                        }
                    } else if (text.isNotBlank()) {
                        RichText(
                            text,
                            font,
                            ink,
                            turn.live,
                            image = { raw, alt ->
                                val path = documentPath(raw)
                                if (
                                    path != null &&
                                        room.feature("canReadDocuments") &&
                                        prefs.bool("inline", true) &&
                                        path.substringAfterLast('.').lowercase() in
                                            setOf("png", "jpg", "jpeg", "gif", "webp") &&
                                        text.substringBefore(raw).split("![", limit = 17).size <= 16
                                ) {
                                    val file = Document(path, turn.id, item.id)
                                    InlinePhoto(room, file)
                                } else Pill(alt.ifBlank { "查看图片".loc }, icon = RI.Image) { openLink(raw) }
                            },
                            selectCode = false,
                            link = ::openLink,
                        )
                        if (isAssistantLike) {
                            InlineLinkedImagesRow(room, turn.id, item.id, text)
                        }
                    }

                    if (!user && photos.isNotEmpty()) {
                        val galleryItems =
                            remember(photos, turn.id, item.id) {
                                photos.mapIndexed { idx, src ->
                                    GalleryItem(
                                        if (photos.size == 1) "图片".loc else "图片 %d".loc(idx + 1),
                                        Document("", turn.id, item.id, src),
                                    )
                                }
                            }
                        Row(
                            Modifier.horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            photos.forEachIndexed { index, _ ->
                                Pill(
                                    if (photos.size == 1) "查看图片".loc else "图片 %d".loc(index + 1),
                                    icon = RI.Image,
                                    color = paint.accent,
                                ) {
                                    room.galleryState = GalleryState(galleryItems, index)
                                }
                            }
                        }
                    }
                }

                DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
                    if (text.isNotBlank()) {
                        MenuEntry("选择文本".loc, RI.TextFields) {
                            menu = false
                            sheet = "选取"
                        }
                        MenuEntry("复制全文".loc, RI.ContentCopy) {
                            menu = false
                            if (user || text.length <= 2048) {
                                ctx.copyText(if (user) text else plainText(text))
                            } else {
                                scope.launch {
                                    val plain = withContext(Dispatchers.Default) { plainText(text) }
                                    ctx.copyText(plain)
                                }
                            }
                        }
                        if (!user) {
                            MenuEntry("复制 Markdown".loc, RI.Code) {
                                menu = false
                                ctx.copyText(text)
                            }
                        }
                        val isStreamingItem = turn.live && turn.items.lastOrNull()?.id == item.id
                        if (!isStreamingItem && isAssistantLike) {
                            MenuEntry("查看与分享文档".loc, RI.Description) {
                                menu = false
                                sheet = "文档"
                            }
                        }
                        if (user || (!isStreamingItem && isAssistantLike)) {
                            MenuEntry("分享长图".loc, RI.AddPhotoAlternate) {
                                menu = false
                                sheet = "长图"
                            }
                        }
                        if (
                            isAssistantLike &&
                                turn.status == "completed" &&
                                !room.archived &&
                                room.full &&
                                room.feature("canFork") &&
                                room.ready
                        ) {
                            MenuEntry("分叉会话".loc, Icons.AutoMirrored.Rounded.CallSplit) {
                                menu = false
                                fork = true
                            }
                        }
                        if (!room.archived) {
                            MenuEntry("引用".loc, RI.FormatQuote) {
                                menu = false
                                if (user || text.length <= 2048) {
                                    room.quote(if (user) text else plainText(text))
                                } else {
                                    scope.launch {
                                        val plain = withContext(Dispatchers.Default) { plainText(text) }
                                        if (!room.archived) room.quote(plain)
                                    }
                                }
                            }
                        }
                        if (user && !room.archived) {
                            MenuEntry("再次编辑".loc, RI.Edit) {
                                menu = false
                                room.draft =
                                    listOf(room.draft, text).filter { it.isNotEmpty() }.joinToString("\n")
                            }
                        }
                        if (
                            !room.archived &&
                                room.full &&
                                !room.timeline.live &&
                                room.ready &&
                                turn.status == "completed"
                        ) {
                            MenuEntry(
                                "撤销到此轮".loc,
                                Icons.AutoMirrored.Rounded.Undo,
                                danger = true,
                            ) {
                                menu = false
                                revertConfirm = true
                            }
                        }
                        MenuEntry("分享".loc, RI.IosShare) {
                            menu = false
                            ctx.shareText(text)
                        }
                    }
                }
            }
        }
    }

    if (fork) ForkConfirm(room, turn.id) { fork = false }
    if (revertConfirm) {
        Confirm(
            "撤销到此轮之前？".loc,
            "将从电脑与手机移除本轮及之后的对话历史，此操作不可撤销。".loc,
            "确认撤销".loc,
            { revertConfirm = false },
            danger = true,
        ) {
            revertConfirm = false
            room.revert(turn.id)
        }
    }
    when (sheet) {
        "选取" -> SelectWords(room, text, user) { sheet = "" }
        "文档" -> ReplyDocument(room, turn.id, item) { sheet = "" }
        "长图" -> ReplyCard(room, turn.id, item) { sheet = "" }
    }
    if (website.isNotBlank())
        Confirm("在浏览器中打开链接？".loc, website, "打开".loc, { website = "" }) {
            ctx.openSite(website)
            website = ""
        }
}

@Composable
private fun HighlightedSnippetText(
    source: String,
    query: String,
    size: Int,
    color: Color,
    bold: Boolean = false,
    maxLines: Int = 2,
) {
    val cleanQuery = query.trim()
    if (cleanQuery.isEmpty()) {
        Label(source, size, color, bold = bold, lines = maxLines)
        return
    }
    val highlightBg = paint.orange.copy(alpha = 0.28f)
    val inkColor = paint.ink
    val annotated =
        remember(source, cleanQuery, highlightBg, inkColor) {
            var display = source
            val firstIdx = source.indexOf(cleanQuery, ignoreCase = true)
            if (source.length > 120 && firstIdx > 36) {
                display = "…" + source.substring((firstIdx - 24).coerceAtLeast(0))
            }
            buildAnnotatedString {
                var pos = 0
                while (pos < display.length) {
                    val found = display.indexOf(cleanQuery, startIndex = pos, ignoreCase = true)
                    if (found < 0) {
                        append(display.substring(pos))
                        break
                    }
                    if (found > pos) append(display.substring(pos, found))
                    withStyle(
                        SpanStyle(
                            background = highlightBg,
                            color = inkColor,
                            fontWeight = FontWeight.Bold,
                        )
                    ) {
                        append(display.substring(found, found + cleanQuery.length))
                    }
                    pos = found + cleanQuery.length
                }
            }
        }
    Text(
        annotated,
        color = color,
        fontSize = size.sp,
        fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal,
        lineHeight = (size * 1.38f).sp,
        maxLines = maxLines,
        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
    )
}

@Composable
fun OutlineSheet(
    room: Room,
    position: Int,
    close: () -> Unit,
    jump: (String) -> Unit,
    end: () -> Unit,
) {
    val t = room.timeline
    val here = room.turnAt(position)
    val more = room.earlier.orEmpty()
    val partial = !room.knownTotal
    var text by remember { mutableStateOf("") }
    val state = rememberLazyListState()
    val entries =
        more +
            t.turns.map {
                val hasPlan = it.items.any { item -> item.str("role") == "plan" }
                fields(
                    "id" to it.id,
                    "prompt" to it.prompt,
                    "reply" to it.reply,
                    "startedAt" to it.startedAt,
                    "hasPlan" to hasPlan,
                )
            }
    val filtered =
        entries.withIndex().filter {
            val q = text.trim()
            q.isEmpty() ||
                it.value.str("prompt").contains(q, true) ||
                it.value.str("reply").contains(q, true)
        }
    LaunchedEffect(more, text) {
        if (filtered.isNotEmpty())
            state.scrollToItem(if (text.isBlank()) (position - 2).coerceAtLeast(0) else 0)
    }
    Sheet("对话大纲与步骤导航".loc, close) {
        Input(
            text,
            { text = it },
            "搜索问题和回复".loc,
            Modifier.padding(horizontal = 17.dp, vertical = 9.dp),
            search = true,
            background = paint.card,
        )
        LazyColumn(
            Modifier.weight(1f).padding(horizontal = 16.dp),
            state = state,
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            items(filtered, key = { it.value.id }) { (i, row) ->
                val selected = here == row.id
                val promptText = row.str("prompt").trim()
                val replyText = row.str("reply").trim()
                val isPlanTurn = row.flag("hasPlan")
                Row(
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(11.dp),
                ) {
                    Box(
                        Modifier.padding(top = 18.dp)
                            .size(9.dp)
                            .clip(CircleShape)
                            .background(if (selected) paint.accent else paint.card)
                            .border(1.dp, paint.accent, CircleShape)
                    )
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(15.dp))
                            .background(if (selected) paint.accent.copy(.11f) else paint.card)
                            .clickable { jump(row.id) }
                            .padding(13.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Label("第 %d 轮".loc(i + 1), 12, paint.accent, true)
                            Label(
                                "   " + clock(row.int("startedAt")),
                                11,
                                paint.sub,
                                modifier = Modifier.weight(1f),
                            )
                            if (selected) Label("当前位置".loc, 11, paint.accent, bold = true)
                        }
                        Row(
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(
                                Modifier.padding(top = 2.dp)
                                    .clip(CircleShape)
                                    .background(paint.accent.copy(0.13f))
                                    .padding(horizontal = 6.dp, vertical = 1.dp)
                            ) {
                                Label("提问".loc, 10, paint.accent, bold = true)
                            }
                            Box(Modifier.weight(1f)) {
                                HighlightedSnippetText(
                                    promptText.ifBlank { "查看本轮".loc },
                                    text,
                                    14,
                                    paint.ink,
                                    bold = true,
                                    maxLines = 2,
                                )
                            }
                        }
                        if (replyText.isNotBlank()) {
                            Row(
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                val replyTint = if (isPlanTurn) paint.blue else paint.teal
                                Box(
                                    Modifier.padding(top = 2.dp)
                                        .clip(CircleShape)
                                        .background(replyTint.copy(0.13f))
                                        .padding(horizontal = 6.dp, vertical = 1.dp)
                                ) {
                                    Label(if (isPlanTurn) "计划".loc else "回复".loc, 10, replyTint, bold = true)
                                }
                                Box(Modifier.weight(1f)) {
                                    HighlightedSnippetText(
                                        replyText,
                                        text,
                                        13,
                                        paint.sub,
                                        maxLines = 2,
                                    )
                                }
                            }
                        }
                    }
                }
            }
            if (filtered.isEmpty()) item { EmptyView("未找到匹配的轮次".loc) }
        }
        Row(
            Modifier.fillMaxWidth().padding(9.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            TextButton(
                enabled = !partial && entries.isNotEmpty(),
                onClick = { entries.firstOrNull()?.let { jump(it.id) } },
            ) {
                Text("↑  " + "跳到开头".loc)
            }
            Label(
                if (partial) "最近 %d 轮".loc(entries.size) else "%d 轮".loc(entries.size),
                13,
                paint.sub,
            )
            TextButton(onClick = end) { Text("↓  " + "跳到最新".loc) }
        }
    }
}
