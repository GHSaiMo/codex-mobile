package page.modex.app

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.Base64
import android.view.MotionEvent
import android.view.ViewGroup
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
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
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.graphics.createBitmap
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.net.URLDecoder
import java.nio.ByteBuffer
import java.util.UUID
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import page.modex.app.markdown.WebViewSafety

private val drive = Regex("^/?[A-Za-z]:[/\\\\]")
private val markdownExt = setOf("md", "mdx", "markdown", "rmd")
private val htmlExt = setOf("htm", "html")
private val textExt = markdownExt + setOf("rst", "txt", "csv", "tsv")
private val imageExt = setOf("png", "jpg", "jpeg", "gif", "webp")
private const val HTML_DOCUMENT_LIMIT = 64 * 1024 * 1024
internal const val HTML_PREVIEW_SUBDIR = "html_preview"
internal const val HTML_STRICT_CSP =
    "default-src 'none'; script-src 'unsafe-inline' 'wasm-unsafe-eval' blob: data:; style-src 'unsafe-inline' blob: data:; img-src 'self' data: blob:; font-src data: blob:; media-src data: blob:; connect-src 'none'; frame-src data: blob:; object-src 'none'; base-uri 'none'; form-action 'none';"

internal enum class HtmlPreviewRequestAction {
    SERVE_PREVIEW_FILE,
    PASS_LOCAL_SCHEME,
    BLOCK,
}

