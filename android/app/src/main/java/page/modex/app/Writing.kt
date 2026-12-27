package page.modex.app

import android.content.Context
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.*
import androidx.core.content.edit
import java.text.BreakIterator
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Leading Markdown quote block extraction for user messages, matching Modex iOS `ComposerQuote.swift`.
 * Fixes trailing blank lines and splits leading `> ` quote paragraphs from the user body cleanly.
 */
data class ParsedUserPrompt(
    val quotes: List<String>,
    val body: String,
)

object QuotedText {
    fun extractLeadingQuotes(raw: String): ParsedUserPrompt {
        val normalized =
            raw.replace("\r\n", "\n").replace("\r", "\n").trim()
        if (!normalized.startsWith(">")) return ParsedUserPrompt(emptyList(), normalized)

        val paragraphs = normalized.split("\n\n")
        val extracted = mutableListOf<String>()
        var bodyStartIndex = 0
        for ((idx, para) in paragraphs.withIndex()) {
            val lines = para.split("\n")
            val allQuoted =
                lines.isNotEmpty() &&
                    lines.all { line ->
                        val t = line.trim()
                        t == ">" || t.startsWith("> ")
                    }
            if (allQuoted) {
                val cleaned =
                    lines
                        .joinToString("\n") { line ->
                            val t = line.trim()
                            when {
                                t.startsWith("> ") -> t.drop(2)
                                t == ">" -> ""
                                else -> t
                            }
                        }
                        .trim()
                if (cleaned.isNotEmpty()) extracted.add(cleaned)
                bodyStartIndex = idx + 1
            } else {
                break
            }
        }
        if (extracted.isEmpty()) return ParsedUserPrompt(emptyList(), normalized)
        val remaining = paragraphs.drop(bodyStartIndex).joinToString("\n\n").trim()
        return ParsedUserPrompt(extracted, remaining)
    }
}

/**
 * Disk-backed unsent draft persistence keyed by `SHA-256(deviceId|threadId)` (24-char hex),
 * bounded to 60 LRU entries so unsent drafts survive app restarts.
 */
object ModexDraftStore {
    private const val PREF_NAME = "modex_drafts_v1"
    private const val INDEX_KEY = "draft_lru_keys"
    private const val KEY_PREFIX = "d_"
    private const val MAX_STORED = 60

    internal fun storageKey(deviceId: String, threadId: String): String =
        KEY_PREFIX + ModexCache.stableHash("$deviceId|$threadId")

    fun load(context: Context, deviceId: String, threadId: String): String {
        if (deviceId.isBlank() || threadId.isBlank()) return ""
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        return prefs.getString(storageKey(deviceId, threadId), "").orEmpty()
    }

    fun needsConfirmation(context: Context, deviceId: String, threadId: String): Boolean =
        context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            .getBoolean(storageKey(deviceId, threadId) + ".confirm", false)

    fun save(context: Context, deviceId: String, threadId: String, text: String, confirm: Boolean = false) {
        if (deviceId.isBlank() || threadId.isBlank()) return
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        val key = storageKey(deviceId, threadId)
        val existingKeys =
            prefs.getString(INDEX_KEY, "")
                .orEmpty()
                .split('\u001e')
                .filter { it.isNotBlank() }
                .toMutableList()
        existingKeys.remove(key)
        if (text.trim().isEmpty()) {
            prefs.edit {
                remove(key)
                remove("$key.confirm")
                putString(INDEX_KEY, existingKeys.joinToString("\u001e"))
            }
            return
        }
        existingKeys.add(key)
        val evicted = mutableListOf<String>()
        while (existingKeys.size > MAX_STORED) {
            evicted.add(existingKeys.removeAt(0))
        }
        prefs.edit {
            evicted.forEach {
                remove(it)
                remove("$it.confirm")
            }
            if (confirm) putBoolean("$key.confirm", true) else remove("$key.confirm")
            putString(key, text)
            putString(INDEX_KEY, existingKeys.joinToString("\u001e"))
        }
    }

    fun clear(context: Context, deviceId: String, threadId: String) {
        save(context, deviceId, threadId, "")
    }
}

@Composable
fun UserBubbleQuotedTextCard(
    text: String,
    scale: Float,
    colors: UserBubbleColors,
) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(
                colors.foreground.copy(alpha = if (colors.isLightSurface) 0.08f else 0.14f)
            )
            .padding(horizontal = 9.dp, vertical = 7.dp)
            .height(IntrinsicSize.Min),
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Box(
            Modifier.width(2.5.dp)
                .fillMaxHeight()
                .clip(CircleShape)
                .background(colors.foreground.copy(alpha = 0.55f))
        )
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Glyph(
                    RI.FormatQuote,
                    colors.foreground.copy(alpha = 0.72f),
                    (12f * scale).roundToInt().coerceIn(11, 16),
                )
                Text(
                    "引用".loc,
                    color = colors.foreground.copy(alpha = 0.72f),
                    fontSize = (10.5f * scale).sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
            Text(
                text,
                color = colors.foreground.copy(alpha = 0.88f),
                fontSize = (13f * scale).sp,
                lineHeight = (18f * scale).sp,
                maxLines = 4,
            )
        }
    }
}

