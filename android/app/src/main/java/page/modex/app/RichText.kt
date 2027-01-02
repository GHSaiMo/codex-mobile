package page.modex.app

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckBox
import androidx.compose.material.icons.rounded.CheckBoxOutlineBlank
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.IndeterminateCheckBox
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Lightbulb
import androidx.compose.material.icons.rounded.PriorityHigh
import androidx.compose.material.icons.rounded.Report
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import page.modex.app.markdown.CodeSyntaxHighlighter
import page.modex.app.markdown.KaTeXRenderEngine
import page.modex.app.markdown.LaTeXDocumentConverter
import page.modex.app.markdown.LatexCodeBlockView
import page.modex.app.markdown.MarkdownAlertType
import page.modex.app.markdown.MarkdownBlock as Block
import page.modex.app.markdown.MarkdownParser
import page.modex.app.markdown.MathBlockView
import page.modex.app.markdown.MathSymbolProcessor
import page.modex.app.markdown.MermaidDiagramView
import page.modex.app.markdown.RenderedMathFormula
import page.modex.app.markdown.TableColumnAlignment
import page.modex.app.markdown.TaskCheckState
import page.modex.app.markdown.parseTaskListItem

// Kept for `Reply.kt` (`plainInline()`) and `InteractionTest.kt`.
internal val inline =
    Regex(
        """!?\[([^\]\n]{0,500})]\(([^)\n]{1,1800})\)|\x60([^\x60\n]+)\x60|\*\*([^*\n]+)\*\*|~~([^~\n]+)~~|\*([^*\n]+)\*|https?://[^\s<>，。；）]+"""
    )

private val RICH_INLINE_REGEX =
    Regex(
        """!?\[([^\]\n]{0,500})]\(([^)\n]{1,1800})\)|\x60([^\x60\n]+)\x60|\*\*\*([^*\n]+)\*\*\*|(?<![A-Za-z0-9_])___([^_\n]+)___(?![A-Za-z0-9_])|\*\*([^*\n]+)\*\*|(?<![A-Za-z0-9_])__([^_\n]+)__(?![A-Za-z0-9_])|~~([^~\n]+)~~|(?<!=)==(?![=\s])((?:[^=\n]|=(?!=))*?[^\s=])==(?!=)|\*([^*\n]+)\*|(?<![A-Za-z0-9_\\{}])_([^_\n{}]+)_(?![A-Za-z0-9_{])|<(https?://[^<>\s]+)>|https?://[^\s<>，。；）]+"""
    )

private val HTML_BR_REGEX = Regex("""<br\s*/?>""", RegexOption.IGNORE_CASE)
private val UNSAFE_LINK_SCHEME_REGEX =
    Regex("""^\s*(?:javascript|vbscript|data|intent):""", RegexOption.IGNORE_CASE)
private val CODE_LANG_WHITESPACE_REGEX = Regex("""\s+""")
private val INLINE_MATH_TOKEN_REGEX = Regex("""\uE020M(\d+)\uE021""")

internal data class InlineMathLayoutMetrics(
    val placeholderWidthDp: Float,
    val placeholderHeightDp: Float,
    val padTopDp: Float,
    val padBottomDp: Float,
)

/**
 * Computes Compose [InlineTextContent] placeholder dimensions and asymmetric vertical padding so
 * rendered KaTeX math aligns with surrounding CJK/Latin baselines under
 * [PlaceholderVerticalAlign.TextCenter] and never clips past narrow mobile viewports.
 */
internal fun computeInlineMathLayout(
    widthDp: Float,
    heightDp: Float,
    baselineFromBottomDp: Float,
    bodyFontSizeDp: Float,
    maxWidthDp: Float?,
): InlineMathLayoutMetrics {
    val safeW = widthDp.coerceAtLeast(1f)
    val safeH = heightDp.coerceAtLeast(1f)
    val safeBase = baselineFromBottomDp.coerceIn(0f, safeH)
    val scale =
        if (maxWidthDp != null && maxWidthDp > 24f && safeW > maxWidthDp) {
            (maxWidthDp / safeW).coerceIn(0.35f, 1f)
        } else {
            1f
        }
    val scaledW = safeW * scale
    val scaledH = safeH * scale
    val descent = safeBase * scale
    val ascent = (scaledH - descent).coerceAtLeast(0f)
    val textMidAboveBaseline = bodyFontSizeDp * 0.32f
    val rawDelta = 2f * textMidAboveBaseline + descent - ascent
    val maxShift = minOf(scaledH * 0.45f, 10f)
    val delta = rawDelta.coerceIn(-maxShift, maxShift)
    val breathing = if (scaledH > bodyFontSizeDp * 1.35f) 1.5f else 0f
    val padTop = (if (delta > 0f) delta else 0f) + breathing
    val padBottom = (if (delta < 0f) -delta else 0f) + breathing
    return InlineMathLayoutMetrics(
        placeholderWidthDp = scaledW,
        placeholderHeightDp = scaledH + padTop + padBottom,
        padTopDp = padTop,
        padBottomDp = padBottom,
    )
}

