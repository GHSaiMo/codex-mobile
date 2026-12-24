package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ViewSidebar
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.*
import kotlin.math.roundToInt
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

@Composable
fun ChatPage(s: Session, row: Obj) {
    val room = s.room ?: return
    val t = room.timeline
    val foreground = s.mobile.foreground
    LaunchedEffect(foreground) { if (foreground) room.watch() }
    LaunchedEffect(t.online, t.queueVersion, s.revision) { if (t.online) room.reload("queue") }
    LaunchedEffect(t.online, t.detailsVersion, s.revision) { if (t.online) room.reload("details") }
    LaunchedEffect(t.online, t.cursor) { room.indexEarlier() }
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val count = t.turns.size
    val dragged by list.interactionSource.collectIsDraggedAsState()
    var navigation by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
    val activeIndex by remember {
        derivedStateOf {
            val history = room.timeline.turns
            val before = room.earlier?.size ?: 0
            val pin = room.pinnedTurn?.let { id -> history.indexOfFirst { it.id == id } } ?: -1
            val first =
                list.layoutInfo.visibleItemsInfo.firstOrNull {
                    it.key.toString().startsWith("turn/") && it.offset + it.size > 0
                }
            before +
                when {
                    room.follow -> history.lastIndex.coerceAtLeast(0)
                    pin >= 0 -> pin
                    else -> ((first?.index ?: 1) - 1).coerceAtLeast(0)
                }
        }
    }
    fun bottom() {
        navigation?.cancel()
        room.pinnedTurn = null
        room.follow = true
        scope.launch { list.scrollToItem(room.timeline.turns.size + 1) }
    }
    fun navigate(id: String) {
        if (id == room.timeline.current) {
            bottom()
            return
        }
        navigation?.cancel()
        room.follow = false
        room.pinnedTurn = id
        navigation =
            scope.launch {
                val visited = mutableSetOf<String>()
                while (
                    room.timeline.turns.none { it.id == id } &&
                        room.timeline.cursor.isNotBlank() &&
                        room.timeline.online &&
                        visited.size < 32 &&
                        visited.add(room.timeline.cursor)
                ) room.older()
                val index = room.timeline.turns.indexOfFirst { it.id == id }
                if (index >= 0) {
                    withFrameNanos {}
                    list.scrollToItem(index + 1)
                } else {
                    room.pinnedTurn = null
                    s.notify("未能找到该轮次，请重新加载。")
                }
            }
    }
    LaunchedEffect(list) {
        snapshotFlow { Triple(list.isScrollInProgress, dragged, list.canScrollForward) }
            .collect { (moving, down, more) ->
                if (down) {
                    navigation?.cancel()
                    room.pinnedTurn = null
                    room.follow = false
                } else if (!moving && !more && room.pinnedTurn == null) room.follow = true
            }
    }
    LaunchedEffect(room.follow) {
        if (!room.follow) return@LaunchedEffect
        snapshotFlow {
                Triple(
                    room.timeline.turns.lastOrNull(),
                    list.layoutInfo.viewportEndOffset,
                    list.canScrollForward,
                )
            }
            .collectLatest {
                withFrameNanos {}
                if (room.follow && !dragged && room.timeline.turns.isNotEmpty())
                    list.scrollToItem(room.timeline.turns.size + 1)
            }
    }
    val focus = LocalFocusManager.current
    Column(Modifier.fillMaxSize()) {
        if (!compactEditing()) ChatHeader(room, activeIndex)
        room.error?.let {
            Label(
                it,
                13,
                paint.orange,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                center = true,
            )
        }
        Box(Modifier.fillMaxWidth().weight(1f)) {
            LazyColumn(
                Modifier.fillMaxSize(),
                state = list,
                contentPadding = PaddingValues(top = 4.dp, bottom = 9.dp),
                verticalArrangement = Arrangement.spacedBy(9.dp),
            ) {
                item("earlier") {
                    if (t.cursor.isNotEmpty())
                        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                            if (room.paging) Busy()
                            else
                                TextButton(
                                    onClick = {
                                        room.follow = false
                                        scope.launch { room.older() }
                                    }
                                ) {
                                    Text("加载更早的消息")
                                }
                        }
                }
                items(t.turns, key = { "turn/" + it.id }) { turn -> TurnContent(room, turn) }
                item("end") {
                    if (t.live)
                        Row(
                            Modifier.padding(horizontal = 17.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(9.dp),
                        ) {
                            CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.6.dp)
                            Label(if (t.reviews.isEmpty()) "运行中" else "等待确认", 13, paint.sub)
                        }
                }
            }
            if (count == 0)
                Box(Modifier.fillMaxWidth().align(Alignment.Center)) {
                    when {
                        room.local ->
                            EmptyView(
                                s.snapshot.projectName(row.str("project")),
                                "发送首条消息后在电脑创建会话。",
                                RI.AddComment,
                            )
                        !t.online -> Busy()
                        else -> EmptyView("暂无消息")
                    }
                }
            if (s.prefs.bool("rail", true) && room.total > 1) {
                Rail(room.total, activeIndex, Modifier.align(Alignment.CenterEnd)) { index ->
                    room.turnAt(index)?.let { navigate(it) }
                }
            }
            if (!room.follow && list.canScrollForward)
                Box(Modifier.align(Alignment.BottomEnd).padding(18.dp)) {
                    RoundButton(RI.KeyboardDoubleArrowDown, "跳到最新", paint.blue, 39) { bottom() }
                }
        }
        if (t.reviews.isNotEmpty()) ReviewArea(room)
        else if (t.online && room.queue["items"].rows().isNotEmpty()) QueueStrip(room)
        DividerLine()
        ComposeBar(room)
    }
    fun close() {
        room.page = ""
    }
    LaunchedEffect(room.page) { if (room.page.isNotEmpty()) focus.clearFocus() }
    when (room.page) {
        "大纲" ->
            OutlineSheet(
                room,
                activeIndex,
                ::close,
                { id ->
                    close()
                    navigate(id)
                },
                {
                    close()
                    bottom()
                },
            )
        "上下文" -> ContextSheet(room, ::close)
        "模型" ->
            ModelsSheet(s, "选择模型与推理强度", room.selected, ::close) {
                room.choose(it)
                close()
            }
        "工具" -> LibrarySheet(s, row, ::close)
        "技能" -> SkillsPicker(room, ::close)
        "详情" -> DetailsSheet(room, ::close)
        "工作区" -> Workspace(room, ::close)
        "改动" -> Changes(room, ::close)
        "目标" -> GoalSheet(room, ::close)
        "排队" -> QueueSheet(room, ::close)
        "任务" -> Terminals(s, row, ::close)
        "定时" -> Sheet("定时任务", ::close) { ScrollBody { Schedules(s, row, "") } }
        "配额" -> QuotaSheet(s, ::close)
    }
    room.target?.let { target -> DocumentSheet(room, target) { room.target = null } }
}

