package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Article
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.*
import java.text.BreakIterator
import java.util.Locale

@Composable
fun QuoteStrip(room: Room) {
    var preview by remember { mutableStateOf<String?>(null) }
    LazyRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        itemsIndexed(room.quotes) { index, quote ->
            Row(
                Modifier.fillParentMaxWidth(if (room.quotes.size > 1) .78f else 1f)
                    .clip(RoundedCornerShape(11.dp))
                    .background(paint.soft)
                    .clickable { preview = quote }
                    .padding(horizontal = 10.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Glyph(RI.FormatQuote, size = 17)
                Label(
                    quote,
                    13,
                    paint.sub,
                    modifier = Modifier.weight(1f).padding(horizontal = 7.dp),
                    lines = 2,
                )
                Glyph(
                    RI.Cancel,
                    paint.muted,
                    desc = "移除第 ${index+1} 段引用",
                    modifier =
                        Modifier.clickable { room.quotes = room.quotes - quote }.padding(3.dp),
                )
            }
        }
    }
    preview?.let { value ->
        Sheet("引用回复", { preview = null }) {
            ScrollBody { SelectionContainer { Label(value, room.s.prefs.bodySize()) } }
        }
    }
}

@Composable
fun ExpandedComposer(room: Room, mode: String, expected: String) {
    val ctx = LocalContext.current
    val focus = LocalFocusManager.current
    val requester = remember { FocusRequester() }
    val size =
        remember(room.draft, room.quotes) {
            composeMessage(room.draft, room.quotes).toByteArray().size
        }
    val font = room.s.prefs.bodySize()
    val busy = room.s.busy
    val live = room.timeline.live
    var queue by remember(expected, live) { mutableStateOf(mode == "enqueue") }
    val canQueue = live && room.queue.isNotEmpty() && room.photos.isEmpty()
    val action =
        when {
            !live -> "start"
            queue && canQueue -> "enqueue"
            else -> "steer"
        }
    Sheet("长文本编辑", { room.expanded = false }, immersive = true) {
        val short = shortWindow()
        Column(
            Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 7.dp),
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            LaunchedEffect(Unit) {
                withFrameNanos {}
                requester.requestFocus()
            }
            PermissionNotice(room)
            if (!short && room.quotes.isNotEmpty()) QuoteStrip(room)
            val meta =
                listOfNotNull(
                    room.inputModel?.label,
                    room.photos.size.takeIf { it > 0 }?.let { "$it 张图片" },
                    room.skills.size.takeIf { it > 0 }?.let { "$it 项技能" },
                )
            if (!short && meta.isNotEmpty())
                Label(
                    meta.joinToString(" · "),
                    13,
                    paint.sub,
                    modifier = Modifier.padding(start = 7.dp),
                    lines = 1,
                )
            Row(
                Modifier.weight(1f).fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                BasicTextField(
                    room.input,
                    { room.input = it },
                    Modifier.weight(1f)
                        .fillMaxHeight()
                        .clip(RoundedCornerShape(20.dp))
                        .background(paint.card)
                        .padding(if (short) 10.dp else 16.dp)
                        .focusRequester(requester),
                    textStyle =
                        TextStyle(
                            color = paint.ink,
                            fontSize = font.sp,
                            lineHeight = (font * 1.52f).sp,
                        ),
                    cursorBrush = SolidColor(paint.accent),
                    readOnly = busy,
                    decorationBox = { field ->
                        Box(Modifier.fillMaxSize()) {
                            if (room.draft.isEmpty()) Label("给 Codex 发消息…", font, paint.muted)
                            field()
                        }
                    },
                )
                if (short)
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        IconButton({ focus.clearFocus() }) { Glyph(RI.KeyboardHide, desc = "收起键盘") }
                        key(expected, action) {
                            IconButton(
                                {
                                    focus.clearFocus()
                                    room.submit(action, expected)
                                },
                                enabled = room.canSend && size <= 64000,
                            ) {
                                Glyph(
                                    RI.ArrowUpward,
                                    if (room.canSend && size <= 64000) paint.accent
                                    else paint.muted,
                                    desc =
                                        if (action == "enqueue") "排队" else if (live) "追加" else "发送",
                                )
                            }
                        }
                    }
            }
            if (!short && canQueue)
                Segment(listOf("追加到本轮", "排队等待"), if (queue) "排队等待" else "追加到本轮") {
                    queue = it == "排队等待"
                }
            if (size > 64000) Label("消息和引用合计超过 64,000 字节，请缩短后发送。", 13, paint.red)
            if (!short)
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Label(
                        "${room.draft.codePointCount(0,room.draft.length)} 字",
                        13,
                        paint.sub,
                        modifier = Modifier.weight(1f),
                    )
                    if (room.draft.isNotBlank())
                        IconButton({ ctx.copyText(room.draft) }) {
                            Glyph(RI.ContentCopy, desc = "复制草稿")
                        }
                    IconButton({ focus.clearFocus() }) { Glyph(RI.KeyboardHide, desc = "收起键盘") }
                    key(expected, action) {
                        Solid(
                            when (action) {
                                "steer" -> "追加"
                                "enqueue" -> "排队"
                                else -> "发送"
                            },
                            icon = RI.ArrowUpward,
                            enabled = room.canSend && size <= 64000,
                        ) {
                            focus.clearFocus()
                            room.submit(action, expected)
                        }
                    }
                }
        }
    }
}

