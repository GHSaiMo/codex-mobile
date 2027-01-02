package page.modex.app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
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
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import java.text.BreakIterator
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.math.roundToInt
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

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

internal interface DraftCipher {
    fun encrypt(plaintext: ByteArray): ByteArray
    fun decrypt(ciphertext: ByteArray): ByteArray
}

private class AndroidKeyStoreDraftCipher(private val alias: String) : DraftCipher {
    private fun key(create: Boolean): SecretKey? {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        if (!create) return null
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                )
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return generator.generateKey()
    }

    override fun encrypt(plaintext: ByteArray): ByteArray {
        val k = key(create = true) ?: error("Unable to create draft keystore key")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, k)
        return cipher.iv + cipher.doFinal(plaintext)
    }

    override fun decrypt(ciphertext: ByteArray): ByteArray {
        if (ciphertext.size < 28) error("Draft payload truncated")
        val k = key(create = false) ?: error("Missing draft keystore key")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, k, GCMParameterSpec(128, ciphertext, 0, 12))
        return cipher.doFinal(ciphertext, 12, ciphertext.size - 12)
    }
}

internal class EncryptedDraftFileStore(
    private val file: File,
    private val cipher: DraftCipher,
    private val maxStored: Int = 60,
) {
    private data class Entry(
        val deviceId: String,
        val threadId: String,
        val text: String,
        val confirm: Boolean,
    )

    private var loaded = false
    private val entries = mutableListOf<Entry>()

    private fun ensureLoadedLocked() {
        if (loaded) return
        loaded = true
        entries.clear()
        if (!file.isFile) return
        val parsed =
            runCatching {
                    val raw = file.readBytes()
                    val plain = cipher.decrypt(raw).decodeToString()
                    val root = Json.parseToJsonElement(plain).jsonObject
                    val arr = root["entries"] as? JsonArray ?: return@runCatching emptyList()
                    arr.mapNotNull { elem ->
                        val obj = elem as? JsonObject ?: return@mapNotNull null
                        val d = obj["d"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
                        val t = obj["t"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
                        val text = obj["text"]?.jsonPrimitive?.contentOrNull.orEmpty()
                        val confirm = obj["confirm"]?.jsonPrimitive?.booleanOrNull ?: false
                        if (d.isEmpty() || t.isEmpty() || text.trim().isEmpty()) null
                        else Entry(d, t, text, confirm)
                    }
                }
                .getOrNull()
        if (parsed == null) {
            // Corrupted file or invalidated Keystore key: fail gracefully without crashing.
            runCatching { file.delete() }
            return
        }
        entries.addAll(parsed.takeLast(maxStored))
    }

    private fun persistLocked() {
        if (entries.isEmpty()) {
            runCatching { file.delete() }
            return
        }
        val payload =
            JsonObject(
                    mapOf(
                        "v" to JsonPrimitive(2),
                        "entries" to
                            JsonArray(
                                entries.map { e ->
                                    JsonObject(
                                        mapOf(
                                            "d" to JsonPrimitive(e.deviceId),
                                            "t" to JsonPrimitive(e.threadId),
                                            "text" to JsonPrimitive(e.text),
                                            "confirm" to JsonPrimitive(e.confirm),
                                        )
                                    )
                                }
                            ),
                    )
                )
                .toString()
                .encodeToByteArray()
        runCatching {
            val encrypted = cipher.encrypt(payload)
            file.parentFile?.mkdirs()
            val tmp = File(file.parentFile, "${file.name}.tmp")
            FileOutputStream(tmp).use { out ->
                out.write(encrypted)
                out.flush()
                runCatching { out.fd.sync() }
            }
            try {
                Files.move(
                    tmp.toPath(),
                    file.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: Exception) {
                try {
                    Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
                } catch (_: Exception) {
                    if (!tmp.renameTo(file)) {
                        tmp.copyTo(file, overwrite = true)
                        runCatching { tmp.delete() }
                    }
                }
            }
        }
    }

    @Synchronized
    fun load(deviceId: String, threadId: String): String {
        if (deviceId.isBlank() || threadId.isBlank()) return ""
        ensureLoadedLocked()
        return entries.lastOrNull { it.deviceId == deviceId && it.threadId == threadId }?.text.orEmpty()
    }

    @Synchronized
    fun needsConfirmation(deviceId: String, threadId: String): Boolean {
        if (deviceId.isBlank() || threadId.isBlank()) return false
        ensureLoadedLocked()
        return entries.lastOrNull { it.deviceId == deviceId && it.threadId == threadId }?.confirm == true
    }

    @Synchronized
    fun save(deviceId: String, threadId: String, text: String, confirm: Boolean = false) {
        if (deviceId.isBlank() || threadId.isBlank()) return
        ensureLoadedLocked()
        val removed = entries.removeAll { it.deviceId == deviceId && it.threadId == threadId }
        if (text.trim().isEmpty()) {
            if (removed) persistLocked()
            return
        }
        entries.add(Entry(deviceId, threadId, text, confirm))
        while (entries.size > maxStored) {
            entries.removeAt(0)
        }
        persistLocked()
    }

    @Synchronized
    fun clear(deviceId: String, threadId: String) {
        save(deviceId, threadId, "")
    }

    @Synchronized
    fun clearDevice(deviceId: String) {
        if (deviceId.isBlank()) return
        ensureLoadedLocked()
        if (entries.removeAll { it.deviceId == deviceId }) {
            persistLocked()
        }
    }

    @Synchronized
    fun clearAll() {
        loaded = true
        entries.clear()
        runCatching { file.delete() }
    }
}

/**
 * Encrypted disk-backed unsent draft persistence under `noBackupFilesDir/drafts.v1` using
 * Android Keystore AES-256-GCM, bounded to 60 LRU entries and purgeable per device on unpair/revoke.
 */
object ModexDraftStore {
    private const val LEGACY_PREF_NAME = "modex_drafts_v1"
    private const val STORE_FILE_NAME = "drafts.v1"
    private const val KEY_PREFIX = "d_"
    private const val MAX_STORED = 60

    private val lock = Any()
    @Volatile private var storeRef: EncryptedDraftFileStore? = null
    @Volatile private var storePath: String? = null
    private val legacyPurged = AtomicBoolean(false)

    internal fun storageKey(deviceId: String, threadId: String): String =
        KEY_PREFIX + ModexCache.stableHash("$deviceId|$threadId")

    private fun storeFor(context: Context): EncryptedDraftFileStore {
        val appCtx = context.applicationContext ?: context
        val targetFile = File(appCtx.noBackupFilesDir, STORE_FILE_NAME)
        val path = targetFile.absolutePath
        storeRef?.let { existing ->
            if (storePath == path) return existing
        }
        return synchronized(lock) {
            val current = storeRef
            if (current != null && storePath == path) {
                current
            } else {
                val created =
                    EncryptedDraftFileStore(
                        file = targetFile,
                        cipher = AndroidKeyStoreDraftCipher("${appCtx.packageName}.drafts.v1"),
                        maxStored = MAX_STORED,
                    )
                storeRef = created
                storePath = path
                created
            }
        }
    }

    private fun migrateAndPurgeLegacyPrefsOnce(
        context: Context,
        targetDeviceId: String? = null,
        targetThreadId: String? = null,
    ) {
        if (!legacyPurged.compareAndSet(false, true)) return
        val appCtx = context.applicationContext ?: context
        runCatching {
            val prefs = appCtx.getSharedPreferences(LEGACY_PREF_NAME, Context.MODE_PRIVATE)
            if (
                !targetDeviceId.isNullOrBlank() &&
                    !targetThreadId.isNullOrBlank()
            ) {
                val legacyKey = storageKey(targetDeviceId, targetThreadId)
                val legacyText = prefs.getString(legacyKey, "").orEmpty()
                val legacyConfirm = prefs.getBoolean("$legacyKey.confirm", false)
                if (legacyText.trim().isNotEmpty()) {
                    storeFor(appCtx).save(targetDeviceId, targetThreadId, legacyText, legacyConfirm)
                }
            }
            if (prefs.all.isNotEmpty()) {
                prefs.edit(commit = true) { clear() }
            }
            runCatching { appCtx.deleteSharedPreferences(LEGACY_PREF_NAME) }
        }
    }

    fun load(context: Context, deviceId: String, threadId: String): String {
        if (deviceId.isBlank() || threadId.isBlank()) return ""
        migrateAndPurgeLegacyPrefsOnce(context, deviceId, threadId)
        return storeFor(context).load(deviceId, threadId)
    }

    fun needsConfirmation(context: Context, deviceId: String, threadId: String): Boolean {
        if (deviceId.isBlank() || threadId.isBlank()) return false
        migrateAndPurgeLegacyPrefsOnce(context, deviceId, threadId)
        return storeFor(context).needsConfirmation(deviceId, threadId)
    }

    fun save(context: Context, deviceId: String, threadId: String, text: String, confirm: Boolean = false) {
        if (deviceId.isBlank() || threadId.isBlank()) return
        migrateAndPurgeLegacyPrefsOnce(context)
        storeFor(context).save(deviceId, threadId, text, confirm)
    }

    fun clear(context: Context, deviceId: String, threadId: String) {
        if (deviceId.isBlank() || threadId.isBlank()) return
        migrateAndPurgeLegacyPrefsOnce(context)
        storeFor(context).clear(deviceId, threadId)
    }

    fun clearDevice(context: Context, deviceId: String) {
        if (deviceId.isBlank()) return
        migrateAndPurgeLegacyPrefsOnce(context)
        storeFor(context).clearDevice(deviceId)
    }

    fun clearAll(context: Context) {
        migrateAndPurgeLegacyPrefsOnce(context)
        storeFor(context).clearAll()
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