@Composable
private fun ChatHeader(room: Room, index: Int) {
    val t = room.timeline
    val row = room.s.snapshot.chats.firstOrNull { it.id == room.id } ?: room.row
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RoundButton(RI.ChevronLeft, "返回会话", paint.ink) { room.s.leaveRoom() }
        Column(
            Modifier.weight(1f).padding(horizontal = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Label(row.title, 16, bold = true, lines = 1)
            Row(
                Modifier.padding(top = 3.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val count = room.total
                if (count > 0) {
                    val title =
                        if (!room.knownTotal) "最近 $count 轮"
                        else "第 ${(index + 1).coerceAtMost(count)}/$count 轮"
                    Row(
                        Modifier.clip(CircleShape)
                            .background(paint.accent.copy(.1f))
                            .clickable { room.page = "大纲" }
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Label(title, 11, paint.accent, true)
                        Glyph(RI.ExpandMore, size = 15)
                    }
                }
                val percent = t.usage.usagePercent()
                if (!room.local)
                    Row(
                        Modifier.clip(CircleShape)
                            .background(paint.green.copy(.10f))
                            .clickable { room.page = "上下文" }
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        val c =
                            if (!t.online) paint.orange
                            else if ((percent ?: 0) > 85) paint.orange else paint.green
                        if (percent != null)
                            CircularProgressIndicator(
                                { percent / 100f },
                                Modifier.size(12.dp),
                                color = c,
                                strokeWidth = 2.dp,
                                trackColor = c.copy(.2f),
                            )
                        else Box(Modifier.size(6.dp).clip(CircleShape).background(c))
                        Label(
                            if (!t.online) "连接中" else if (percent == null) "已连接" else "$percent%",
                            11,
                            c,
                            true,
                        )
                    }
                if (t.reviews.isNotEmpty()) Label("等待确认", 11, paint.orange)
                if (room.local)
                    Label(
                        room.s.snapshot.projectName(room.row.str("project")),
                        12,
                        paint.sub,
                        lines = 1,
                    )
            }
        }
        if (!room.local)
            RoundButton(Icons.AutoMirrored.Rounded.ViewSidebar, "会话详情", paint.blue) {
                room.page = "详情"
            }
        else Spacer(Modifier.width(43.dp))
    }
}

@Composable
private fun Rail(count: Int, current: Int, modifier: Modifier, jump: (Int) -> Unit) {
    var touching by remember { mutableStateOf(false) }
    var selected by remember { mutableIntStateOf(-1) }
    val latest by rememberUpdatedState(jump)
    val color = paint.accent
    val muted = paint.muted
    val ticks = count.coerceAtMost(40)
    val height = (ticks * 10).coerceIn(68, 392)
    Box(modifier.heightIn(max = height.dp).fillMaxHeight(.84f)) {
        Canvas(
            Modifier.width(21.dp).fillMaxHeight().pointerInput(count) {
                awaitEachGesture {
                    val first = awaitFirstDown()
                    first.consume()
                    touching = true
                    fun select(y: Float) {
                        val target = (y / size.height * count).toInt().coerceIn(0, count - 1)
                        if (selected != target) selected = target
                    }
                    select(first.position.y)
                    try {
                        do {
                            val change =
                                awaitPointerEvent().changes.firstOrNull { it.id == first.id }
                                    ?: break
                            change.consume()
                            select(change.position.y)
                            if (!change.pressed) latest(selected)
                        } while (change.pressed)
                    } finally {
                        touching = false
                        selected = -1
                    }
                }
            }
        ) {
            val step = size.height / ticks
            repeat(ticks) { i ->
                val on = (if (selected >= 0) selected else current) * ticks / count == i
                val width = if (on) 12.dp.toPx() else if (touching) 9.dp.toPx() else 5.dp.toPx()
                drawRoundRect(
                    if (on) color else muted.copy(if (touching) .56f else .31f),
                    Offset(size.width - width - 2.dp.toPx(), step * (i + .5f)),
                    Size(width, if (on) 3.dp.toPx() else 1.6.dp.toPx()),
                    CornerRadius(3.dp.toPx()),
                )
            }
        }
        if (touching)
            Box(Modifier.align(Alignment.CenterEnd).offset(x = (-29).dp).requiredWidth(84.dp)) {
                Pill("第 ${selected + 1} 轮", true)
            }
    }
}

fun Obj.usagePercent(): Int? {
    val tokens = int("tokens") ?: return null
    val window = int("window")?.takeIf { it > 0 } ?: return null
    return (100.0 * tokens / window).roundToInt().coerceIn(0, 100)
}
