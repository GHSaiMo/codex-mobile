package page.modex.app

import android.graphics.Bitmap
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import page.modex.app.markdown.MarkdownBlock as Block
import page.modex.app.markdown.MarkdownParser

internal fun String.plainInline() =
    inline.replace(this) { token ->
        val g = token.groupValues
        when {
            g[2].isNotBlank() -> g[1].ifBlank { "链接" }
            else -> g.drop(3).firstOrNull { it.isNotEmpty() } ?: token.value
        }
    }

internal fun Block.plainContent(): String =
    when (this) {
        is Block.Heading -> text.plainInline()
        is Block.Paragraph -> text.plainInline()
        is Block.BulletList -> items.joinToString("\n") { "•  " + it.plainInline() }
        is Block.OrderedList ->
            items.mapIndexed { i, s -> "${startIndex+i}. " + s.plainInline() }.joinToString("\n")
        is Block.CodeBlock -> code
        is Block.MathBlock -> latex
        is Block.Frontmatter -> rawContent
        is Block.Divider -> "——"
        is Block.Table ->
            (listOf(headers) + rows).joinToString("\n") { row ->
                row.joinToString("\t") { it.plainInline() }
            }
        is Block.Image -> "[${alt.ifBlank { "图片" }}]"
        is Block.Blockquote -> content.plainInline()
        is Block.Alert -> type.title + " · " + content.plainInline()
        is Block.Details -> summary.plainInline() + "\n" + content.plainInline()
        is Block.Carousel ->
            slides.joinToString("\n") {
                listOfNotNull(it.title, it.content).joinToString("\n").plainInline()
            }
        is Block.AgentEmbed -> src
        is Block.PluginCard -> pluginId
        is Block.AutomationCard -> sidecarId
    }

internal fun plainText(text: String): String {
    if (text.length > 64000) return text
    return runCatching {
            MarkdownParser.parse(text).joinToString("\n\n") { it.plainContent() }.trim()
        }
        .getOrNull()
        .orEmpty()
        .ifEmpty { text }
}

@Composable
fun ReplyDocument(room: Room, turn: String, item: Obj, close: () -> Unit) {
    val source = item.str("text")
    val bytes = remember(source) { source.toByteArray() }
    val ctx = LocalContext.current
    var raw by remember { mutableStateOf(false) }
    var external by remember { mutableStateOf("") }
    var target by remember { mutableStateOf<Document?>(null) }
    Sheet(
        "文档详情",
        close,
        trailing = {
            IconButton({ raw = !raw }) {
                Glyph(if (raw) RI.Description else RI.Code, desc = if (raw) "预览文档" else "查看源码")
            }
        },
    ) {
        Column(Modifier.fillMaxSize().padding(horizontal = 14.dp)) {
            Box(
                Modifier.fillMaxWidth()
                    .weight(1f)
                    .clip(RoundedCornerShape(18.dp))
                    .background(paint.card)
            ) {
                Column(
                    Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp)
                ) {
                    if (raw) SelectionContainer { Label(source, 14, mono = true) }
                    else
                        RichText(
                            source,
                            room.s.prefs.bodySize(),
                            image = { ref, alt ->
                                val path = documentPath(ref)
                                val title = alt.ifBlank { "图片" }
                                if (
                                    path != null &&
                                        room.feature("canReadDocuments") &&
                                        path.substringAfterLast('.').lowercase() in
                                            setOf("jpg", "jpeg", "png")
                                ) {
                                    val file = Document(path, turn, item.id)
                                    Pill(title, icon = RI.Image) { target = file }
                                } else Label("〔$title〕", 14, paint.sub)
                            },
                        ) { ref ->
                            when {
                                ref.startsWith("https://") || ref.startsWith("http://") ->
                                    external = ref
                                else -> {
                                    val path = documentPath(ref)
                                    if (path == null) room.s.notify("不支持此链接。")
                                    else
                                        target =
                                            Document(path, turn, item.id, line = documentLine(ref))
                                }
                            }
                        }
                }
            }
            if ("](" in source || "][" in source) Foot("导出原始 Markdown 会包含回复中的链接和路径，请先核对再分享。")
            FileButtons("Modex.md", "text/markdown", bytes)
        }
        if (external.isNotBlank())
            Confirm("在浏览器中打开链接？", external, "打开", { external = "" }) {
                ctx.openSite(external)
                external = ""
            }
        target?.let { file -> DocumentSheet(room, file) { target = null } }
    }
}

