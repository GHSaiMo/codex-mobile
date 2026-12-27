package page.modex.app

import android.graphics.Bitmap
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.*
import kotlin.math.roundToInt
import kotlinx.coroutines.launch
import page.modex.app.markdown.MarkdownBlock as Block
import page.modex.app.markdown.MarkdownParser

internal fun String.plainInline() =
    inline.replace(this) { token ->
        val g = token.groupValues
        when {
            g[2].isNotBlank() -> g[1].ifBlank { "链接".loc }
            else -> g.drop(3).firstOrNull { it.isNotEmpty() } ?: token.value
        }
    }

internal fun Block.plainContent(): String =
    when (this) {
        is Block.Heading -> text.plainInline()
        is Block.Paragraph -> text.plainInline()
        is Block.BulletList -> items.joinToString("\n") { "•  " + it.plainInline() }
        is Block.OrderedList ->
            items.mapIndexed { i, s -> "${startIndex + i}. " + s.plainInline() }.joinToString("\n")
        is Block.CodeBlock -> code
        is Block.MathBlock -> latex
        is Block.Frontmatter -> rawContent
        is Block.Divider -> "——"
        is Block.Table ->
            (listOf(headers) + rows).joinToString("\n") { row ->
                row.joinToString("\t") { it.plainInline() }
            }
        is Block.Image -> "[${alt.ifBlank { "图片".loc }}]"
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
        "文档详情".loc,
        close,
        trailing = {
            IconButton({ raw = !raw }) {
                Glyph(if (raw) RI.Description else RI.Code, desc = if (raw) "预览文档".loc else "查看源码".loc)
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
                            (16f * LocalFontScale.current).roundToInt(),
                            image = { ref, alt ->
                                val path = documentPath(ref)
                                val title = alt.ifBlank { "图片".loc }
                                if (
                                    path != null &&
                                        room.feature("canReadDocuments") &&
                                        path.substringAfterLast('.').lowercase() in
                                            setOf("jpg", "jpeg", "png", "webp", "gif")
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
                                    if (path == null) room.s.notify("不支持此链接。".loc)
                                    else
                                        target =
                                            Document(path, turn, item.id, line = documentLine(ref))
                                }
                            }
                        }
                }
            }
            if ("](" in source || "][" in source) Foot("导出原始 Markdown 会包含回复中的链接和路径，请先核对再分享。".loc)
            FileButtons("Modex.md", "text/markdown", bytes)
        }
        if (external.isNotBlank())
            Confirm("在浏览器中打开链接？".loc, external, "打开".loc, { external = "" }) {
                ctx.openSite(external)
                external = ""
            }
        target?.let { file -> DocumentSheet(room, file) { target = null } }
    }
}

/** Four zero-magenta share card themes (`浅色` / `深色` / `暖纸` / `岩灰`). */
enum class ShareCardPreset(
    val displayName: String,
    val dark: Boolean,
    val bgTop: Color,
    val bgBottom: Color,
    val cardBg: Color,
    val questionBg: Color,
    val ink: Color,
    val sub: Color,
    val accent: Color,
    val border: Color,
    val swatch: Color,
) {
    LIGHT(
        displayName = "浅色",
        dark = false,
        bgTop = Color(0xFFFCFCFA),
        bgBottom = Color(0xFFF2F4F8),
        cardBg = Color(0xFFFFFFFF),
        questionBg = Color(0xFFEFF2FA),
        ink = Color(0xFF16171B),
        sub = Color(0xFF636674),
        accent = Color(0xFF5151DF),
        border = Color(0xFFE2E5EE),
        swatch = Color(0xFFFFFFFF),
    ),
    DARK(
        displayName = "深色",
        dark = true,
        bgTop = Color(0xFF101218),
        bgBottom = Color(0xFF1A1E2A),
        cardBg = Color(0xFF181B24),
        questionBg = Color(0xFF232838),
        ink = Color(0xFFF4F5FA),
        sub = Color(0xFFA0A5B8),
        accent = Color(0xFF959AFF),
        border = Color(0xFF2C3142),
        swatch = Color(0xFF181B24),
    ),
    WARM_PAPER(
        displayName = "暖纸",
        dark = false,
        bgTop = Color(0xFFFBF7EE),
        bgBottom = Color(0xFFF2EBD9),
        cardBg = Color(0xFFFFFDF8),
        questionBg = Color(0xFFF3E9D4),
        ink = Color(0xFF2A2118),
        sub = Color(0xFF75624C),
        accent = Color(0xFFB45309),
        border = Color(0xFFE5D8BE),
        swatch = Color(0xFFF6EFE0),
    ),
    SLATE(
        displayName = "岩灰",
        dark = true,
        bgTop = Color(0xFF161E2B),
        bgBottom = Color(0xFF222E40),
        cardBg = Color(0xFF1D2736),
        questionBg = Color(0xFF283548),
        ink = Color(0xFFEEF3FA),
        sub = Color(0xFF9BB0C9),
        accent = Color(0xFF2DD4BF),
        border = Color(0xFF334359),
        swatch = Color(0xFF243042),
    ),
}

