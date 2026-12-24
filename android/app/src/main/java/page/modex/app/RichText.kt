package page.modex.app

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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import page.modex.app.markdown.MarkdownBlock as Block
import page.modex.app.markdown.MarkdownParser

internal val inline =
    Regex(
        """!?\[([^\]\n]{0,500})]\(([^)\n]{1,1800})\)|\x60([^\x60\n]+)\x60|\*\*([^*\n]+)\*\*|~~([^~\n]+)~~|\*([^*\n]+)\*|https?://[^\s<>，。；）]+"""
    )

@Composable
private fun RichLine(
    text: String,
    font: Int,
    color: Color,
    strong: Boolean,
    link: (String) -> Unit,
) {
    val c = paint
    val current by rememberUpdatedState(link)
    val value =
        remember(text, c) {
            buildAnnotatedString {
                var end = 0
                for (part in inline.findAll(text)) {
                    append(text.substring(end, part.range.first))
                    val groups = part.groupValues
                    when {
                        groups[3].isNotEmpty() ->
                            withStyle(
                                SpanStyle(
                                    fontFamily = FontFamily.Monospace,
                                    background = c.accent.copy(.09f),
                                    color = c.accent,
                                )
                            ) {
                                append(groups[3])
                            }
                        groups[4].isNotEmpty() ->
                            withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(groups[4]) }
                        groups[5].isNotEmpty() ->
                            withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) {
                                append(groups[5])
                            }
                        groups[6].isNotEmpty() ->
                            withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(groups[6]) }
                        else -> {
                            val path = groups[2].ifBlank { part.value }.removeSurrounding("<", ">")
                            val link =
                                LinkAnnotation.Clickable(
                                    path,
                                    TextLinkStyles(
                                        SpanStyle(
                                            color = c.blue,
                                            textDecoration = TextDecoration.Underline,
                                        )
                                    ),
                                ) {
                                    current(path)
                                }
                            withLink(link) { append(groups[1].ifBlank { path }) }
                        }
                    }
                    end = part.range.last + 1
                }
                append(text.substring(end))
            }
        }
    Text(
        value,
        color = color,
        fontSize = font.sp,
        lineHeight = (font * 1.48f).sp,
        fontWeight = if (strong) FontWeight.Bold else FontWeight.Normal,
    )
}

@Composable
fun MonoBox(code: String, language: String = "", selectable: Boolean = true) {
    val ctx = LocalContext.current
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(paint.card)) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Label(language.ifBlank { "代码" }, 11, paint.muted, true, Modifier.weight(1f), lines = 1)
            Glyph(
                RI.ContentCopy,
                size = 17,
                desc = "复制代码",
                modifier = Modifier.clickable { ctx.copyText(code) },
            )
        }
        DividerLine()
        val content: @Composable () -> Unit = {
            Label(
                code,
                13,
                mono = true,
                modifier = Modifier.horizontalScroll(rememberScrollState()).padding(11.dp),
            )
        }
        // The chat bubble owns long press and exposes selection in its menu.
        if (selectable) SelectionContainer(content = content) else content()
    }
}

@Composable
fun RichText(
    text: String,
    font: Int = 16,
    color: Color = paint.ink,
    streaming: Boolean = false,
    depth: Int = 0,
    image: (@Composable (String, String) -> Unit)? = null,
    selectCode: Boolean = true,
    link: (String) -> Unit,
) {
    if (depth > 3 || text.length > 160000) {
        Label(text, font, color)
        return
    }
    val stream = remember(streaming) { if (streaming) MarkdownParser.Stream() else null }
    val parsed by
        produceState<List<Block>?>(null, text, streaming) {
            value =
                withContext(Dispatchers.Default) {
                    runCatching { MarkdownParser.parse(text, stream) }.getOrNull()
                }
        }
    @Composable
    fun line(v: String, size: Int = font, bold: Boolean = false) =
        RichLine(v, size, color, bold, link)
    val blocks = parsed
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (blocks.isNullOrEmpty()) {
            line(text)
            return@Column
        }
        for (b in blocks) key(b.id) {
            when (b) {
                is Block.Heading -> line(b.text, font + (6 - b.level).coerceIn(1, 5), true)
                is Block.Paragraph -> line(b.text)
                is Block.CodeBlock -> MonoBox(b.code, b.lang, selectCode)
                is Block.MathBlock -> MonoBox(b.latex, "LaTeX", selectCode)
                is Block.Divider -> DividerLine()
                is Block.Frontmatter -> MonoBox(b.rawContent, "YAML", selectCode)
                is Block.BulletList ->
                    b.items.forEachIndexed { i, v ->
                        Row(
                            Modifier.padding(
                                start = (b.indents.getOrNull(i) ?: 0).coerceIn(0, 8).times(5).dp
                            )
                        ) {
                            Label("•  ", font, color, true)
                            line(v)
                        }
                    }
                is Block.OrderedList ->
                    b.items.forEachIndexed { i, v ->
                        Row {
                            Label("${b.startIndex + i}.  ", font, color, true)
                            line(v)
                        }
                    }
                is Block.Blockquote ->
                    Row(Modifier.height(IntrinsicSize.Min)) {
                        Box(
                            Modifier.fillMaxHeight().width(3.dp).background(paint.accent.copy(.45f))
                        )
                        Spacer(Modifier.width(9.dp))
                        line(b.content)
                    }
                is Block.Alert ->
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(11.dp))
                            .background(paint.accent.copy(.07f))
                            .padding(10.dp)
                    ) {
                        Label(b.type.title, 14, paint.accent, true)
                        line(b.content)
                    }
                is Block.Table ->
                    Column(
                        Modifier.horizontalScroll(rememberScrollState())
                            .clip(RoundedCornerShape(11.dp))
                            .background(paint.card)
                    ) {
                        (listOf(b.headers) + b.rows).forEachIndexed { index, cells ->
                            Row(
                                Modifier.background(
                                    if (index == 0) paint.accent.copy(.07f) else Color.Transparent
                                )
                            ) {
                                cells.forEach { cell ->
                                    Box(Modifier.width(144.dp).padding(9.dp)) {
                                        RichLine(cell, font - 2, paint.ink, index == 0, link)
                                    }
                                }
                            }
                            DividerLine()
                        }
                    }
                is Block.Details -> {
                    var expanded by remember { mutableStateOf(b.isOpen) }
                    Label(
                        (if (expanded) "⌄  " else "›  ") + b.summary,
                        font,
                        color,
                        true,
                        Modifier.clickable { expanded = !expanded }.padding(vertical = 3.dp),
                    )
                    if (expanded)
                        RichText(
                            b.content,
                            font,
                            color,
                            streaming,
                            depth + 1,
                            image,
                            selectCode,
                            link,
                        )
                }
                is Block.Image ->
                    if (image != null) image(b.url, b.alt)
                    else
                        Label(
                            b.alt.ifEmpty { "图片" },
                            font,
                            paint.blue,
                            modifier = Modifier.clickable { link(b.url) },
                        )
                is Block.AgentEmbed -> Label(b.src, font - 1, color)
                is Block.PluginCard -> Label(b.pluginId, font - 1, color)
                is Block.AutomationCard -> Label(b.sidecarId, font - 1, color)
                is Block.Carousel ->
                    b.slides.forEach {
                        if (!it.title.isNullOrBlank()) Label(it.title, font, color, bold = true)
                        RichText(
                            it.content,
                            font,
                            color,
                            streaming,
                            depth + 1,
                            image,
                            selectCode,
                            link,
                        )
                    }
            }
        }
    }
}