@Composable
fun ReplyCard(room: Room, turn: String, item: Obj, close: () -> Unit) {
    val source = item.str("text")
    val ctx = LocalContext.current
    val initial = paint.dark
    var dark by remember { mutableStateOf(initial) }
    var include by remember { mutableStateOf(false) }
    val documents = room.feature("canReadDocuments")
    val canInclude = documents && "![" in source
    var retry by remember(source, dark, include) { mutableIntStateOf(0) }
    var export by
        remember(source, dark, include, retry) { mutableStateOf<Pair<Bitmap, ByteArray>?>(null) }
    var failed by remember(source, dark, include, retry) { mutableStateOf(false) }
    var omitted by remember(source, dark, include) { mutableIntStateOf(0) }
    var missing by remember(source, dark, include, retry) { mutableStateOf(false) }
    LaunchedEffect(source, dark, include, canInclude, retry) {
        // DocumentsUI temporarily stops the event stream. Keep the exact bytes already
        // previewed instead of drawing a second, text-only card while access is paused.
        if (export != null || (include && !canInclude)) return@LaunchedEffect
        try {
            require(source.length <= 48000)
            val blocks = withContext(Dispatchers.Default) { MarkdownParser.parse(source) }
            val photos = mutableMapOf<String, Bitmap>()
            val pictures = blocks.filterIsInstance<Block.Image>().distinctBy { it.url }
            if (include && canInclude)
                pictures.take(3).forEach { block ->
                    val path = documentPath(block.url) ?: return@forEach
                    if (path.substringAfterLast('.').lowercase() !in setOf("jpg", "jpeg", "png"))
                        return@forEach
                    try {
                        photos[block.url] = room.imageForCard(Document(path, turn, item.id))
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        missing = true
                    }
                }
            omitted = pictures.size - photos.size
            val result =
                withContext(Dispatchers.Default) {
                    val bitmap = ReplyRenderer(dark).draw(ctx, blocks, photos)
                    bitmap to
                        ByteArrayOutputStream().use {
                            check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
                            it.toByteArray()
                        }
                }
            if (room.current && (!include || room.feature("canReadDocuments"))) export = result
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    Sheet("分享长图", close) {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Pill("浅色", !dark, icon = RI.LightMode) { dark = false }
                Pill("深色", dark, icon = RI.DarkMode) { dark = true }
                if (canInclude || include)
                    Pill("包含本地图片", include, icon = RI.Image) { include = !include }
            }
            val pair = export
            when {
                include && !canInclude ->
                    EmptyView(
                        if (room.timeline.online) "图片权限已变化" else "正在重新连接",
                        "恢复连接后再保存，或取消包含本地图片。",
                        RI.Lock,
                    )
                failed -> EmptyView("内容较长", "请从消息菜单选择「查看与分享文档」，导出完整 Markdown。", RI.Description)
                pair == null -> Busy()
                else -> {
                    Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                        Image(
                            pair.first.asImageBitmap(),
                            "消息长图预览",
                            Modifier.fillMaxWidth().clip(RoundedCornerShape(15.dp)),
                        )
                    }
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f)) {
                            Foot(
                                if (omitted > 0) "有 $omitted 张图片以文字表示，分享前请核对预览。"
                                else "仅包含所选回复，请核对后再分享。"
                            )
                        }
                        if (missing) Pill("重试图片", icon = RI.Refresh) { retry++ }
                    }
                    FileButtons("Modex.png", "image/png", pair.second)
                }
            }
        }
    }
}