private fun splitInlineCodeSpans(text: String): List<Pair<String, Boolean>> {
    if (!text.contains('`')) return listOf(text to false)
    val out = ArrayList<Pair<String, Boolean>>()
    val n = text.length
    var cursor = 0
    var i = 0
    while (i < n) {
        if (text[i] == '`') {
            var ticks = 0
            while (i + ticks < n && text[i + ticks] == '`') ticks++
            var j = i + ticks
            var closeIdx = -1
            while (j < n) {
                if (text[j] == '`') {
                    var run = 0
                    while (j + run < n && text[j + run] == '`') run++
                    if (run == ticks) {
                        closeIdx = j + run
                        break
                    }
                    j += run
                } else {
                    j++
                }
            }
            if (closeIdx != -1) {
                if (i > cursor) out.add(text.substring(cursor, i) to false)
                out.add(text.substring(i, closeIdx) to true)
                cursor = closeIdx
                i = closeIdx
                continue
            }
            i += ticks
        } else {
            i++
        }
    }
    if (cursor < n) out.add(text.substring(cursor) to false)
    return out
}

private data class ExtractedInlineMath(
    val token: String,
    val latex: String,
    val isDisplay: Boolean,
    val fallback: String,
)

private data class RichLineRenderResult(
    val annotated: AnnotatedString,
    val inlineContent: Map<String, InlineTextContent>,
)

@Composable
private fun RichLine(
    text: String,
    font: Int,
    color: Color,
    strong: Boolean,
    link: (String) -> Unit,
    maxInlineWidthDp: Float? = null,
    textAlign: TextAlign = TextAlign.Start,
) {
    val c = paint
    val context = LocalContext.current
    val density = LocalDensity.current
    val bodyScale = LocalFontScale.current.coerceIn(0.75f, 1.5f)
    val scaledFontSp = (font * bodyScale).coerceIn(10f, 36f)
    val effectiveSystemFontScale = density.fontScale.coerceIn(0.75f, 1.8f)
    val mathFontSizeDp = scaledFontSp * effectiveSystemFontScale
    val current by rememberUpdatedState(link)

    // Fast-path: zero overhead when no `$...$` / `\(...\)` / `\[...\]` inline math is present.
    val complexFormulas = remember(text) { MathSymbolProcessor.complexInlineFormulas(text) }

    var inlineMathMap by
        remember(text, mathFontSizeDp, c.dark) {
            val initial: Map<String, RenderedMathFormula> =
                if (complexFormulas.isEmpty()) {
                    emptyMap()
                } else {
                    buildMap {
                        for ((latex, isDisplay) in complexFormulas) {
                            val hit =
                                KaTeXRenderEngine.cached(
                                    latex = latex,
                                    displayMode = isDisplay,
                                    fontSizeSp = mathFontSizeDp,
                                    isDark = c.dark,
                                )
                            if (hit != null) {
                                put(
                                    KaTeXRenderEngine.cacheKey(
                                        latex,
                                        isDisplay,
                                        mathFontSizeDp,
                                        c.dark,
                                    ),
                                    hit,
                                )
                            }
                        }
                    }
                }
            mutableStateOf(initial)
        }

    if (complexFormulas.isNotEmpty()) {
        LaunchedEffect(text, mathFontSizeDp, c.dark) {
            val updated = inlineMathMap.toMutableMap()
            val uncached = LinkedHashMap<String, Pair<String, Boolean>>()
            var changed = false
            for ((latex, isDisplay) in complexFormulas) {
                val key = KaTeXRenderEngine.cacheKey(latex, isDisplay, mathFontSizeDp, c.dark)
                if (updated.containsKey(key) || uncached.containsKey(key)) continue
                val hit =
                    KaTeXRenderEngine.cached(
                        latex = latex,
                        displayMode = isDisplay,
                        fontSizeSp = mathFontSizeDp,
                        isDark = c.dark,
                    )
                if (hit != null) {
                    updated[key] = hit
                    changed = true
                } else {
                    uncached[key] = latex to isDisplay
                }
            }
            if (uncached.isNotEmpty()) {
                val diskHits =
                    KaTeXRenderEngine.loadFromDiskCacheBatch(
                        context = context,
                        items = uncached.values.toList(),
                        fontSizeSp = mathFontSizeDp,
                        isDark = c.dark,
                    )
                if (diskHits.isNotEmpty()) {
                    for ((key, formula) in diskHits) {
                        updated[key] = formula
                        uncached.remove(key)
                        changed = true
                    }
                }
            }
            if (changed) {
                inlineMathMap = updated.toMap()
            }
            if (uncached.isEmpty()) return@LaunchedEffect

            val renderedBatch = coroutineScope {
                uncached.entries
                    .map { (key, item) ->
                        async {
                            key to
                                KaTeXRenderEngine.render(
                                    context = context,
                                    latex = item.first,
                                    displayMode = item.second,
                                    fontSizeSp = mathFontSizeDp,
                                    density = density.density,
                                    isDark = c.dark,
                                )
                        }
                    }
                    .awaitAll()
            }
            var newlyRendered = false
            for ((key, rendered) in renderedBatch) {
                if (rendered != null) {
                    updated[key] = rendered
                    newlyRendered = true
                }
            }
            if (newlyRendered) {
                inlineMathMap = updated.toMap()
            }
        }
    }

    val effectiveAvailWidthDp =
        if (inlineMathMap.isEmpty()) {
            null
        } else {
            maxInlineWidthDp
                ?: (LocalConfiguration.current.screenWidthDp - 44).coerceAtLeast(160).toFloat()
        }

    val renderResult =
        remember(
            text,
            c,
            color,
            scaledFontSp,
            mathFontSizeDp,
            inlineMathMap,
            effectiveSystemFontScale,
            effectiveAvailWidthDp,
        ) {
            buildRichLineRenderResult(
                rawText = text,
                c = c,
                textColor = color,
                scaledFontSp = scaledFontSp,
                mathFontSizeDp = mathFontSizeDp,
                systemFontScale = effectiveSystemFontScale,
                maxInlineWidthDp = effectiveAvailWidthDp,
                inlineMathImages = inlineMathMap,
                onLinkClick = { path -> current(path) },
            )
        }

    Text(
        text = renderResult.annotated,
        color = color,
        fontSize = scaledFontSp.sp,
        lineHeight = (scaledFontSp * 1.48f).sp,
        fontWeight = if (strong) FontWeight.Bold else FontWeight.Normal,
        textAlign = textAlign,
        inlineContent = renderResult.inlineContent,
    )
}

