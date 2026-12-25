package page.modex.app

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.Base64
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Article
import androidx.compose.material.icons.automirrored.rounded.InsertDriveFile
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import androidx.core.graphics.createBitmap
import java.io.File
import java.net.URLDecoder
import java.nio.ByteBuffer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

private val drive = Regex("^/?[A-Za-z]:[/\\\\]")
private val markdownExt = setOf("md", "mdx", "markdown", "rmd")
private val textExt = markdownExt + setOf("rst", "txt", "csv", "tsv", "htm", "html")
private val binaryTypes =
    mapOf(
        "jpg" to "image/jpeg",
        "jpeg" to "image/jpeg",
        "png" to "image/png",
        "gif" to "image/gif",
        "webp" to "image/webp",
        "pdf" to "application/pdf",
        "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    )

// Only a reference, never a local Android file. Every read is resolved by the
// gateway against the exact conversation and reply (or a scoped workspace hit).
fun documentPath(raw: String): String? {
    val ref = raw.substringBefore('#')
    if (ref.length !in 1..4096 || '?' in ref) return null
    val path =
        when {
            ref.startsWith("file:", true) || ref.startsWith("sandbox:", true) -> {
                val p = ref.substringAfter(':')
                if (p.startsWith("//") && !p.startsWith("///")) return null
                if (p.startsWith("///")) p.drop(2) else p
            }
            else -> ref
        }
    var decoded =
        try {
            URLDecoder.decode(path.replace("+", "%2B"), "UTF-8")
        } catch (_: IllegalArgumentException) {
            return null
        }
    decoded = decoded.removePrefix("./")
    val windows = drive.containsMatchIn(decoded)
    if (windows) decoded = decoded.removePrefix("/").replace('\\', '/')
    val name = decoded.substringAfterLast('/')
    val segments = decoded.split('/')
    val blockedDot =
        segments.withIndex().any { (idx, part) ->
            part.startsWith('.') &&
                (idx == segments.lastIndex ||
                    part.lowercase() !in setOf(".codex", ".gemini", ".claude"))
        }
    return decoded.takeIf {
        it.toByteArray().size in 1..1024 &&
            it.none { c -> c.isISOControl() || c == '\ufffd' } &&
            '\\' !in it &&
            "//" !in it &&
            ':' !in it.drop(if (windows) 2 else 0) &&
            !blockedDot &&
            '.' in name &&
            !name.endsWith('.')
    }
}

internal fun documentLine(raw: String) =
    raw.substringAfter("#L", "")
        .takeWhile { it in '0'..'9' }
        .toIntOrNull()
        ?.takeIf { it in 1..3000 }

private data class Payload(val name: String, val bytes: ByteArray, val literal: Boolean = false) {
    val ext = name.substringAfterLast('.').lowercase()
    val mime =
        if (literal) "text/plain"
        else
            binaryTypes[ext]
                ?: when (ext) {
                    in markdownExt -> "text/markdown"
                    "csv" -> "text/csv"
                    else -> "text/plain"
                }
}

private suspend fun Room.payload(target: Document, hit: Obj?, size: String? = null): Payload {
    if (!current || !timeline.online) fail(Fault.OFFLINE)
    val source = target.source
    val ext = target.path.substringAfterLast('.').lowercase()
    val name = target.path.substringAfterLast('/')
    if (
        source != null ||
            (hit == null && feature("canReadDocuments") && (ext in binaryTypes || ext in textExt))
    ) {
        val data =
            if (source != null) {
                val args =
                    buildList {
                        add("thread" to id)
                        add("turn" to target.turn)
                        add("item" to target.item)
                        add("source" to source.str("sourceKey"))
                        add("index" to source.str("index"))
                        if (!size.isNullOrEmpty()) add("size" to size)
                    }
                s.read("image", *args.toTypedArray()).obj().str("image")
            } else {
                val args =
                    buildList {
                        add("thread" to id)
                        add("kind" to "document")
                        add("q" to target.path)
                        add("turn" to target.turn)
                        add("item" to target.item)
                        if (!size.isNullOrEmpty()) add("size" to size)
                    }
                val file = s.read("workspace", *args.toTypedArray()).obj()
                if (file.str("name") != name || "data" !in file) fail(Fault.CHANGED)
                file.str("data")
            }
        val text = source == null && ext in textExt
        val limit = if (text) 128 * 1024 else 10 * 1024 * 1024
        if (data.length > 4 * ((limit + 2) / 3)) fail(Fault.INVALID)
        val bytes = withContext(Dispatchers.Default) { Base64.decode(data, Base64.NO_WRAP) }
        if (bytes.size > limit || !text && bytes.isEmpty()) fail(Fault.INVALID)
        val fileName =
            if (source == null) name
            else if (bytes.firstOrNull() == 0x89.toByte()) "Modex.png" else "Modex.jpg"
        return Payload(fileName, bytes)
    }
    if (!feature("canReadWorkspace") || (hit == null && ext in binaryTypes)) fail(Fault.DENIED)
    val match =
        hit
            ?: s.read("workspace", "thread" to id, "kind" to "resolve", "q" to target.path)
                .obj()["items"]
                .rows()
                .singleOrNull()
            ?: fail(Fault.REJECTED)
    if (!current || !feature("canReadWorkspace") || match.str("uri").isBlank()) fail(Fault.CHANGED)
    val page =
        s.read("workspace", "thread" to id, "kind" to "preview", "entry" to match.str("uri")).obj()
    if (page.str("relativePath") != match.str("relativePath") || "content" !in page)
        fail(Fault.CHANGED)
    return Payload(
        page.str("relativePath").substringAfterLast('/'),
        page.str("content").toByteArray(),
        true,
    )
}

private val decodeSlots = Semaphore(2)

private suspend fun Payload.decode(max: Int) =
    decodeSlots.withPermit {
        withContext(Dispatchers.Default) {
            boundedBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes)), max)
        }
    }