@Composable
fun QuoteStrip(room: Room) {
    var preview by remember { mutableStateOf<String?>(null) }
    val scale = LocalFontScale.current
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
                    desc = "移除第 %d 段引用".loc(index + 1),
                    modifier =
                        Modifier.clickable { room.quotes = room.quotes - quote }.padding(3.dp),
                )
            }
        }
    }
    preview?.let { value ->
        Sheet("引用回复".loc, { preview = null }) {
            ScrollBody {
                SelectionContainer {
                    Label(value, (16f * scale).roundToInt())
                }
            }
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
    val font = (16f * LocalFontScale.current).roundToInt()
    val busy = room.s.busy
    val live = room.timeline.live
    var queue by remember(expected, live) { mutableStateOf(mode == "enqueue") }
    val canQueue = live && room.queue.isNotEmpty()
    val action =
        when {
            !live -> "start"
            queue && canQueue -> "enqueue"
            else -> "steer"
        }
    Sheet("长文本编辑".loc, { room.expanded = false }, immersive = true) {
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
                    room.photos.size.takeIf { it > 0 }?.let { "%d 张图片".loc(it) },
                    room.files.size.takeIf { it > 0 }?.let { "%d 个附件".loc(it) },
                    room.skills.size.takeIf { it > 0 }?.let { "%d 项技能".loc(it) },
                )
            if (!short && meta.isNotEmpty())
                Label(
                    meta.joinToString(" · "),
                    13,
                    paint.sub,
                    modifier = Modifier.padding(start = 7.dp),
                    lines = 1,
                )
            if (!short && room.files.isNotEmpty()) {
                Row(
                    Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    room.files.forEach { file ->
                        key(file.id) {
                            DraftFileChip(
                                file = file,
                                onRemove = { room.removeFile(file.id) },
                                onRetry = { room.retryFile(file.id) },
                            )
                        }
                    }
                }
            }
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
                            if (room.draft.isEmpty()) Label("给 Codex 发消息…".loc, font, paint.muted)
                            field()
                        }
                    },
                )
                if (short)
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        IconButton({ focus.clearFocus() }) {
                            Glyph(RI.KeyboardHide, desc = "收起键盘".loc)
                        }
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
                                        when (action) {
                                            "enqueue" -> "排队".loc
                                            "steer" -> "追加".loc
                                            else -> "发送".loc
                                        },
                                )
                            }
                        }
                    }
            }
            if (!short && canQueue)
                Segment(
                    listOf("追加到本轮".loc, "排队等待".loc),
                    if (queue) "排队等待".loc else "追加到本轮".loc,
                ) {
                    queue = it == "排队等待".loc
                }
            if (size > 64000) Label("消息和引用合计超过 64,000 字节，请缩短后发送。".loc, 13, paint.red)
            if (!short)
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Label(
                        "%d 字".loc(room.draft.codePointCount(0, room.draft.length)),
                        13,
                        paint.sub,
                        modifier = Modifier.weight(1f),
                    )
                    if (room.draft.isNotBlank())
                        IconButton({ ctx.copyText(room.draft) }) {
                            Glyph(RI.ContentCopy, desc = "复制草稿".loc)
                        }
                    IconButton({ focus.clearFocus() }) {
                        Glyph(RI.KeyboardHide, desc = "收起键盘".loc)
                    }
                    key(expected, action) {
                        Solid(
                            when (action) {
                                "steer" -> "追加".loc
                                "enqueue" -> "排队".loc
                                else -> "发送".loc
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
    val font = (16f * LocalFontScale.current).roundToInt()
    Sheet(
        "选择文本".loc,
        close,
        trailing = {
            if (!user)
                IconButton({ raw = !raw }) {
                    Glyph(
                        if (raw) Icons.AutoMirrored.Rounded.Article else RI.Code,
                        desc = if (raw) "切换纯文本".loc else "切换 Markdown".loc,
                    )
                }
        },
    ) {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 14.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            if (words.isNotEmpty())
                Segment(
                    listOf("文本".loc, "分词".loc),
                    if (pieces) "分词".loc else "文本".loc,
                ) {
                    mode = if (it == "分词".loc) "分词" else "文本"
                }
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
                        if (pieces) "点选词语".loc else "长按并拖动手柄选取文本".loc
                    } else "已选 %d 字".loc(selection.codePointCount(0, selection.length)),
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
                    Text(if (clear) "取消选择".loc else "全选".loc)
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Solid(
                    if (selection.isEmpty()) "复制全文".loc else "复制".loc,
                    Modifier.weight(1f),
                    RI.ContentCopy,
                    result.isNotBlank(),
                    filled = false,
                ) {
                    ctx.copyText(result)
                }
                if (!room.archived)
                    Solid(
                        if (selection.isEmpty()) "引用全文".loc else "引用".loc,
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