private fun buildRichLineRenderResult(
    rawText: String,
    c: Palette,
    textColor: Color,
    scaledFontSp: Float,
    mathFontSizeDp: Float,
    systemFontScale: Float,
    maxInlineWidthDp: Float?,
    inlineMathImages: Map<String, RenderedMathFormula>,
    onLinkClick: (String) -> Unit,
): RichLineRenderResult {
    val extractedMath = ArrayList<ExtractedInlineMath>()
    val withMathTokens =
        if (rawText.contains('$') || rawText.contains("\\(") || rawText.contains("\\[")) {
            val segments = MathSymbolProcessor.splitInlineMathPreservingCodeSpans(rawText)
            val sb = StringBuilder(rawText.length)
            for (seg in segments) {
                when (seg) {
                    is MathSymbolProcessor.InlineMathSegment.Text -> {
                        val s = seg.value
                        if (s.contains('\\')) {
                            for ((content, isCode) in splitInlineCodeSpans(s)) {
                                sb.append(
                                    if (isCode) content
                                    else MathSymbolProcessor.processBareLatex(content)
                                )
                            }
                        } else {
                            sb.append(s)
                        }
                    }
                    is MathSymbolProcessor.InlineMathSegment.Math -> {
                        val chunks = MathSymbolProcessor.inlineKaTeXChunks(seg.latex, seg.isDisplay)
                        chunks.forEachIndexed { chunkIdx, chunk ->
                            if (chunkIdx > 0) sb.append('\u200B')
                            val token = "\uE020M${extractedMath.size}\uE021"
                            extractedMath.add(
                                ExtractedInlineMath(
                                    token = token,
                                    latex = chunk.renderLatex,
                                    isDisplay = chunk.isDisplay,
                                    fallback = chunk.fallbackText,
                                )
                            )
                            sb.append(token)
                        }
                    }
                }
            }
            sb.toString()
        } else if (rawText.contains('\\')) {
            val sb = StringBuilder(rawText.length)
            for ((content, isCode) in splitInlineCodeSpans(rawText)) {
                sb.append(if (isCode) content else MathSymbolProcessor.processBareLatex(content))
            }
            sb.toString()
        } else {
            rawText
        }

    val normalizedText =
        if (withMathTokens.contains("<br", ignoreCase = true)) {
            HTML_BR_REGEX.replace(withMathTokens, "\n")
        } else {
            withMathTokens
        }

    val safeFontScale = systemFontScale.coerceAtLeast(0.5f)
    val inlineCodeColor = if (c.dark) Color(0xFFFBBF24) else Color(0xFFB45309) // Warm Amber
    val inlineCodeBg = if (c.dark) Color(0x22FBBF24) else Color(0x16D97706)
    val highlightBg = if (c.dark) Color(0x3DFBBF24) else Color(0x4DFDE68A)
    val inlineContentMap = LinkedHashMap<String, InlineTextContent>()
    var mathInlineIdx = 0

    fun expandMathToPlain(s: String): String {
        if (extractedMath.isEmpty() || !s.contains('\uE020')) return s
        return INLINE_MATH_TOKEN_REGEX.replace(s) { m ->
            val idx = m.groupValues[1].toIntOrNull() ?: return@replace m.value
            extractedMath.getOrNull(idx)?.fallback ?: m.value
        }
    }

    fun AnnotatedString.Builder.appendTextWithInlineMath(segment: String) {
        if (segment.isEmpty()) return
        if (extractedMath.isEmpty() || !segment.contains('\uE020')) {
            append(segment)
            return
        }
        var cursor = 0
        for (m in INLINE_MATH_TOKEN_REGEX.findAll(segment)) {
            val r = m.range
            if (r.first > cursor) {
                append(segment.substring(cursor, r.first))
            }
            val idx = m.groupValues[1].toIntOrNull()
            val item = idx?.let { extractedMath.getOrNull(it) }
            if (item != null) {
                val shouldUseRich =
                    item.isDisplay || MathSymbolProcessor.shouldRenderInlineKaTeX(item.latex)
                val formula =
                    if (shouldUseRich) {
                        val key =
                            KaTeXRenderEngine.cacheKey(
                                item.latex,
                                item.isDisplay,
                                mathFontSizeDp,
                                c.dark,
                            )
                        inlineMathImages[key]
                            ?: KaTeXRenderEngine.cached(
                                item.latex,
                                item.isDisplay,
                                mathFontSizeDp,
                                c.dark,
                            )
                    } else {
                        null
                    }
                if (formula != null) {
                    val inlineId = "math_${mathInlineIdx++}"
                    appendInlineContent(id = inlineId, alternateText = item.fallback.ifEmpty { " " })
                    val tintFilter = if (formula.isMonochrome) ColorFilter.tint(textColor) else null
                    val layout =
                        computeInlineMathLayout(
                            widthDp = formula.widthDp,
                            heightDp = formula.heightDp,
                            baselineFromBottomDp = formula.baselineFromBottomDp,
                            bodyFontSizeDp = mathFontSizeDp,
                            maxWidthDp = maxInlineWidthDp,
                        )
                    inlineContentMap[inlineId] =
                        InlineTextContent(
                            placeholder =
                                Placeholder(
                                    width = (layout.placeholderWidthDp / safeFontScale).sp,
                                    height = (layout.placeholderHeightDp / safeFontScale).sp,
                                    placeholderVerticalAlign = PlaceholderVerticalAlign.TextCenter,
                                )
                        ) {
                            Box(
                                modifier =
                                    Modifier.fillMaxSize()
                                        .padding(
                                            top = layout.padTopDp.dp,
                                            bottom = layout.padBottomDp.dp,
                                        ),
                                contentAlignment = Alignment.Center,
                            ) {
                                Image(
                                    bitmap = formula.imageBitmap,
                                    contentDescription = item.fallback,
                                    contentScale = ContentScale.Fit,
                                    colorFilter = tintFilter,
                                    modifier = Modifier.fillMaxSize(),
                                )
                            }
                        }
                } else {
                    append(item.fallback)
                }
            } else {
                append(m.value)
            }
            cursor = r.last + 1
        }
        if (cursor < segment.length) {
            append(segment.substring(cursor))
        }
    }

    val annotated = buildAnnotatedString {
        var end = 0
        for (part in RICH_INLINE_REGEX.findAll(normalizedText)) {
            if (part.range.first > end) {
                appendTextWithInlineMath(normalizedText.substring(end, part.range.first))
            }
            val groups = part.groupValues
            val linkLabel = groups[1]
            val linkDest = groups[2]
            val codeSpan = groups[3]
            val boldItalic = groups[4].ifEmpty { groups[5] }
            val bold = groups[6].ifEmpty { groups[7] }
            val strike = groups[8]
            val highlight = groups[9]
            val italic = groups[10].ifEmpty { groups[11] }
            val angleUrl = groups[12]

            when {
                codeSpan.isNotEmpty() ->
                    withStyle(
                        SpanStyle(
                            fontFamily = FontFamily.Monospace,
                            fontSize = (scaledFontSp * 0.89f).sp,
                            background = inlineCodeBg,
                            color = inlineCodeColor,
                        )
                    ) {
                        append(codeSpan)
                    }
                boldItalic.isNotEmpty() ->
                    withStyle(
                        SpanStyle(fontWeight = FontWeight.Bold, fontStyle = FontStyle.Italic)
                    ) {
                        appendTextWithInlineMath(boldItalic)
                    }
                bold.isNotEmpty() ->
                    withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                        appendTextWithInlineMath(bold)
                    }
                strike.isNotEmpty() ->
                    withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) {
                        appendTextWithInlineMath(strike)
                    }
                highlight.isNotEmpty() ->
                    withStyle(SpanStyle(background = highlightBg)) {
                        appendTextWithInlineMath(highlight)
                    }
                italic.isNotEmpty() ->
                    withStyle(SpanStyle(fontStyle = FontStyle.Italic)) {
                        appendTextWithInlineMath(italic)
                    }
                else -> {
                    val rawPath =
                        when {
                            linkDest.isNotBlank() -> linkDest
                            angleUrl.isNotBlank() -> angleUrl
                            else -> part.value
                        }.removeSurrounding("<", ">")
                    val display =
                        when {
                            linkLabel.isNotBlank() -> expandMathToPlain(linkLabel)
                            angleUrl.isNotBlank() -> angleUrl
                            else -> rawPath
                        }
                    if (UNSAFE_LINK_SCHEME_REGEX.containsMatchIn(rawPath)) {
                        append(display)
                    } else {
                        val linkAnn =
                            LinkAnnotation.Clickable(
                                rawPath,
                                TextLinkStyles(
                                    SpanStyle(
                                        color = c.blue,
                                        textDecoration = TextDecoration.Underline,
                                    )
                                ),
                            ) {
                                onLinkClick(rawPath)
                            }
                        withLink(linkAnn) { append(display) }
                    }
                }
            }
            end = part.range.last + 1
        }
        if (end < normalizedText.length) {
            appendTextWithInlineMath(normalizedText.substring(end))
        }
    }

    return RichLineRenderResult(
        annotated = annotated,
        inlineContent = if (inlineContentMap.isEmpty()) emptyMap() else inlineContentMap,
    )
}