internal suspend fun Room.imageForCard(file: Document): Bitmap {
    if (!feature("canReadDocuments") || file.source != null) fail(Fault.DENIED)
    return payload(file, null).decode(1024)
}

@Composable
fun InlinePhoto(room: Room, file: Document) {
    var bitmap by remember(file) { mutableStateOf<Bitmap?>(null) }
    var failed by remember(file) { mutableStateOf(false) }
    LaunchedEffect(file) {
        try {
            val thumb = room.payload(file, null, size = "preview").decode(960)
            if (room.current && room.feature("canReadDocuments")) bitmap = thumb
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    val image = bitmap
    if (image == null)
        Pill(if (failed) "查看图片" else "正在加载图片…", icon = RI.Image) { room.target = file }
    else
        Image(
            image.asImageBitmap(),
            file.path.substringAfterLast('/'),
            Modifier.fillMaxWidth()
                .heightIn(max = 310.dp)
                .clip(RoundedCornerShape(12.dp))
                .clickable { room.target = file },
            contentScale = ContentScale.Fit,
        )
}

@Composable
fun ImageViewStrip(room: Room, turn: String, entries: List<Obj>) {
    var expanded by remember { mutableStateOf(true) }
    val allGenerated = entries.isNotEmpty() && entries.all { it.str("text") == "生成图像" }
    val running = entries.any { it.str("status") == "inProgress" }
    val title =
        when {
            running && allGenerated -> "正在生成图像…"
            running -> "正在查看图像…"
            allGenerated -> "已生成 ${entries.size} 张图像"
            else -> "已查看 ${entries.size} 张图像"
        }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.fillMaxWidth().clickable { expanded = !expanded }.padding(vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(RI.Image, paint.muted, 16)
            Label(title, 13, paint.sub)
            Glyph(if (expanded) RI.ExpandMore else RI.ChevronRight, paint.muted, 15)
        }
        if (expanded) {
            LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(entries, key = { it.id }) { item ->
                    val source = item["images"].rows().firstOrNull() ?: return@items
                    val doc = Document("", turn, item.id, source)
                    var thumb by remember(item.id) { mutableStateOf<Bitmap?>(null) }
                    LaunchedEffect(item.id) {
                        try {
                            val decoded = room.payload(doc, null, size = "thumb").decode(420)
                            if (room.current) thumb = decoded
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {}
                    }
                    Box(
                        Modifier.size(width = 112.dp, height = 80.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(paint.soft)
                            .border(0.6.dp, paint.line, RoundedCornerShape(10.dp))
                            .clickable { room.target = doc },
                        contentAlignment = Alignment.Center,
                    ) {
                        val bmp = thumb
                        if (bmp != null)
                            Image(
                                bmp.asImageBitmap(),
                                "查看图像",
                                Modifier.fillMaxSize(),
                                contentScale = ContentScale.Crop,
                            )
                        else Glyph(RI.Image, paint.muted, 18)
                    }
                }
            }
        }
    }
}

@Composable
fun DocumentSheet(room: Room, target: Document, hit: Obj? = null, dismiss: () -> Unit) {
    val permitted =
        room.current &&
            room.timeline.online &&
            (target.source != null ||
                (hit == null && room.feature("canReadDocuments")) ||
                room.feature("canReadWorkspace"))
    var serial by remember { mutableIntStateOf(0) }
    var raw by remember(target) { mutableStateOf(false) }
    var error by remember(target, serial, permitted) { mutableStateOf<String?>(null) }
    var loaded by remember(target, serial) { mutableStateOf<Payload?>(null) }
    LaunchedEffect(target, serial, permitted) {
        if (!permitted || loaded != null) return@LaunchedEffect
        try {
            loaded = room.payload(target, hit)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice()
        }
    }
    val file = loaded
    val md = file?.ext in markdownExt
    Sheet(
        target.path.substringAfterLast('/').ifBlank { "图片" },
        dismiss,
        trailing = {
            if (md)
                RoundButton(if (raw) RI.Description else RI.Code, if (raw) "预览" else "查看源码") {
                    raw = !raw
                }
        },
    ) {
        when {
            !permitted -> EmptyView("预览已暂停", "请检查连接与对话权限。", RI.Lock)
            error != null ->
                EmptyView("无法读取此文件", error.orEmpty(), Icons.AutoMirrored.Rounded.InsertDriveFile) {
                    serial++
                }
            file == null -> Busy()
            else ->
                Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
                    Box(
                        Modifier.weight(1f)
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(17.dp))
                            .background(paint.card)
                    ) {
                        when {
                            file.mime.startsWith("image/") -> PhotoPage(file)
                            file.ext == "pdf" && !file.literal -> PdfPage(file)
                            file.mime.startsWith("text/") ->
                                TextPage(
                                    file,
                                    room,
                                    md && !raw,
                                    hit?.int("lineNumber")?.toInt() ?: target.line,
                                )
                            else -> EmptyView(file.name, "可通过分享菜单选取支持该格式的应用。", RI.Description)
                        }
                    }
                    FileButtons(file.name, file.mime, file.bytes)
                }
        }
    }
}