// Word ranges refer to the original UTF-16 offsets. Joining a contiguous
// selection preserves original spaces, punctuation and paragraph boundaries.
internal fun wordRanges(text: String): List<IntRange> {
    if (text.length > 12000) return emptyList()
    val words = BreakIterator.getWordInstance(Locale.CHINESE)
    words.setText(text)
    val out = mutableListOf<IntRange>()
    var start = words.first()
    var end = words.next()
    while (end != BreakIterator.DONE) {
        if (text.substring(start, end).isNotBlank()) out += start until end
        if (out.size > 600) return emptyList()
        start = end
        end = words.next()
    }
    return out
}

internal fun joinedWords(text: String, words: List<IntRange>, selected: Set<Int>) = buildString {
    var last = -1
    for (i in words.indices) {
        if (i !in selected) continue
        val segment = words[i]
        if (last >= 0) {
            if (i == last + 1) append(text, words[last].last + 1, segment.first) else append(' ')
        }
        append(text, segment.first, segment.last + 1)
        last = i
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SelectWords(room: Room, source: String, user: Boolean, close: () -> Unit) {
    val ctx = LocalContext.current
    val original = remember { source }
    var raw by remember { mutableStateOf(false) }
    val content = remember(raw) { if (user || raw) original else plainText(original) }
    val words = remember(content) { wordRanges(content) }
    var mode by remember(content) { mutableStateOf("文本") }
    var value by remember(content) { mutableStateOf(TextFieldValue(content)) }
    var selected by remember(content) { mutableStateOf(emptySet<Int>()) }
    val pieces = mode == "分词"
    val selection =
        if (pieces) joinedWords(content, words, selected)
        else value.text.substring(value.selection.min, value.selection.max)
    val result = if (!pieces && selection.isEmpty()) content else selection
    val font = room.s.prefs.bodySize()
    Sheet(
        "选择文本",
        close,
        trailing = {
            if (!user)
                IconButton({ raw = !raw }) {
                    Glyph(
                        if (raw) Icons.AutoMirrored.Rounded.Article else RI.Code,
                        desc = if (raw) "切换纯文本" else "切换 Markdown",
                    )
                }
        },
    ) {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 14.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            if (words.isNotEmpty()) Segment(listOf("文本", "分词"), mode) { mode = it }
            Box(
                Modifier.weight(1f)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .background(paint.card)
            ) {
                if (pieces)
                    FlowRow(
                        Modifier.fillMaxWidth()
                            .verticalScroll(rememberScrollState())
                            .padding(12.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(7.dp),
                    ) {
                        words.forEachIndexed { i, r ->
                            val active = i in selected
                            Label(
                                content.substring(r),
                                15,
                                if (active) Color.White else paint.ink,
                                modifier =
                                    Modifier.clip(RoundedCornerShape(8.dp))
                                        .background(if (active) paint.brand else paint.soft)
                                        .clickable {
                                            selected = if (active) selected - i else selected + i
                                        }
                                        .padding(horizontal = 7.dp, vertical = 7.dp),
                            )
                        }
                    }
                else
                    BasicTextField(
                        value,
                        { next -> if (next.text == content) value = next },
                        Modifier.fillMaxSize().padding(14.dp),
                        readOnly = true,
                        textStyle =
                            TextStyle(
                                fontSize = font.sp,
                                color = paint.ink,
                                lineHeight = (font * 1.6f).sp,
                            ),
                    )
            }
            if (pieces && selection.isNotBlank())
                Label(
                    selection,
                    13,
                    paint.sub,
                    lines = 3,
                    modifier = Modifier.padding(horizontal = 9.dp),
                )
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Label(
                    if (selection.isBlank()) {
                        if (pieces) "点选词语" else "长按并拖动手柄选取文本"
                    } else "已选 ${selection.codePointCount(0,selection.length)} 字",
                    13,
                    paint.sub,
                    modifier = Modifier.weight(1f),
                )
                val clear = selection.isNotBlank()
                TextButton({
                    if (pieces) selected = if (clear) emptySet() else words.indices.toSet()
                    else
                        value =
                            value.copy(
                                selection =
                                    if (clear) TextRange.Zero else TextRange(0, content.length)
                            )
                }) {
                    Text(if (clear) "取消选择" else "全选")
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Solid(
                    if (selection.isEmpty()) "复制全文" else "复制",
                    Modifier.weight(1f),
                    RI.ContentCopy,
                    result.isNotBlank(),
                    filled = false,
                ) {
                    ctx.copyText(result)
                }
                Solid(
                    if (selection.isEmpty()) "引用全文" else "引用",
                    Modifier.weight(1f),
                    RI.FormatQuote,
                    result.isNotBlank(),
                ) {
                    room.quote(result)
                    close()
                }
            }
        }
    }
}