@Composable
fun MonoBox(
    code: String,
    language: String = "",
    selectable: Boolean = true,
    streaming: Boolean = false,
) {
    val c = paint
    val ctx = LocalContext.current
    val bodyScale = LocalFontScale.current.coerceIn(0.75f, 1.5f)
    val langStyle =
        remember(language, c.dark) { CodeSyntaxHighlighter.resolveLanguageStyle(language, c.dark) }
    val headerLabel = langStyle.displayName.ifBlank { "代码".loc }
    var copied by remember { mutableStateOf(false) }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1800L)
            copied = false
        }
    }

    val trimmedCode = remember(code) { code.trimEnd() }
    val syncHighlighted =
        remember(trimmedCode, language, c.dark, streaming) {
            CodeSyntaxHighlighter.cachedHighlight(trimmedCode, language, c.dark)
                ?: if (
                    !streaming &&
                        trimmedCode.length < CodeSyntaxHighlighter.ASYNC_HIGHLIGHT_CHAR_THRESHOLD
                ) {
                    CodeSyntaxHighlighter.highlight(
                        code = trimmedCode,
                        language = language,
                        isDark = c.dark,
                        cacheResult = true,
                    )
                } else {
                    null
                }
        }
    var asyncHighlighted by
        remember(language, c.dark) { mutableStateOf<AnnotatedString?>(syncHighlighted) }
    LaunchedEffect(trimmedCode, language, c.dark, streaming) {
        if (syncHighlighted != null) {
            asyncHighlighted = syncHighlighted
            return@LaunchedEffect
        }
        if (streaming) delay(120L)
        asyncHighlighted =
            withContext(Dispatchers.Default) {
                CodeSyntaxHighlighter.highlight(
                    code = trimmedCode,
                    language = language,
                    isDark = c.dark,
                    cacheResult = !streaming,
                )
            }
    }
    val highlighted =
        syncHighlighted
            ?: run {
                val prev = asyncHighlighted
                when {
                    prev != null && prev.text == trimmedCode -> prev
                    prev != null && prev.text.isNotEmpty() && trimmedCode.startsWith(prev.text) ->
                        remember(prev, trimmedCode) {
                            buildAnnotatedString {
                                append(prev)
                                append(trimmedCode.substring(prev.text.length))
                            }
                        }
                    else -> remember(trimmedCode) { AnnotatedString(trimmedCode) }
                }
            }

    val shape = RoundedCornerShape(12.dp)
    Column(
        Modifier.fillMaxWidth()
            .clip(shape)
            .background(c.card)
            .border(0.7.dp, c.line, shape)
    ) {
        DisableSelection {
            Row(
                Modifier.fillMaxWidth()
                    .background(c.soft.copy(alpha = 0.7f))
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    Box(Modifier.size(7.dp).clip(CircleShape).background(langStyle.color))
                    Icon(
                        imageVector = langStyle.icon,
                        contentDescription = null,
                        tint = langStyle.color,
                        modifier = Modifier.size(13.dp),
                    )
                    Text(
                        text = headerLabel,
                        color = langStyle.color,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        maxLines = 1,
                    )
                }

                Row(
                    modifier =
                        Modifier.clip(RoundedCornerShape(6.dp))
                            .clickable {
                                ctx.copyText(code)
                                copied = true
                            }
                            .padding(horizontal = 6.dp, vertical = 3.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Icon(
                        imageVector = if (copied) RI.Check else RI.ContentCopy,
                        contentDescription = "复制代码".loc,
                        tint = if (copied) c.accent else c.sub,
                        modifier = Modifier.size(13.dp),
                    )
                    Text(
                        text = if (copied) "已复制".loc else "复制".loc,
                        color = if (copied) c.accent else c.sub,
                        fontSize = 11.sp,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
            }
        }
        HorizontalDivider(color = c.line.copy(alpha = 0.55f), thickness = 0.5.dp)
        val content: @Composable () -> Unit = {
            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                Box(
                    Modifier.fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 12.dp, vertical = 11.dp)
                ) {
                    Text(
                        text = highlighted,
                        color = c.ink,
                        fontSize = (12.5f * bodyScale).sp,
                        fontFamily = FontFamily.Monospace,
                        lineHeight = (18.5f * bodyScale).sp,
                    )
                }
            }
        }
        // The chat bubble owns long press and exposes selection in its menu.
        if (selectable) SelectionContainer(content = content) else content()
    }
}