@Composable
private fun TextPage(file: Payload, room: Room, formatted: Boolean, line: Int?) {
    val text = remember(file) { file.bytes.decodeToString() }
    val ctx = LocalContext.current
    val font = room.s.prefs.bodySize()
    var url by remember { mutableStateOf("") }
    if (text.isEmpty()) EmptyView("空文件", icon = Icons.AutoMirrored.Rounded.Article)
    else if (formatted)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(14.dp)) {
            SelectionContainer {
                RichText(text, font, selectCode = false) { raw ->
                    if (raw.startsWith("https://") || raw.startsWith("http://")) url = raw
                    else room.s.notify("请从原对话或工作区打开相关文件。")
                }
            }
        }
    else {
        val lines = remember(text) { text.lines() }
        val state = rememberLazyListState()
        LaunchedEffect(line) {
            if (line != null && line in 1..lines.size)
                state.scrollToItem((line - 4).coerceAtLeast(0))
        }
        SelectionContainer {
            LazyColumn(
                Modifier.fillMaxSize(),
                state,
                contentPadding = PaddingValues(vertical = 12.dp),
            ) {
                itemsIndexed(lines) { index, value ->
                    Row(
                        Modifier.fillMaxWidth()
                            .background(
                                if (index + 1 == line) paint.accent.copy(.13f)
                                else Color.Transparent
                            )
                            .padding(horizontal = 10.dp, vertical = 1.dp)
                    ) {
                        Label(
                            (index + 1).toString(),
                            11,
                            paint.muted,
                            modifier = Modifier.width(38.dp),
                            mono = true,
                        )
                        Label(value, 14, mono = true)
                    }
                }
            }
        }
    }
    if (url.isNotBlank())
        Confirm("在浏览器中打开链接？", url, "打开", { url = "" }) {
            ctx.openSite(url)
            url = ""
        }
}