internal fun classifyHtmlPreviewRequest(
    scheme: String?,
    host: String?,
    path: String?,
    previewHost: String,
    previewPath: String,
): HtmlPreviewRequestAction {
    val cleanScheme = scheme?.lowercase().orEmpty()
    if (
        cleanScheme == "https" &&
            host.equals(previewHost, ignoreCase = true) &&
            path == previewPath
    ) {
        return HtmlPreviewRequestAction.SERVE_PREVIEW_FILE
    }
    if (cleanScheme == "data" || cleanScheme == "blob") {
        return HtmlPreviewRequestAction.PASS_LOCAL_SCHEME
    }
    return HtmlPreviewRequestAction.BLOCK
}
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
                    in htmlExt -> "text/html"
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
            (hit == null &&
                feature("canReadDocuments") &&
                (ext in binaryTypes || ext in textExt || ext in htmlExt))
    ) {
        if (source == null && ext in htmlExt) {
            val params =
                buildMap {
                    put("thread", id)
                    put("kind", "document")
                    put("q", target.path)
                    put("turn", target.turn)
                    put("item", target.item)
                    put("raw", "1")
                }
            val raw = s.requestRaw("workspace", method = "GET", params = params, timeoutSec = 120L)
            val bytes =
                if (raw.firstOrNull() == '{'.code.toByte()) {
                    val unwrapped =
                        withContext(Dispatchers.Default) {
                            runCatching {
                                    val obj = Json.parseToJsonElement(raw.decodeToString()).jsonObject
                                    if (
                                        obj.str("name").equals(name, ignoreCase = true) &&
                                            "data" in obj
                                    ) {
                                        Base64.decode(obj.str("data"), Base64.NO_WRAP)
                                    } else {
                                        null
                                    }
                                }
                                .getOrNull()
                        }
                    unwrapped ?: raw
                } else {
                    raw
                }
            if (bytes.isEmpty() || bytes.size > HTML_DOCUMENT_LIMIT) fail(Fault.INVALID)
            return Payload(name, bytes)
        }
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
                if (!file.str("name").equals(name, ignoreCase = true) || "data" !in file)
                    fail(Fault.CHANGED)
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

internal suspend fun Room.loadCachedBitmap(
    doc: Document,
    size: String? = null,
    maxDimension: Int = 1440,
): Bitmap? {
    val key = ModexImageCache.cacheKey(s.device.id, doc, size)
    return ModexImageCache.getOrLoad(
        deviceId = s.device.id,
        cacheKey = key,
        maxDimension = maxDimension,
        persistDisk = !archived,
    ) {
        payload(doc, null, size = size).bytes
    }
}

// A restored conversation can render before its first online sync. Keep the
// disk-cache lookup then, and retry misses when the saved item becomes readable.
internal enum class ImageLoadPhase { Offline, Live, Settled }

internal fun Timeline.imageLoadPhase(turn: String) =
    when {
        !online -> ImageLoadPhase.Offline
        live && current == turn -> ImageLoadPhase.Live
        else -> ImageLoadPhase.Settled
    }

@Composable
internal fun Room.imageLoadPhase(turn: String): ImageLoadPhase {
    val phase by remember(this, turn) { derivedStateOf { timeline.imageLoadPhase(turn) } }
    return phase
}

internal suspend fun Room.imageForCard(file: Document): Bitmap {
    if (!feature("canReadDocuments") || file.source != null) fail(Fault.DENIED)
    return loadCachedBitmap(file, size = null, maxDimension = 1024) ?: fail(Fault.INVALID)
}

@Composable
fun InlinePhoto(room: Room, file: Document) {
    val key = remember(room.s.device.id, file) { ModexImageCache.cacheKey(room.s.device.id, file, "preview") }
    var bitmap by remember(key) { mutableStateOf(ModexImageCache.peekMemory(key)) }
    var failed by remember(key) { mutableStateOf(false) }
    LaunchedEffect(key, room.imageLoadPhase(file.turn)) {
        if (bitmap != null) return@LaunchedEffect
        failed = false
        try {
            val thumb = room.loadCachedBitmap(file, size = "preview", maxDimension = 960)
            if (room.current) {
                if (thumb != null) bitmap = thumb else failed = true
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    val image = bitmap
    val name = file.path.substringAfterLast('/').ifBlank { "图片".loc }
    if (image == null) {
        Pill(if (failed) "查看图片".loc else "正在加载图片…".loc, icon = RI.Image) {
            room.galleryState = GalleryState(listOf(GalleryItem(name, file)), 0)
        }
    } else {
        Image(
            image.asImageBitmap(),
            name,
            Modifier.fillMaxWidth()
                .heightIn(max = 310.dp)
                .clip(RoundedCornerShape(12.dp))
                .clickable {
                    room.galleryState = GalleryState(listOf(GalleryItem(name, file, image)), 0)
                },
            contentScale = ContentScale.Fit,
        )
    }
}

private val markdownLinkImageRegex = Regex("""(?<!!)\[([^\]]{1,120})]\(([^)\s]{1,1024})\)""")

/**
 * Extracts markdown-linked local images (`[label](path.png)`) inside assistant/plan replies and
 * displays them as a clean cached thumbnail strip opening `FullScreenImageGallery`.
 */
@Composable
fun InlineLinkedImagesRow(room: Room, turnId: String, itemId: String, text: String) {
    if (!room.feature("canReadDocuments") || !room.s.prefs.bool("inline", true)) return
    val linkedDocs =
        remember(text, turnId, itemId) {
            markdownLinkImageRegex
                .findAll(text)
                .mapNotNull { m ->
                    val raw = m.groupValues[2]
                    if (raw.startsWith("http://") || raw.startsWith("https://")) return@mapNotNull null
                    val path = documentPath(raw) ?: return@mapNotNull null
                    val ext = path.substringAfterLast('.').lowercase()
                    if (ext !in imageExt) return@mapNotNull null
                    val label = m.groupValues[1].ifBlank { path.substringAfterLast('/') }
                    label to Document(path, turnId, itemId)
                }
                .distinctBy { it.second.path }
                .take(8)
                .toList()
        }
    if (linkedDocs.isEmpty()) return

    val galleryItems = remember(linkedDocs) { linkedDocs.map { GalleryItem(it.first, it.second) } }
    LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        itemsIndexed(linkedDocs, key = { _, pair -> pair.second.path }) { idx, (label, doc) ->
            val key = remember(room.s.device.id, doc) { ModexImageCache.cacheKey(room.s.device.id, doc, "thumb") }
            var thumb by remember(key) { mutableStateOf(ModexImageCache.peekMemory(key)) }
            LaunchedEffect(key, room.imageLoadPhase(doc.turn)) {
                if (thumb != null) return@LaunchedEffect
                runCatching { room.loadCachedBitmap(doc, size = "thumb", maxDimension = 360) }
                    .getOrNull()
                    ?.let { if (room.current) thumb = it }
            }
            Box(
                Modifier.size(84.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(paint.card)
                    .border(0.6.dp, paint.line, RoundedCornerShape(12.dp))
                    .clickable { room.galleryState = GalleryState(galleryItems, idx) },
                contentAlignment = Alignment.Center,
            ) {
                val bmp = thumb
                if (bmp != null) {
                    Image(
                        bmp.asImageBitmap(),
                        label,
                        Modifier.fillMaxSize(),
                        contentScale = ContentScale.Crop,
                    )
                } else {
                    Glyph(RI.Image, paint.muted, 20)
                }
            }
        }
    }
}

/**
 * Renders user bubble attached images inline:
 * - Single photo: aspect-fit bounded to max 240x220.dp
 * - Multiple photos: horizontal 92x92.dp strip
 * Tap opens `FullScreenImageGallery`; long-press opens Save/Copy/Share/View menu.
 */
@Composable
fun UserBubblePhotos(
    room: Room,
    turnId: String,
    itemId: String,
    photos: List<Obj>,
) {
    if (photos.isEmpty()) return
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val haptic = LocalHapticFeedback.current
    val docs =
        remember(photos, turnId, itemId) {
            photos.mapIndexed { idx, src ->
                val title = if (photos.size == 1) "图片".loc else "图片 %d".loc(idx + 1)
                title to Document("", turnId, itemId, src)
            }
        }
    val galleryItems = remember(docs) { docs.map { GalleryItem(it.first, it.second) } }

    if (docs.size == 1) {
        val (title, doc) = docs.first()
        UserPhotoTile(
            room = room,
            title = title,
            doc = doc,
            single = true,
            onTap = { room.galleryState = GalleryState(galleryItems, 0) },
            onSave = {
                scope.launch {
                    val full = runCatching { room.loadCachedBitmap(doc, size = null, maxDimension = 2880) }.getOrNull()
                    ModexImageCache.saveBitmapToGallery(ctx, full)
                }
            },
            onCopy = {
                scope.launch {
                    val full = runCatching { room.loadCachedBitmap(doc, size = null, maxDimension = 2880) }.getOrNull()
                    ModexImageCache.copyBitmapToClipboard(ctx, full)
                }
            },
            onShare = {
                scope.launch {
                    val full = runCatching { room.loadCachedBitmap(doc, size = null, maxDimension = 2880) }.getOrNull()
                    ModexImageCache.shareBitmap(ctx, full)
                }
            },
            onLongPressFeedback = {
                if (room.s.prefs.bool("haptic", true)) {
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                }
            },
        )
    } else {
        LazyRow(
            horizontalArrangement = Arrangement.spacedBy(7.dp),
            contentPadding = PaddingValues(vertical = 2.dp),
        ) {
            itemsIndexed(docs) { index, (title, doc) ->
                UserPhotoTile(
                    room = room,
                    title = title,
                    doc = doc,
                    single = false,
                    onTap = { room.galleryState = GalleryState(galleryItems, index) },
                    onSave = {
                        scope.launch {
                            val full = runCatching { room.loadCachedBitmap(doc, size = null, maxDimension = 2880) }.getOrNull()
                            ModexImageCache.saveBitmapToGallery(ctx, full)
                        }
                    },
                    onCopy = {
                        scope.launch {
                            val full = runCatching { room.loadCachedBitmap(doc, size = null, maxDimension = 2880) }.getOrNull()
                            ModexImageCache.copyBitmapToClipboard(ctx, full)
                        }
                    },
                    onShare = {
                        scope.launch {
                            val full = runCatching { room.loadCachedBitmap(doc, size = null, maxDimension = 2880) }.getOrNull()
                            ModexImageCache.shareBitmap(ctx, full)
                        }
                    },
                    onLongPressFeedback = {
                        if (room.s.prefs.bool("haptic", true)) {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        }
                    },
                )
            }
        }
    }
}

@Composable
private fun UserPhotoTile(
    room: Room,
    title: String,
    doc: Document,
    single: Boolean,
    onTap: () -> Unit,
    onSave: () -> Unit,
    onCopy: () -> Unit,
    onShare: () -> Unit,
    onLongPressFeedback: () -> Unit,
) {
    val sizeArg = if (single) "preview" else "thumb"
    val maxPx = if (single) 720 else 360
    val cacheKey = remember(room.s.device.id, doc, sizeArg) { ModexImageCache.cacheKey(room.s.device.id, doc, sizeArg) }
    var bmp by remember(cacheKey) { mutableStateOf(ModexImageCache.peekMemory(cacheKey)) }
    var menu by remember { mutableStateOf(false) }

    LaunchedEffect(cacheKey, room.imageLoadPhase(doc.turn)) {
        if (bmp != null) return@LaunchedEffect
        runCatching { room.loadCachedBitmap(doc, size = sizeArg, maxDimension = maxPx) }
            .getOrNull()
            ?.let { if (room.current) bmp = it }
    }

    val shape = RoundedCornerShape(if (single) 14.dp else 12.dp)
    Box {
        val loaded = bmp
        val boxModifier =
            if (single) {
                Modifier.widthIn(min = 120.dp, max = 240.dp).heightIn(min = 90.dp, max = 220.dp)
            } else {
                Modifier.size(92.dp)
            }
        Box(
            boxModifier
                .clip(shape)
                .background(paint.soft)
                .border(0.6.dp, paint.line, shape)
                .pointerInput(cacheKey) {
                    detectTapGestures(
                        onTap = { onTap() },
                        onLongPress = {
                            onLongPressFeedback()
                            menu = true
                        },
                    )
                },
            contentAlignment = Alignment.Center,
        ) {
            if (loaded != null) {
                Image(
                    loaded.asImageBitmap(),
                    title,
                    if (single) Modifier.wrapContentSize() else Modifier.fillMaxSize(),
                    contentScale = if (single) ContentScale.Fit else ContentScale.Crop,
                )
            } else {
                Glyph(RI.Image, paint.muted, 22)
            }
        }
        DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
            MenuEntry("查看大图".loc, RI.ZoomIn) {
                menu = false
                onTap()
            }
            MenuEntry("保存到相册".loc, RI.Download) {
                menu = false
                onSave()
            }
            MenuEntry("复制图片".loc, RI.ContentCopy) {
                menu = false
                onCopy()
            }
            MenuEntry("分享".loc, RI.IosShare) {
                menu = false
                onShare()
            }
        }
    }
}

@Composable
fun ImageViewStrip(room: Room, turn: String, entries: List<Obj>) {
    var expanded by remember { mutableStateOf(true) }
    val allGenerated = entries.isNotEmpty() && entries.all { it.str("text") == "生成图像" }
    val running = entries.any { it.str("status") == "inProgress" }
    val title =
        when {
            running && allGenerated -> "正在生成图像…".loc
            running -> "正在查看图像…".loc
            allGenerated -> "已生成 %d 张图像".loc(entries.size)
            else -> "已查看 %d 张图像".loc(entries.size)
        }
    val galleryItems =
        remember(entries, turn) {
            entries.mapIndexedNotNull { idx, item ->
                val src = item["images"].rows().firstOrNull() ?: return@mapIndexedNotNull null
                GalleryItem(
                    title = if (allGenerated) "生成图像 %d".loc(idx + 1) else "查看图像 %d".loc(idx + 1),
                    document = Document("", turn, item.id, src),
                )
            }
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
                itemsIndexed(entries, key = { _, it -> it.id }) { idx, item ->
                    val source = item["images"].rows().firstOrNull() ?: return@itemsIndexed
                    val doc = Document("", turn, item.id, source)
                    val key = remember(room.s.device.id, doc) { ModexImageCache.cacheKey(room.s.device.id, doc, "thumb") }
                    var thumb by remember(key) { mutableStateOf(ModexImageCache.peekMemory(key)) }
                    LaunchedEffect(key, room.imageLoadPhase(turn), item.str("status")) {
                        if (thumb != null) return@LaunchedEffect
                        runCatching { room.loadCachedBitmap(doc, size = "thumb", maxDimension = 420) }
                            .getOrNull()
                            ?.let { if (room.current) thumb = it }
                    }
                    Box(
                        Modifier.size(width = 112.dp, height = 80.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(paint.soft)
                            .border(0.6.dp, paint.line, RoundedCornerShape(10.dp))
                            .clickable {
                                if (galleryItems.isNotEmpty()) {
                                    room.galleryState =
                                        GalleryState(galleryItems, idx.coerceIn(0, galleryItems.lastIndex))
                                }
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        val bmp = thumb
                        if (bmp != null) {
                            Image(
                                bmp.asImageBitmap(),
                                "查看图像".loc,
                                Modifier.fillMaxSize(),
                                contentScale = ContentScale.Crop,
                            )
                        } else {
                            Glyph(RI.Image, paint.muted, 18)
                        }
                    }
                }
            }
        }
    }
}

/**
 * Full-screen dark Image Gallery viewer matching Modex iOS `ImageGalleryViewer.swift`:
 * - `HorizontalPager` swiping across images
 * - Pinch + double-tap zoom (1x..5x) & vertical pull-to-dismiss at 1x
 * - Top `1 / N` counter pill + caption + Close
 * - Bottom direct MediaStore `保存`, clipboard `复制`, and FileProvider `分享`!
 */
@Composable
fun FullScreenImageGallery(
    room: Room,
    state: GalleryState,
    onDismiss: () -> Unit,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val pagerState =
        rememberPagerState(
            initialPage = state.initialIndex.coerceIn(0, (state.items.size - 1).coerceAtLeast(0)),
            pageCount = { state.items.size.coerceAtLeast(1) },
        )
    val loadedBitmaps = remember(state) { mutableStateMapOf<Int, Bitmap>() }
    val failedPages = remember(state) { mutableStateMapOf<Int, Boolean>() }
    var busyAction by remember { mutableStateOf(false) }

    Dialog(
        onDismissRequest = onDismiss,
        properties =
            DialogProperties(
                usePlatformDefaultWidth = false,
                decorFitsSystemWindows = false,
            ),
    ) {
        val currentPage = pagerState.currentPage.coerceIn(0, (state.items.size - 1).coerceAtLeast(0))
        val currentItem = state.items.getOrNull(currentPage)
        val currentBitmap = loadedBitmaps[currentPage] ?: currentItem?.bitmap

        Box(Modifier.fillMaxSize().background(Color(0xFF06070A)).systemBarsPadding()) {
            HorizontalPager(
                state = pagerState,
                modifier = Modifier.fillMaxSize(),
            ) { page ->
                val item = state.items.getOrNull(page)
                LaunchedEffect(item, page, room.imageLoadPhase(item?.document?.turn.orEmpty())) {
                    if (item == null || loadedBitmaps[page] != null) return@LaunchedEffect
                    if (item.bitmap != null && item.document == null) {
                        loadedBitmaps[page] = item.bitmap
                        return@LaunchedEffect
                    }
                    val doc = item.document ?: return@LaunchedEffect
                    failedPages.remove(page)
                    try {
                        val bmp = room.loadCachedBitmap(doc, size = null, maxDimension = 2880)
                        if (bmp != null) loadedBitmaps[page] = bmp else failedPages[page] = true
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (_: Exception) {
                        failedPages[page] = true
                    }
                }
                val bmp = loadedBitmaps[page] ?: item?.bitmap
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    when {
                        failedPages[page] == true ->
                            EmptyView("图片加载失败".loc, icon = RI.BrokenImage)
                        bmp == null ->
                            CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp)
                        else ->
                            GalleryZoomableImage(bmp, item?.title.orEmpty(), onDismiss = onDismiss)
                    }
                }
            }

            // Top bar: page pill + title + close
            Row(
                Modifier.align(Alignment.TopCenter)
                    .fillMaxWidth()
                    .background(Color.Black.copy(alpha = 0.45f))
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (state.items.size > 1) {
                    Box(
                        Modifier.clip(CircleShape)
                            .background(Color.White.copy(alpha = 0.16f))
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    ) {
                        Label("${currentPage + 1} / ${state.items.size}", 12, Color.White, bold = true, mono = true)
                    }
                }
                Label(
                    currentItem?.title.orEmpty(),
                    14,
                    Color.White.copy(0.92f),
                    bold = true,
                    modifier = Modifier.weight(1f),
                    lines = 1,
                )
                Box(
                    Modifier.size(34.dp)
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.16f))
                        .clickable(onClick = onDismiss),
                    contentAlignment = Alignment.Center,
                ) {
                    Glyph(RI.Close, Color.White, 19, "关闭".loc)
                }
            }

            // Bottom action bar: Save to Gallery / Copy / Share
            Row(
                Modifier.align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .background(Color.Black.copy(alpha = 0.55f))
                    .padding(horizontal = 20.dp, vertical = 14.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                GalleryActionButton(
                    icon = RI.Download,
                    label = "保存".loc,
                    enabled = currentBitmap != null && !busyAction,
                ) {
                    busyAction = true
                    scope.launch {
                        try {
                            ModexImageCache.saveBitmapToGallery(ctx, currentBitmap)
                        } finally {
                            busyAction = false
                        }
                    }
                }
                GalleryActionButton(
                    icon = RI.ContentCopy,
                    label = "复制".loc,
                    enabled = currentBitmap != null && !busyAction,
                ) {
                    busyAction = true
                    scope.launch {
                        try {
                            ModexImageCache.copyBitmapToClipboard(ctx, currentBitmap)
                        } finally {
                            busyAction = false
                        }
                    }
                }
                GalleryActionButton(
                    icon = RI.IosShare,
                    label = "分享".loc,
                    enabled = currentBitmap != null && !busyAction,
                ) {
                    busyAction = true
                    scope.launch {
                        try {
                            ModexImageCache.shareBitmap(ctx, currentBitmap)
                        } finally {
                            busyAction = false
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun GalleryActionButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Row(
        Modifier.clip(CircleShape)
            .background(Color.White.copy(alpha = if (enabled) 0.16f else 0.07f))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Glyph(icon, if (enabled) Color.White else Color.White.copy(0.4f), 18)
        Label(label, 13, if (enabled) Color.White else Color.White.copy(0.4f), bold = true)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun GalleryZoomableImage(
    bitmap: Bitmap,
    name: String,
    onDismiss: () -> Unit,
) {
    var zoom by remember(bitmap) { mutableFloatStateOf(1f) }
    var offset by remember(bitmap) { mutableStateOf(Offset.Zero) }
    var pullY by remember(bitmap) { mutableFloatStateOf(0f) }
    var bounds by remember { mutableStateOf(Offset.Zero) }
    val state = rememberTransformableState { change, shift, _ ->
        zoom = (zoom * change).coerceIn(1f, 5f)
        if (zoom <= 1f) {
            offset = Offset.Zero
        } else {
            val edge = bounds * ((zoom - 1f) / 2f)
            offset =
                Offset(
                    (offset.x + shift.x).coerceIn(-edge.x, edge.x),
                    (offset.y + shift.y).coerceIn(-edge.y, edge.y),
                )
        }
    }
    Image(
        bitmap.asImageBitmap(),
        name,
        Modifier.fillMaxSize()
            .clip(RectangleShape)
            .onSizeChanged { bounds = Offset(it.width.toFloat(), it.height.toFloat()) }
            .transformable(state, canPan = { zoom > 1f })
            .pointerInput(bitmap, zoom) {
                if (zoom <= 1.01f) {
                    detectVerticalDragGestures(
                        onVerticalDrag = { _, dragAmount -> pullY += dragAmount },
                        onDragEnd = {
                            if (abs(pullY) > 160f) onDismiss() else pullY = 0f
                        },
                        onDragCancel = { pullY = 0f },
                    )
                }
            }
            .pointerInput(bitmap) {
                detectTapGestures(
                    onDoubleTap = {
                        zoom = if (zoom > 1f) 1f else 2.5f
                        offset = Offset.Zero
                        pullY = 0f
                    }
                )
            }
            .graphicsLayer {
                scaleX = zoom
                scaleY = zoom
                translationX = offset.x
                translationY = offset.y + pullY
                alpha = (1f - abs(pullY) / 700f).coerceIn(0.45f, 1f)
            },
        contentScale = ContentScale.Fit,
    )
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
            error = e.notice().loc
        }
    }
    val file = loaded
    val md = file?.ext in markdownExt
    Sheet(
        target.path.substringAfterLast('/').ifBlank { "图片".loc },
        dismiss,
        trailing = {
            if (md)
                RoundButton(if (raw) RI.Description else RI.Code, if (raw) "预览".loc else "查看源码".loc) {
                    raw = !raw
                }
        },
    ) {
        when {
            !permitted -> EmptyView("预览已暂停".loc, "请检查连接或更新电脑端 Modex 网关。".loc, RI.Lock)
            error != null ->
                EmptyView("无法读取此文件".loc, error.orEmpty(), Icons.AutoMirrored.Rounded.InsertDriveFile) {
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
                            file.ext in htmlExt && !file.literal -> HtmlPage(file)
                            file.mime.startsWith("text/") ->
                                TextPage(
                                    file,
                                    room,
                                    md && !raw,
                                    hit?.int("lineNumber")?.toInt() ?: target.line,
                                )
                            else -> EmptyView(file.name, "可通过分享菜单选取支持该格式的应用。".loc, RI.Description)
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
    val font = (16f * LocalFontScale.current).roundToInt()
    var url by remember { mutableStateOf("") }
    if (text.isEmpty()) EmptyView("空文件".loc, icon = Icons.AutoMirrored.Rounded.Article)
    else if (formatted)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(14.dp)) {
            SelectionContainer {
                RichText(text, font, selectCode = false) { raw ->
                    if (raw.startsWith("https://") || raw.startsWith("http://")) url = raw
                    else room.s.notify("请从原对话或工作区打开相关文件。".loc)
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
        Confirm("在浏览器中打开链接？".loc, url, "打开".loc, { url = "" }) {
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
    if (failed) EmptyView("图片格式无法读取".loc, icon = RI.BrokenImage)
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

private val pdfCloseScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

private class PdfSession(
    val fd: ParcelFileDescriptor,
    val renderer: PdfRenderer,
    val mutex: Mutex = Mutex(),
) {
    @Volatile var closed: Boolean = false

    fun closeQuietly() {
        closed = true
        runCatching { renderer.close() }
        runCatching { fd.close() }
    }
}

@Composable
private fun PdfPage(file: Payload) {
    val cache = LocalContext.current.cacheDir
    var index by remember(file) { mutableIntStateOf(0) }
    var count by remember(file) { mutableIntStateOf(0) }
    var session by remember(file) { mutableStateOf<PdfSession?>(null) }
    var failed by remember(file, index) { mutableStateOf(false) }
    var bitmap by remember(file, index) { mutableStateOf<Bitmap?>(null) }

    LaunchedEffect(file) {
        var opened: PdfSession? = null
        try {
            opened =
                withContext(Dispatchers.IO) {
                    val temp = File.createTempFile("view-", ".pdf", cache)
                    try {
                        temp.writeBytes(file.bytes)
                        val fd = ParcelFileDescriptor.open(temp, ParcelFileDescriptor.MODE_READ_ONLY)
                        temp.delete()
                        try {
                            PdfSession(fd, PdfRenderer(fd))
                        } catch (t: Throwable) {
                            runCatching { fd.close() }
                            throw t
                        }
                    } finally {
                        temp.delete()
                    }
                }
            count = opened.renderer.pageCount
            session = opened
            opened = null
        } catch (e: CancellationException) {
            opened?.let { s ->
                pdfCloseScope.launch { s.mutex.withLock { s.closeQuietly() } }
            }
            throw e
        } catch (_: Exception) {
            opened?.let { s ->
                pdfCloseScope.launch { s.mutex.withLock { s.closeQuietly() } }
            }
            failed = true
        }
    }

    DisposableEffect(session) {
        val currentSession = session
        onDispose {
            if (currentSession != null) {
                currentSession.closed = true
                pdfCloseScope.launch {
                    currentSession.mutex.withLock { currentSession.closeQuietly() }
                }
            }
        }
    }

    LaunchedEffect(session, index) {
        val active = session ?: return@LaunchedEffect
        try {
            val page = index
            val image =
                withContext(Dispatchers.IO) {
                    active.mutex.withLock {
                        if (active.closed || page !in 0 until active.renderer.pageCount) return@withLock null
                        active.renderer.openPage(page).use { p ->
                            val scale = 2048f / maxOf(p.width, p.height).coerceAtLeast(1)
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
            if (image != null) bitmap = image
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    Column(Modifier.fillMaxSize()) {
        Box(Modifier.weight(1f)) {
            if (failed) EmptyView("无法显示此页".loc, "请在电脑上检查文件或密码保护。".loc, RI.PictureAsPdf)
            else bitmap?.let { Zoom(it, file.name) } ?: Busy()
        }
        if (count > 1)
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RoundButton(RI.ChevronLeft, "上一页".loc, enabled = index > 0) { index-- }
                Label("${index + 1} / $count", 14, paint.sub)
                RoundButton(RI.ChevronRight, "下一页".loc, enabled = index < count - 1) { index++ }
            }
    }
}

/**
 * Streams self-contained HTML previews (including large base64 galleries up to 64 MiB) from an
 * isolated temp file via `WebViewClient.shouldInterceptRequest` on a synthetic origin, avoiding
 * `loadDataWithBaseURL` Binder/JNI size limits while keeping file/content access disabled and
 * enforcing a strict CSP header.
 */
@Composable
private fun HtmlPage(file: Payload) {
    val ctx = LocalContext.current
    val token = remember(file) { UUID.randomUUID().toString().lowercase() }
    val previewHost = "modex-preview.invalid"
    val previewPath = "/$token/index.html"
    val previewUrl = "https://$previewHost$previewPath"
    var tempFile by remember(file) { mutableStateOf<File?>(null) }
    var failed by remember(file) { mutableStateOf(false) }
    var renderCrashed by remember(file) { mutableStateOf(false) }
    var reloadGen by remember(file) { mutableIntStateOf(0) }
    var pendingUrl by remember(file) { mutableStateOf("") }

    LaunchedEffect(file) {
        try {
            val out =
                withContext(Dispatchers.IO) {
                    val dir = File(ctx.cacheDir, HTML_PREVIEW_SUBDIR).apply { mkdirs() }
                    val f = File.createTempFile("html-preview-", ".html", dir)
                    f.writeBytes(file.bytes)
                    f
                }
            tempFile = out
        } catch (e: CancellationException) {
            throw e
        } catch (_: Throwable) {
            failed = true
        }
    }
    DisposableEffect(tempFile) {
        val toDelete = tempFile
        onDispose { runCatching { toDelete?.delete() } }
    }

    val readyFile = tempFile
    when {
        failed -> EmptyView("无法读取此文件".loc, "可通过分享菜单选取支持该格式的应用。".loc, RI.Description)
        renderCrashed ->
            EmptyView("网页渲染已重置，点击重新加载".loc, icon = RI.Description) {
                renderCrashed = false
                reloadGen++
            }
        readyFile == null -> Busy()
        else -> {
            key(reloadGen) {
                var webViewRef by remember { mutableStateOf<WebView?>(null) }
                DisposableEffect(Unit) {
                    onDispose {
                        val wv = webViewRef
                        webViewRef = null
                        if (wv != null) {
                            WebViewSafety.releaseSafeWebView(wv)
                        }
                    }
                }
                AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { viewCtx ->
                        runCatching {
                            val wv =
                                WebViewSafety.createSafeWebView(viewCtx, "HtmlPage")
                                    ?: error("WebView unavailable")
                            wv.apply {
                                webViewRef = this
                                layoutParams =
                                    ViewGroup.LayoutParams(
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                        ViewGroup.LayoutParams.MATCH_PARENT,
                                    )
                                @Suppress("ClickableViewAccessibility")
                                setOnTouchListener { v, event ->
                                    when (event?.actionMasked) {
                                        MotionEvent.ACTION_DOWN,
                                        MotionEvent.ACTION_MOVE ->
                                            v.parent?.requestDisallowInterceptTouchEvent(true)
                                        MotionEvent.ACTION_UP,
                                        MotionEvent.ACTION_CANCEL ->
                                            v.parent?.requestDisallowInterceptTouchEvent(false)
                                    }
                                    false
                                }
                                webChromeClient = WebChromeClient()
                                webViewClient =
                                    object : WebViewClient() {
                                        override fun shouldOverrideUrlLoading(
                                            view: WebView?,
                                            request: WebResourceRequest?,
                                        ): Boolean {
                                            val uri = request?.url ?: return true
                                            val scheme = uri.scheme?.lowercase().orEmpty()
                                            if (
                                                scheme == "https" &&
                                                    uri.host.equals(previewHost, ignoreCase = true) &&
                                                    uri.path == previewPath
                                            ) {
                                                return false
                                            }
                                            if (uri.toString() == "about:blank" || scheme == "about") {
                                                return false
                                            }
                                            if (
                                                request.isForMainFrame &&
                                                    request.hasGesture() &&
                                                    (scheme == "http" || scheme == "https")
                                            ) {
                                                pendingUrl = uri.toString()
                                            }
                                            return true
                                        }

                                        override fun shouldInterceptRequest(
                                            view: WebView?,
                                            request: WebResourceRequest?,
                                        ): WebResourceResponse? {
                                            val uri = request?.url
                                            return when (
                                                classifyHtmlPreviewRequest(
                                                    scheme = uri?.scheme,
                                                    host = uri?.host,
                                                    path = uri?.path,
                                                    previewHost = previewHost,
                                                    previewPath = previewPath,
                                                )
                                            ) {
                                                HtmlPreviewRequestAction.SERVE_PREVIEW_FILE ->
                                                    try {
                                                        WebResourceResponse(
                                                            "text/html",
                                                            "UTF-8",
                                                            200,
                                                            "OK",
                                                            mapOf(
                                                                "Cache-Control" to "no-store",
                                                                "Content-Security-Policy" to HTML_STRICT_CSP,
                                                            ),
                                                            FileInputStream(readyFile),
                                                        )
                                                    } catch (_: Throwable) {
                                                        WebResourceResponse(
                                                            "text/plain",
                                                            "UTF-8",
                                                            404,
                                                            "Not Found",
                                                            emptyMap(),
                                                            ByteArrayInputStream(ByteArray(0)),
                                                        )
                                                    }
                                                HtmlPreviewRequestAction.PASS_LOCAL_SCHEME ->
                                                    super.shouldInterceptRequest(view, request)
                                                HtmlPreviewRequestAction.BLOCK ->
                                                    WebResourceResponse(
                                                        "text/plain",
                                                        "UTF-8",
                                                        403,
                                                        "Forbidden",
                                                        emptyMap(),
                                                        ByteArrayInputStream(ByteArray(0)),
                                                    )
                                            }
                                        }

                                        override fun onRenderProcessGone(
                                            view: WebView?,
                                            detail: RenderProcessGoneDetail?,
                                        ): Boolean {
                                            val crashed = view ?: webViewRef
                                            webViewRef = null
                                            if (crashed != null) {
                                                WebViewSafety.releaseSafeWebView(crashed)
                                            }
                                            renderCrashed = true
                                            return true
                                        }
                                    }
                                settings.apply {
                                    @Suppress("SetJavaScriptEnabled")
                                    javaScriptEnabled = true
                                    domStorageEnabled = false
                                    allowFileAccess = false
                                    allowContentAccess = false
                                    @Suppress("DEPRECATION")
                                    allowFileAccessFromFileURLs = false
                                    @Suppress("DEPRECATION")
                                    allowUniversalAccessFromFileURLs = false
                                    mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                                    cacheMode = WebSettings.LOAD_NO_CACHE
                                    useWideViewPort = true
                                    loadWithOverviewMode = true
                                    builtInZoomControls = true
                                    displayZoomControls = false
                                }
                                loadUrl(previewUrl)
                            }
                        }.getOrElse {
                            failed = true
                            android.widget.FrameLayout(viewCtx)
                        }
                    },
                )
            }
        }
    }
    if (pendingUrl.isNotBlank()) {
        Confirm("在浏览器中打开链接？".loc, pendingUrl, "打开".loc, { pendingUrl = "" }) {
            ctx.openSite(pendingUrl)
            pendingUrl = ""
        }
    }
}
