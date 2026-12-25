package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.CallSplit
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*

internal fun Preferences.bodySize() =
    when (text("font")) {
        "小" -> 14
        "大" -> 18
        "特大" -> 21
        else -> 16
    }

@Composable
fun TurnContent(room: Room, turn: Turn) {
    val tools = room.s.prefs.text("tools", "单行摘要")
    val pending = room.timeline.reviews.map { it.str("sourceItem") }.toSet()
    val steps = room.timeline.steps[turn.id]
    val items =
        turn.items.filterNot { turn.live && it.str("role") == "assistant" && it.id in pending }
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
        var idx = 0
        while (idx < items.size) {
            val item = items[idx]
            if (item.str("role") == "activity") {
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
                        val others =
                            run.filterNot {
                                it.str("text") in setOf("查看图像", "生成图像") &&
                                    it["images"].rows().isNotEmpty()
                            }
                        if (others.isNotEmpty())
                            key(others.first().id) { ActivityRows(room, turn.id, others, false) }
                        if (viewed.isNotEmpty())
                            key(viewed.first().id) { ImageViewStrip(room, turn.id, viewed) }
                        if (generated.isNotEmpty())
                            key(generated.first().id) { ImageViewStrip(room, turn.id, generated) }
                    }
                }
            } else {
                idx++
                key(item.id) {
                    if (item.str("role") == "compaction") Pill(item.str("text"), icon = RI.Compress)
                    else Bubble(room, turn, item)
                }
            }
        }
        if (!steps.isNullOrEmpty())
            Panel(color = paint.soft) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    val done = steps.count { it.str("status") == "completed" }
                    Label("执行计划  $done/${steps.size}", 14, bold = true)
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
        if (turn.status in setOf("interrupted", "failed")) {
            Label(
                if (turn.status == "failed") "本轮执行失败" else "本轮已中断",
                12,
                paint.sub,
                modifier = Modifier.fillMaxWidth(),
                center = true,
            )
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
        if (cmd > 0) add("运行 $cmd 条命令")
        if (read > 0) add("探索 $read 处文件")
        if (search > 0) add("检索 $search 次")
        if (image > 0) add("查看 $image 张图像")
        if (web > 0) add("搜索网页 $web 次")
        if (subagent > 0) add("子代理 $subagent 次")
        if (other > 0) add("$other 项工具")
    }
    val running = entries.any { it.str("status") == "inProgress" }
    val joined = parts.joinToString(" · ")
    return if (running) "正在$joined…" else "已$joined"
}