@Composable
private fun TaskCheckIcon(state: TaskCheckState, bodyScale: Float) {
    val c = paint
    val (icon, tint, desc) =
        when (state) {
            TaskCheckState.CHECKED -> Triple(RI.CheckBox, c.green, "已完成".loc)
            TaskCheckState.UNCHECKED -> Triple(RI.CheckBoxOutlineBlank, c.muted, "未完成".loc)
            TaskCheckState.IN_PROGRESS -> Triple(RI.IndeterminateCheckBox, c.amber, "进行中".loc)
        }
    Icon(
        imageVector = icon,
        contentDescription = desc,
        tint = tint,
        modifier = Modifier.padding(top = (2.5f * bodyScale).dp).size((17f * bodyScale).dp),
    )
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
    val c = paint
    val bodyScale = LocalFontScale.current.coerceIn(0.75f, 1.5f)
    if (depth > 3 || text.length > 160000) {
        Text(
            text = text,
            color = color,
            fontSize = (font * bodyScale).sp,
            lineHeight = (font * bodyScale * 1.45f).sp,
        )
        return
    }
    val stream = remember(streaming) { if (streaming) MarkdownParser.Stream() else null }
    val cachedInitial =
        remember(text, streaming) {
            if (!streaming) MarkdownParser.peekParsedCache(text) else null
        }
    val parsedEntry by
        produceState<Pair<String, List<Block>?>?>(
            initialValue = cachedInitial?.let { text to it },
            key1 = text,
            key2 = streaming,
        ) {
            if (cachedInitial != null) {
                value = text to cachedInitial
                return@produceState
            }
            val parsed =
                withContext(Dispatchers.Default) {
                    runCatching { MarkdownParser.parse(text, stream) }.getOrNull()
                }
            value = text to parsed
        }

    val densityPx = LocalDensity.current.density
    var measuredWidthDp by remember { mutableStateOf<Float?>(null) }

    @Composable
    fun line(
        v: String,
        size: Int = font,
        bold: Boolean = false,
        maxWidthDp: Float? = measuredWidthDp,
        align: TextAlign = TextAlign.Start,
    ) = RichLine(v, size, color, bold, link, maxInlineWidthDp = maxWidthDp, textAlign = align)

    val blocks =
        cachedInitial ?: parsedEntry?.takeIf { streaming || it.first == text }?.second
    Column(
        modifier =
            Modifier.fillMaxWidth().onSizeChanged { sz ->
                if (sz.width > 0 && densityPx > 0f) {
                    val dpW = sz.width / densityPx
                    val prev = measuredWidthDp
                    if (prev == null || abs(prev - dpW) > 1f) {
                        measuredWidthDp = dpW
                    }
                }
            },
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (blocks.isNullOrEmpty()) {
            line(text)
            return@Column
        }
        val lastBlock = blocks.lastOrNull()
        for (b in blocks) key(b.id) {
            val isTrailingStreaming = streaming && b === lastBlock
            when (b) {
                is Block.Heading -> line(b.text, font + (6 - b.level).coerceIn(1, 5), true)
                is Block.Paragraph -> line(b.text)
                is Block.CodeBlock -> {
                    val primaryLang =
                        remember(b.lang) {
                            b.lang
                                .trim()
                                .split(CODE_LANG_WHITESPACE_REGEX)
                                .firstOrNull()
                                ?.lowercase()
                                .orEmpty()
                        }
                    when (primaryLang) {
                        "mermaid",
                        "diagram" -> {
                            if (!b.isClosed || isTrailingStreaming) {
                                MonoBox(b.code, b.lang, selectCode, streaming = true)
                            } else {
                                MermaidDiagramView(code = b.code, selectable = selectCode)
                            }
                        }
                        "math",
                        "katex" -> {
                            val cls =
                                remember(b.code) {
                                    LaTeXDocumentConverter.classifyLatexCodeBlock(b.code)
                                }
                            when (cls) {
                                is LaTeXDocumentConverter.LatexCodeBlockKind.PureFormula ->
                                    MathBlockView(latex = cls.latex, font = font, color = color)
                                is LaTeXDocumentConverter.LatexCodeBlockKind.DocumentWithMath ->
                                    LatexCodeBlockView(
                                        lang = primaryLang,
                                        code = b.code,
                                        kind = cls,
                                        font = font,
                                        color = color,
                                        selectable = selectCode,
                                        depth = depth,
                                        image = image,
                                        link = link,
                                    )
                                LaTeXDocumentConverter.LatexCodeBlockKind.PlainCode ->
                                    MonoBox(b.code, b.lang, selectCode, streaming = isTrailingStreaming)
                            }
                        }
                        "latex",
                        "tex" -> {
                            val cls =
                                remember(b.code) {
                                    LaTeXDocumentConverter.classifyLatexCodeBlock(b.code)
                                }
                            when (cls) {
                                is LaTeXDocumentConverter.LatexCodeBlockKind.PureFormula,
                                is LaTeXDocumentConverter.LatexCodeBlockKind.DocumentWithMath ->
                                    LatexCodeBlockView(
                                        lang = primaryLang,
                                        code = b.code,
                                        kind = cls,
                                        font = font,
                                        color = color,
                                        selectable = selectCode,
                                        depth = depth,
                                        image = image,
                                        link = link,
                                    )
                                LaTeXDocumentConverter.LatexCodeBlockKind.PlainCode ->
                                    MonoBox(b.code, b.lang, selectCode, streaming = isTrailingStreaming)
                            }
                        }
                        else -> MonoBox(b.code, b.lang, selectCode, streaming = isTrailingStreaming)
                    }
                }
                is Block.MathBlock -> MathBlockView(latex = b.latex, font = font, color = color)
                is Block.Divider -> DividerLine()
                is Block.Frontmatter -> {
                    var expanded by remember(b.id) { mutableStateOf(false) }
                    val shape = RoundedCornerShape(10.dp)
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(shape)
                            .background(c.soft.copy(alpha = 0.65f))
                            .border(0.6.dp, c.line, shape)
                            .animateContentSize()
                    ) {
                        DisableSelection {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clickable { expanded = !expanded }
                                    .padding(horizontal = 11.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Icon(
                                    imageVector = RI.Description,
                                    contentDescription = null,
                                    tint = c.teal,
                                    modifier = Modifier.size(14.dp),
                                )
                                Text(
                                    text = "文档属性 · %d 行".loc(b.lineCount),
                                    color = c.sub,
                                    fontSize = (12f * bodyScale).sp,
                                    fontWeight = FontWeight.Medium,
                                    modifier = Modifier.weight(1f),
                                )
                                Icon(
                                    imageVector = if (expanded) RI.ExpandLess else RI.ExpandMore,
                                    contentDescription =
                                        if (expanded) "收起".loc else "展开".loc,
                                    tint = c.muted,
                                    modifier = Modifier.size(16.dp),
                                )
                            }
                        }
                        if (expanded) {
                            Box(Modifier.padding(start = 8.dp, end = 8.dp, bottom = 8.dp)) {
                                MonoBox(b.rawContent, "yaml", selectCode)
                            }
                        }
                    }
                }
                is Block.BulletList ->
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        b.items.forEachIndexed { i, v ->
                            val indent = (b.indents.getOrNull(i) ?: 0).coerceIn(0, 4)
                            val task = remember(v) { parseTaskListItem(v) }
                            val startPad = (indent * 14f * bodyScale).dp
                            val itemMaxW =
                                measuredWidthDp?.let {
                                    (it - indent * 14f * bodyScale - 24f).coerceAtLeast(120f)
                                }
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(start = startPad),
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                DisableSelection {
                                    if (task.state != null) {
                                        TaskCheckIcon(task.state, bodyScale)
                                    } else {
                                        val glyph =
                                            when (indent) {
                                                0 -> "•"
                                                1 -> "◦"
                                                else -> "▪"
                                            }
                                        Text(
                                            text = glyph,
                                            color = color.copy(alpha = 0.8f),
                                            fontSize = (font * bodyScale).sp,
                                            fontWeight = FontWeight.Bold,
                                            lineHeight = (font * bodyScale * 1.48f).sp,
                                        )
                                    }
                                }
                                Box(Modifier.weight(1f)) {
                                    line(task.content, maxWidthDp = itemMaxW)
                                }
                            }
                        }
                    }
                is Block.OrderedList ->
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        b.items.forEachIndexed { i, v ->
                            val task = remember(v) { parseTaskListItem(v) }
                            val itemMaxW =
                                measuredWidthDp?.let { (it - 30f).coerceAtLeast(120f) }
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                DisableSelection {
                                    Text(
                                        text = "${b.startIndex + i}.",
                                        color = color.copy(alpha = 0.75f),
                                        fontSize = ((font - 1).coerceAtLeast(12) * bodyScale).sp,
                                        fontWeight = FontWeight.SemiBold,
                                        fontFamily = FontFamily.Monospace,
                                        lineHeight = (font * bodyScale * 1.48f).sp,
                                    )
                                    if (task.state != null) {
                                        TaskCheckIcon(task.state, bodyScale)
                                    }
                                }
                                Box(Modifier.weight(1f)) {
                                    line(task.content, maxWidthDp = itemMaxW)
                                }
                            }
                        }
                    }
                is Block.Blockquote -> {
                    val shape = RoundedCornerShape(10.dp)
                    Row(
                        Modifier.fillMaxWidth()
                            .height(IntrinsicSize.Min)
                            .clip(shape)
                            .background(c.soft.copy(alpha = 0.55f))
                    ) {
                        Box(Modifier.fillMaxHeight().width(3.5.dp).background(c.accent.copy(0.55f)))
                        Box(Modifier.weight(1f).padding(horizontal = 11.dp, vertical = 8.dp)) {
                            RichText(
                                text = b.content,
                                font = font,
                                color = color,
                                streaming = streaming,
                                depth = depth + 1,
                                image = image,
                                selectCode = selectCode,
                                link = link,
                            )
                        }
                    }
                }
                is Block.Alert -> {
                    val (alertColor, alertIcon) =
                        when (b.type) {
                            MarkdownAlertType.NOTE -> c.blue to RI.Info
                            MarkdownAlertType.TIP -> c.green to RI.Lightbulb
                            MarkdownAlertType.IMPORTANT -> c.accent to RI.PriorityHigh
                            MarkdownAlertType.WARNING -> c.amber to RI.Warning
                            MarkdownAlertType.CAUTION -> c.red to RI.Report
                        }
                    val shape = RoundedCornerShape(11.dp)
                    Row(
                        Modifier.fillMaxWidth()
                            .height(IntrinsicSize.Min)
                            .clip(shape)
                            .background(alertColor.copy(alpha = 0.09f))
                    ) {
                        Box(Modifier.fillMaxHeight().width(3.5.dp).background(alertColor))
                        Column(
                            Modifier.weight(1f).padding(horizontal = 11.dp, vertical = 9.dp),
                            verticalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            DisableSelection {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Icon(
                                        imageVector = alertIcon,
                                        contentDescription = null,
                                        tint = alertColor,
                                        modifier = Modifier.size(15.dp),
                                    )
                                    Text(
                                        text = b.type.localizedTitle,
                                        color = alertColor,
                                        fontSize = (13f * bodyScale).sp,
                                        fontWeight = FontWeight.Bold,
                                    )
                                }
                            }
                            if (b.content.isNotBlank()) {
                                RichText(
                                    text = b.content,
                                    font = font,
                                    color = color,
                                    streaming = streaming,
                                    depth = depth + 1,
                                    image = image,
                                    selectCode = selectCode,
                                    link = link,
                                )
                            }
                        }
                    }
                }
                is Block.Table -> {
                    val shape = RoundedCornerShape(11.dp)
                    val colCount =
                        maxOf(b.headers.size, b.rows.maxOfOrNull { it.size } ?: 0).coerceAtLeast(1)
                    Column(
                        Modifier.horizontalScroll(rememberScrollState())
                            .clip(shape)
                            .background(c.card)
                            .border(0.7.dp, c.line, shape)
                    ) {
                        (listOf(b.headers) + b.rows).forEachIndexed { rowIdx, cells ->
                            val rowBg =
                                when {
                                    rowIdx == 0 -> c.soft.copy(alpha = 0.85f)
                                    rowIdx % 2 == 0 -> c.soft.copy(alpha = 0.3f)
                                    else -> Color.Transparent
                                }
                            Row(Modifier.background(rowBg)) {
                                for (colIdx in 0 until colCount) {
                                    val cell = cells.getOrNull(colIdx).orEmpty()
                                    val align =
                                        b.alignments.getOrNull(colIdx)
                                            ?: TableColumnAlignment.LEADING
                                    val boxAlign =
                                        when (align) {
                                            TableColumnAlignment.LEADING -> Alignment.CenterStart
                                            TableColumnAlignment.CENTER -> Alignment.Center
                                            TableColumnAlignment.TRAILING -> Alignment.CenterEnd
                                        }
                                    val textAlign =
                                        when (align) {
                                            TableColumnAlignment.LEADING -> TextAlign.Start
                                            TableColumnAlignment.CENTER -> TextAlign.Center
                                            TableColumnAlignment.TRAILING -> TextAlign.End
                                        }
                                    Box(
                                        Modifier.width(148.dp)
                                            .padding(horizontal = 10.dp, vertical = 8.dp),
                                        contentAlignment = boxAlign,
                                    ) {
                                        RichLine(
                                            text = cell,
                                            font = (font - 2).coerceAtLeast(12),
                                            color = c.ink,
                                            strong = rowIdx == 0,
                                            link = link,
                                            maxInlineWidthDp = 128f,
                                            textAlign = textAlign,
                                        )
                                    }
                                }
                            }
                            if (rowIdx < b.rows.size) {
                                HorizontalDivider(
                                    color = c.line.copy(alpha = 0.5f),
                                    thickness = 0.5.dp,
                                )
                            }
                        }
                    }
                }
                is Block.Details -> {
                    var expanded by remember(b.id) { mutableStateOf(b.isOpen) }
                    val shape = RoundedCornerShape(10.dp)
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(shape)
                            .background(c.soft.copy(alpha = 0.45f))
                            .border(0.6.dp, c.line, shape)
                            .animateContentSize()
                    ) {
                        DisableSelection {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clickable { expanded = !expanded }
                                    .padding(horizontal = 11.dp, vertical = 9.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Icon(
                                    imageVector = if (expanded) RI.ExpandMore else RI.ChevronRight,
                                    contentDescription =
                                        if (expanded) "收起".loc else "展开".loc,
                                    tint = c.accent,
                                    modifier = Modifier.size(18.dp),
                                )
                                Box(Modifier.weight(1f)) {
                                    line(b.summary.ifBlank { "详细信息".loc }, bold = true)
                                }
                            }
                        }
                        if (expanded && b.content.isNotBlank()) {
                            HorizontalDivider(
                                color = c.line.copy(alpha = 0.45f),
                                thickness = 0.5.dp,
                            )
                            Box(Modifier.padding(horizontal = 11.dp, vertical = 9.dp)) {
                                RichText(
                                    text = b.content,
                                    font = font,
                                    color = color,
                                    streaming = streaming,
                                    depth = depth + 1,
                                    image = image,
                                    selectCode = selectCode,
                                    link = link,
                                )
                            }
                        }
                    }
                }
                is Block.Image ->
                    if (image != null) image(b.url, b.alt)
                    else
                        Text(
                            text = b.alt.ifEmpty { "图片".loc },
                            color = c.blue,
                            fontSize = (font * bodyScale).sp,
                            modifier = Modifier.clickable { link(b.url) },
                        )
                is Block.AgentEmbed ->
                    Text(
                        text = b.src,
                        color = color,
                        fontSize = ((font - 1).coerceAtLeast(12) * bodyScale).sp,
                    )
                is Block.PluginCard ->
                    Text(
                        text = b.pluginId,
                        color = color,
                        fontSize = ((font - 1).coerceAtLeast(12) * bodyScale).sp,
                    )
                is Block.AutomationCard ->
                    Text(
                        text = b.sidecarId,
                        color = color,
                        fontSize = ((font - 1).coerceAtLeast(12) * bodyScale).sp,
                    )
                is Block.Carousel -> {
                    var slideIdx by remember(b.id) { mutableIntStateOf(0) }
                    val safeIdx = slideIdx.coerceIn(0, (b.slides.size - 1).coerceAtLeast(0))
                    val slide = b.slides.getOrNull(safeIdx)
                    if (slide != null) {
                        val shape = RoundedCornerShape(12.dp)
                        Column(
                            Modifier.fillMaxWidth()
                                .clip(shape)
                                .background(c.card)
                                .border(0.7.dp, c.line, shape)
                        ) {
                            if (b.slides.size > 1 || !slide.title.isNullOrBlank()) {
                                DisableSelection {
                                    Row(
                                        Modifier.fillMaxWidth()
                                            .background(c.soft.copy(alpha = 0.65f))
                                            .padding(horizontal = 10.dp, vertical = 6.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                    ) {
                                        Text(
                                            text = slide.title.orEmpty(),
                                            color = c.ink,
                                            fontSize = (13f * bodyScale).sp,
                                            fontWeight = FontWeight.SemiBold,
                                            modifier = Modifier.weight(1f),
                                        )
                                        if (b.slides.size > 1) {
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                            ) {
                                                Icon(
                                                    imageVector = RI.ChevronLeft,
                                                    contentDescription = "上一页".loc,
                                                    tint =
                                                        if (safeIdx > 0) c.ink
                                                        else c.muted.copy(alpha = 0.4f),
                                                    modifier =
                                                        Modifier.size(20.dp).clickable(
                                                            enabled = safeIdx > 0
                                                        ) {
                                                            slideIdx = (safeIdx - 1).coerceAtLeast(0)
                                                        },
                                                )
                                                Text(
                                                    text = "${safeIdx + 1} / ${b.slides.size}",
                                                    color = c.sub,
                                                    fontSize = 11.sp,
                                                    fontFamily = FontFamily.Monospace,
                                                )
                                                Icon(
                                                    imageVector = RI.ChevronRight,
                                                    contentDescription = "下一页".loc,
                                                    tint =
                                                        if (safeIdx < b.slides.lastIndex) c.ink
                                                        else c.muted.copy(alpha = 0.4f),
                                                    modifier =
                                                        Modifier.size(20.dp).clickable(
                                                            enabled = safeIdx < b.slides.lastIndex
                                                        ) {
                                                            slideIdx =
                                                                (safeIdx + 1).coerceAtMost(
                                                                    b.slides.lastIndex
                                                                )
                                                        },
                                                )
                                            }
                                        }
                                    }
                                }
                                HorizontalDivider(
                                    color = c.line.copy(alpha = 0.5f),
                                    thickness = 0.5.dp,
                                )
                            }
                            Box(Modifier.padding(11.dp)) {
                                RichText(
                                    text = slide.content,
                                    font = font,
                                    color = color,
                                    streaming = streaming,
                                    depth = depth + 1,
                                    image = image,
                                    selectCode = selectCode,
                                    link = link,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