private const val SHARE_CARD_MAX_PX = 8192

/**
 * WYSIWYG Compose Message Share Card Sheet (`rememberGraphicsLayer`), supporting:
 * - Header with conversation title, model badge, Indigo plan badge, and turn timestamp
 * - Optional `"包含上一条提问"` toggle
 * - 4 zero-magenta themes (`浅色` / `深色` / `暖纸` / `岩灰`)
 * - Direct MediaStore `"保存到相册"` + FileProvider `"分享"`
 */
@Composable
fun ReplyCard(room: Room, turn: String, item: Obj, close: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val layoutDir = LocalLayoutDirection.current
    val initialPreset = if (paint.dark) ShareCardPreset.DARK else ShareCardPreset.LIGHT
    var preset by remember { mutableStateOf(initialPreset) }

    val turnObj = remember(room.timeline.turns, turn) { room.timeline.turns.firstOrNull { it.id == turn } }
    val isUser = item.str("role") == "user"
    val isPlan = item.str("role") == "plan"
    val questionText = remember(turnObj, isUser) { if (isUser) "" else turnObj?.prompt?.trim().orEmpty() }
    val canIncludeQuestion = !isUser && questionText.isNotBlank()
    var includeQuestion by remember(canIncludeQuestion) { mutableStateOf(canIncludeQuestion) }
    var busy by remember { mutableStateOf(false) }

    val cardLayer = rememberGraphicsLayer()
    val scaledLayer = rememberGraphicsLayer()

    suspend fun captureBitmap(): Bitmap? =
        try {
            val sz = cardLayer.size
            if (sz.width <= 0 || sz.height <= 0) null
            else if (sz.height > SHARE_CARD_MAX_PX) {
                val ratio = SHARE_CARD_MAX_PX.toFloat() / sz.height.toFloat()
                val targetSize =
                    IntSize(
                        (sz.width * ratio).roundToInt().coerceAtLeast(1),
                        SHARE_CARD_MAX_PX,
                    )
                scaledLayer.record(density, layoutDir, targetSize) {
                    scale(ratio, pivot = Offset.Zero) { drawLayer(cardLayer) }
                }
                scaledLayer.toImageBitmap().asAndroidBitmap()
            } else {
                cardLayer.toImageBitmap().asAndroidBitmap()
            }
        } catch (_: Throwable) {
            null
        }

    val title = room.displayTitle
    val modelLabel = room.selected?.label.orEmpty()
    val timeLabel =
        remember(turnObj) {
            turnObj?.startedAt?.takeIf { it > 0 }?.let { clock(it, "yyyy-MM-dd HH:mm") }.orEmpty()
        }
    val rawText = item.str("text").trim()

    Sheet("分享长图".loc, close) {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Theme presets row + include question toggle
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                ShareCardPreset.entries.forEach { p ->
                    val selected = p == preset
                    Row(
                        Modifier.clip(CircleShape)
                            .background(if (selected) paint.brand else paint.card)
                            .border(
                                0.8.dp,
                                if (selected) paint.brand else paint.line,
                                CircleShape,
                            )
                            .clickable { preset = p }
                            .padding(horizontal = 11.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(
                            Modifier.size(11.dp)
                                .clip(CircleShape)
                                .background(p.swatch)
                                .border(0.8.dp, p.accent, CircleShape)
                        )
                        Label(
                            p.displayName.loc,
                            12,
                            if (selected) Color.White else paint.ink,
                            bold = true,
                        )
                    }
                }
                if (canIncludeQuestion) {
                    Pill(
                        "包含上一条提问".loc,
                        selected = includeQuestion,
                        icon = if (includeQuestion) RI.CheckCircle else RI.RadioButtonUnchecked,
                    ) {
                        includeQuestion = !includeQuestion
                    }
                }
            }

            // Live WYSIWYG Preview captured via GraphicsLayer
            Box(
                Modifier.weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
            ) {
                ModexStyle(dark = preset.dark, fontScale = 1.0f) {
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(18.dp))
                            .drawWithContent {
                                cardLayer.record { this@drawWithContent.drawContent() }
                                drawLayer(cardLayer)
                            }
                            .background(
                                Brush.verticalGradient(listOf(preset.bgTop, preset.bgBottom))
                            )
                            .border(0.8.dp, preset.border, RoundedCornerShape(18.dp))
                            .padding(18.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        // Card Header
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Label(title, 17, preset.ink, bold = true, lines = 2)
                            Row(
                                Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(7.dp),
                            ) {
                                if (modelLabel.isNotBlank()) {
                                    Box(
                                        Modifier.clip(CircleShape)
                                            .background(preset.accent.copy(alpha = 0.14f))
                                            .padding(horizontal = 8.dp, vertical = 2.dp)
                                    ) {
                                        Label(modelLabel, 11, preset.accent, bold = true, lines = 1)
                                    }
                                }
                                if (isPlan) {
                                    Box(
                                        Modifier.clip(CircleShape)
                                            .background(paint.accent.copy(alpha = 0.16f))
                                            .padding(horizontal = 8.dp, vertical = 2.dp)
                                    ) {
                                        Label("执行计划".loc, 11, paint.accent, bold = true)
                                    }
                                }
                                if (timeLabel.isNotBlank()) {
                                    Label(timeLabel, 11, preset.sub, mono = true)
                                }
                            }
                        }

                        HorizontalDivider(thickness = 0.7.dp, color = preset.border)

                        // Optional previous user prompt card
                        if (includeQuestion && questionText.isNotBlank()) {
                            val parsedQ = remember(questionText) { QuotedText.extractLeadingQuotes(questionText) }
                            Column(
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(preset.questionBg)
                                    .padding(12.dp),
                                verticalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                Label("提问".loc, 11, preset.accent, bold = true)
                                Label(
                                    parsedQ.body.ifBlank { questionText },
                                    14,
                                    preset.ink,
                                )
                            }
                        }

                        // Message content
                        Column(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(preset.cardBg)
                                .border(0.6.dp, preset.border, RoundedCornerShape(14.dp))
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (isUser) {
                                val parsed = remember(rawText) { QuotedText.extractLeadingQuotes(rawText) }
                                parsed.quotes.forEach { q ->
                                    Row(
                                        Modifier.fillMaxWidth()
                                            .clip(RoundedCornerShape(8.dp))
                                            .background(preset.questionBg)
                                            .padding(8.dp),
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    ) {
                                        Box(
                                            Modifier.width(2.5.dp).height(24.dp).background(preset.accent, CircleShape)
                                        )
                                        Label(q, 13, preset.sub)
                                    }
                                }
                                if (parsed.body.isNotEmpty()) {
                                    Label(parsed.body, 15, preset.ink)
                                }
                            } else {
                                RichText(
                                    text = rawText,
                                    font = 15,
                                    color = preset.ink,
                                    streaming = false,
                                    selectCode = false,
                                ) {}
                            }
                        }

                        // Card Footer
                        Row(
                            Modifier.fillMaxWidth().padding(top = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Box(
                                    Modifier.size(18.dp)
                                        .clip(RoundedCornerShape(5.dp))
                                        .background(preset.accent),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Label("M", 11, Color.White, bold = true)
                                }
                                Label("Modex", 13, preset.ink, bold = true)
                            }
                            Label("由 Modex 生成".loc, 11, preset.sub)
                        }
                    }
                }
            }

            // Bottom direct MediaStore Save + FileProvider Share buttons
            Row(
                Modifier.fillMaxWidth().padding(bottom = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Solid(
                    "保存到相册".loc,
                    Modifier.weight(1f),
                    RI.Download,
                    enabled = !busy,
                    filled = false,
                ) {
                    busy = true
                    scope.launch {
                        try {
                            val bmp = captureBitmap()
                            ModexImageCache.saveBitmapToGallery(ctx, bmp, prefix = "Modex_Card")
                        } finally {
                            busy = false
                        }
                    }
                }
                Solid(
                    "分享".loc,
                    Modifier.weight(1f),
                    RI.IosShare,
                    enabled = !busy,
                ) {
                    busy = true
                    scope.launch {
                        try {
                            val bmp = captureBitmap()
                            ModexImageCache.shareBitmap(ctx, bmp, title = "分享长图".loc)
                        } finally {
                            busy = false
                        }
                    }
                }
            }
        }
    }
}