@Composable
private fun ActivityRows(room: Room, turn: String, entries: List<Obj>, expand: Boolean) {
    var open by remember(expand) { mutableStateOf(expand) }
    var target by remember { mutableStateOf<Obj?>(null) }
    val changes = entries.any { it.flag("changes") } && room.feature("canReadChanges")
    if (!open && entries.size > 1) {
        Row(
            Modifier.fillMaxWidth().clickable { open = true }.padding(vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(RI.Terminal, paint.muted, 16)
            Label(summarizeActivities(entries) + if (changes) " · 有文件改动" else "", 13, paint.sub)
            Glyph(RI.ExpandMore, paint.muted, 15)
        }
    } else {
        if (entries.size > 1) Pill("收起工具调用", icon = RI.ExpandLess) { open = false }
        entries.forEach { item ->
            val diff = changes && item.flag("changes")
            Row(
                Modifier.fillMaxWidth()
                    .then(if (diff) Modifier.clickable { target = item } else Modifier),
                horizontalArrangement = Arrangement.spacedBy(7.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val tint = if (diff) paint.blue else paint.muted
                Glyph(if (diff) RI.Difference else RI.Terminal, tint, 16)
                Label(item.str("text"), 13, tint, modifier = Modifier.weight(1f), lines = 2)
                if (diff) Glyph(RI.ChevronRight, tint, 17)
            }
        }
    }
    target?.let { item -> ChangeDetail(room, turn, item.id) { target = null } }
}

@Composable
private fun Bubble(room: Room, turn: Turn, item: Obj) {
    val ctx = LocalContext.current
    val prefs = room.s.prefs
    val user = item.str("role") == "user"
    val text = item.str("text")
    val font = prefs.bodySize()
    val background =
        when {
            !user -> paint.soft
            prefs.text("bubble") == "靛蓝" -> paint.brand
            prefs.text("bubble") == "浅灰" -> paint.line
            paint.dark -> Color(0xff153b32)
            else -> Color(0xffddefe4)
        }
    val ink = if (user && prefs.text("bubble") == "靛蓝") Color.White else paint.ink
    val haptic = LocalHapticFeedback.current
    var menu by remember { mutableStateOf(false) }
    var fork by remember(turn.id) { mutableStateOf(false) }
    var sheet by remember { mutableStateOf("") }
    var website by remember { mutableStateOf("") }
    fun openLink(raw: String) {
        if (raw.startsWith("https://") || raw.startsWith("http://")) {
            website = raw
            return
        }
        val path = documentPath(raw)
        if (path == null) {
            room.s.notify("不支持此链接。")
            return
        }
        if (!room.feature("canReadDocuments") && !room.feature("canReadWorkspace")) {
            room.s.notify(Fault.DENIED.note)
            return
        }
        room.target = Document(path, turn.id, item.id, line = documentLine(raw))
    }
    BoxWithConstraints(
        Modifier.fillMaxWidth(),
        contentAlignment = if (user) Alignment.CenterEnd else Alignment.CenterStart,
    ) {
        Column(
            Modifier.widthIn(max = maxWidth * if (user) .89f else .965f)
                .clip(RoundedCornerShape(18.dp))
                .background(background)
                .pointerInput(item.id) {
                    detectTapGestures(
                        onLongPress = {
                            if (prefs.bool("haptic", true))
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            menu = true
                        }
                    )
                }
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (item.str("role") == "plan") Label("计划", 13, paint.accent, true)
            if (text.isNotBlank()) {
                if (user) Label(text, font, ink)
                else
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
                            } else Pill(alt.ifBlank { "查看图片" }, icon = RI.Image) { openLink(raw) }
                        },
                        selectCode = false,
                        link = ::openLink,
                    )
            }
            val photos = item["images"].rows()
            photos.forEachIndexed { index, source ->
                val image = Document("", turn.id, item.id, source)
                Pill(
                    if (photos.size == 1) "查看图片" else "图片 ${index + 1}",
                    icon = RI.Image,
                    color = if (ink == Color.White) Color.White else paint.accent,
                ) {
                    room.target = image
                }
            }
        }
        DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
            if (text.isNotBlank()) {
                MenuEntry("选择文本", RI.TextFields) {
                    menu = false
                    sheet = "选取"
                }
                MenuEntry("复制全文", RI.ContentCopy) {
                    menu = false
                    ctx.copyText(if (user) text else plainText(text))
                }
                if (!user)
                    MenuEntry("复制 Markdown", RI.Code) {
                        menu = false
                        ctx.copyText(text)
                    }
                if (!turn.live && item.str("role") == "assistant") {
                    MenuEntry("查看与分享文档", RI.Description) {
                        menu = false
                        sheet = "文档"
                    }
                    MenuEntry("分享长图", RI.AddPhotoAlternate) {
                        menu = false
                        sheet = "长图"
                    }
                }
                if (
                    !user &&
                        item.str("role") == "assistant" &&
                        turn.status == "completed" &&
                        room.full &&
                        room.feature("canFork") &&
                        room.ready
                )
                    MenuEntry("分叉会话", Icons.AutoMirrored.Rounded.CallSplit) {
                        menu = false
                        fork = true
                    }
                MenuEntry("引用", RI.FormatQuote) {
                    menu = false
                    room.quote(if (user) text else plainText(text))
                }
                if (user)
                    MenuEntry("再次编辑", RI.Edit) {
                        menu = false
                        room.draft =
                            listOf(room.draft, text).filter { it.isNotEmpty() }.joinToString("\n")
                    }
                MenuEntry("分享", RI.IosShare) {
                    menu = false
                    ctx.shareText(text)
                }
            }
        }
    }
    if (fork) ForkConfirm(room, turn.id) { fork = false }
    when (sheet) {
        "选取" -> SelectWords(room, text, user) { sheet = "" }
        "文档" -> ReplyDocument(room, turn.id, item) { sheet = "" }
        "长图" -> ReplyCard(room, turn.id, item) { sheet = "" }
    }
    if (website.isNotBlank())
        Confirm("在浏览器中打开链接？", website, "打开", { website = "" }) {
            ctx.openSite(website)
            website = ""
        }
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
                fields(
                    "id" to it.id,
                    "prompt" to it.prompt,
                    "reply" to it.reply,
                    "startedAt" to it.startedAt,
                )
            }
    val filtered =
        entries.withIndex().filter {
            it.value.str("prompt").contains(text, true) ||
                it.value.str("reply").contains(text, true)
        }
    LaunchedEffect(more, text) {
        if (filtered.isNotEmpty())
            state.scrollToItem(if (text.isBlank()) (position - 2).coerceAtLeast(0) else 0)
    }
    Sheet("对话大纲与步骤导航", close) {
        Input(
            text,
            { text = it },
            "搜索问题和回复",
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
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Row {
                            Label("第 ${i+1} 轮", 12, paint.accent, true)
                            Label(
                                "   " + clock(row.int("startedAt")),
                                11,
                                paint.sub,
                                modifier = Modifier.weight(1f),
                            )
                            if (selected) Label("当前位置", 11, paint.accent)
                        }
                        Label(row.str("prompt").ifBlank { "查看本轮" }, 15, bold = true, lines = 2)
                        if (row.str("reply").isNotBlank())
                            Label(row.str("reply"), 13, paint.sub, lines = 2)
                    }
                }
            }
            if (filtered.isEmpty()) item { EmptyView("未找到匹配的轮次") }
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
                Text("↑  跳到开头")
            }
            Label((if (partial) "最近 " else "") + "${entries.size} 轮", 13, paint.sub)
            TextButton(onClick = end) { Text("↓  跳到最新") }
        }
    }
}