@Composable
private fun PhotoPage(file: Payload) {
    var bitmap by remember(file) { mutableStateOf<Bitmap?>(null) }
    var failed by remember(file) { mutableStateOf(false) }
    LaunchedEffect(file) {
        try {
            bitmap = file.decode(2880)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    if (failed) EmptyView("图片格式无法读取", icon = RI.BrokenImage)
    else bitmap?.let { Zoom(it, file.name) } ?: Busy()
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Zoom(bitmap: Bitmap, name: String) {
    var zoom by remember(bitmap) { mutableFloatStateOf(1f) }
    var offset by remember(bitmap) { mutableStateOf(Offset.Zero) }
    var bounds by remember { mutableStateOf(Offset.Zero) }
    val state = rememberTransformableState { change, shift, _ ->
        zoom = (zoom * change).coerceIn(1f, 5f)
        val edge = bounds * ((zoom - 1f) / 2f)
        offset =
            Offset(
                (offset.x + shift.x).coerceIn(-edge.x, edge.x),
                (offset.y + shift.y).coerceIn(-edge.y, edge.y),
            )
    }
    Image(
        bitmap.asImageBitmap(),
        name,
        Modifier.fillMaxSize()
            .clip(RectangleShape)
            .onSizeChanged { bounds = Offset(it.width.toFloat(), it.height.toFloat()) }
            .transformable(state, canPan = { zoom > 1f })
            .pointerInput(bitmap) {
                detectTapGestures(
                    onDoubleTap = {
                        zoom = if (zoom > 1f) 1f else 2f
                        offset = Offset.Zero
                    }
                )
            }
            .graphicsLayer {
                scaleX = zoom
                scaleY = zoom
                translationX = offset.x
                translationY = offset.y
            },
    )
}

@Composable
private fun PdfPage(file: Payload) {
    val cache = LocalContext.current.cacheDir
    var index by remember(file) { mutableIntStateOf(0) }
    var count by remember(file) { mutableIntStateOf(0) }
    var failed by remember(file, index) { mutableStateOf(false) }
    var bitmap by remember(file, index) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(file, index) {
        try {
            val page = index
            val (n, image) =
                withContext(Dispatchers.IO) {
                    val temp = File.createTempFile("view-", ".pdf", cache)
                    try {
                        temp.writeBytes(file.bytes)
                        ParcelFileDescriptor.open(temp, ParcelFileDescriptor.MODE_READ_ONLY).use {
                            fd ->
                            temp.delete()
                            PdfRenderer(fd).use { pdf ->
                                pdf.pageCount to
                                    pdf.openPage(page).use { p ->
                                        val scale =
                                            2048f / maxOf(p.width, p.height).coerceAtLeast(1)
                                        val bmp =
                                            createBitmap(
                                                (p.width * scale).toInt().coerceAtLeast(1),
                                                (p.height * scale).toInt().coerceAtLeast(1),
                                                Bitmap.Config.ARGB_8888,
                                            )
                                        bmp.eraseColor(android.graphics.Color.WHITE)
                                        p.render(
                                            bmp,
                                            null,
                                            null,
                                            PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY,
                                        )
                                        bmp
                                    }
                            }
                        }
                    } finally {
                        temp.delete()
                    }
                }
            count = n
            bitmap = image
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    Column(Modifier.fillMaxSize()) {
        Box(Modifier.weight(1f)) {
            if (failed) EmptyView("无法显示此页", "请在电脑上检查文件或密码保护。", RI.PictureAsPdf)
            else bitmap?.let { Zoom(it, file.name) } ?: Busy()
        }
        if (count > 1)
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RoundButton(RI.ChevronLeft, "上一页", enabled = index > 0) { index-- }
                Label("${index+1} / $count", 14, paint.sub)
                RoundButton(RI.ChevronRight, "下一页", enabled = index < count - 1) { index++ }
            }
    }
}
