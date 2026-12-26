// Adapted from Multigravity for Android, MIT. See assets/Multigravity-LICENSE.txt.
package page.modex.app.markdown

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import page.modex.app.LocalFontScale
import page.modex.app.RI
import page.modex.app.RichText
import page.modex.app.copyText
import page.modex.app.loc
import page.modex.app.paint

private enum class LatexBlockMode {
    RENDERED,
    CODE,
}

/**
 * Interactive fenced LaTeX / TeX code block card.
 * - Pure math formulas default to rendered KaTeX with a compact header toggle (`公式` | `代码`);
 *   if KaTeX rejects the syntax, it silently falls back to highlighted source.
 * - LaTeX documents containing math default to syntax-highlighted code with a compact toggle
 *   (`代码` | `预览`) rendering the converted Markdown+KaTeX preview via [RichText].
 */
@Composable
fun LatexCodeBlockView(
    lang: String,
    code: String,
    kind: LaTeXDocumentConverter.LatexCodeBlockKind,
    font: Int = 16,
    color: Color = paint.ink,
    selectable: Boolean = true,
    depth: Int = 0,
    image: (@Composable (String, String) -> Unit)? = null,
    link: (String) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val isPureFormula = kind is LaTeXDocumentConverter.LatexCodeBlockKind.PureFormula
    val formulaLatex =
        (kind as? LaTeXDocumentConverter.LatexCodeBlockKind.PureFormula)?.latex.orEmpty()

    val c = paint
    val context = LocalContext.current
    val densityObj = LocalDensity.current
    val density = densityObj.density
    val bodyScale = LocalFontScale.current.coerceIn(0.75f, 1.5f)
    val effectiveSystemFontScale = densityObj.fontScale.coerceIn(0.75f, 1.8f)
    val baseMathSp = (font * 0.97f).coerceIn(13f, 22f)
    val fontSizeSp = baseMathSp * bodyScale * effectiveSystemFontScale

    var viewMode by
        remember(code, isPureFormula) {
            mutableStateOf(if (isPureFormula) LatexBlockMode.RENDERED else LatexBlockMode.CODE)
        }
    var formulaFailed by remember(code, isPureFormula) { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1800L)
            copied = false
        }
    }

    var rendered by
        remember(formulaLatex, fontSizeSp, c.dark, isPureFormula) {
            mutableStateOf(
                if (isPureFormula && formulaLatex.isNotEmpty()) {
                    KaTeXRenderEngine.cached(
                        latex = formulaLatex,
                        displayMode = true,
                        fontSizeSp = fontSizeSp,
                        isDark = c.dark,
                    )
                } else {
                    null
                }
            )
        }

    if (isPureFormula && formulaLatex.isNotEmpty()) {
        LaunchedEffect(formulaLatex, fontSizeSp, c.dark) {
            if (rendered != null) return@LaunchedEffect
            val res =
                KaTeXRenderEngine.render(
                    context = context,
                    latex = formulaLatex,
                    displayMode = true,
                    fontSizeSp = fontSizeSp,
                    density = density,
                    isDark = c.dark,
                )
            rendered = res
            if (res == null) {
                formulaFailed = true
                viewMode = LatexBlockMode.CODE
            }
        }
    }

    val shape = RoundedCornerShape(12.dp)
    val langStyle =
        remember(lang, c.dark) {
            CodeSyntaxHighlighter.resolveLanguageStyle(lang.ifBlank { "latex" }, c.dark)
        }

    Column(
        modifier =
            modifier
                .fillMaxWidth()
                .clip(shape)
                .background(c.card)
                .border(0.7.dp, c.line, shape)
                .animateContentSize(spring(dampingRatio = 0.85f))
    ) {
        DisableSelection {
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .background(c.soft.copy(alpha = 0.7f))
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Box(Modifier.size(7.dp).clip(CircleShape).background(langStyle.color))
                    Icon(
                        imageVector = langStyle.icon,
                        contentDescription = null,
                        tint = langStyle.color,
                        modifier = Modifier.size(13.dp),
                    )
                    Text(
                        text = langStyle.displayName.ifBlank { "LaTeX" },
                        color = langStyle.color,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                    )
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (!(isPureFormula && formulaFailed)) {
                        val tabs =
                            if (isPureFormula) {
                                listOf(
                                    LatexBlockMode.RENDERED to "公式".loc,
                                    LatexBlockMode.CODE to "代码".loc,
                                )
                            } else {
                                listOf(
                                    LatexBlockMode.CODE to "代码".loc,
                                    LatexBlockMode.RENDERED to "预览".loc,
                                )
                            }
                        Row(
                            modifier =
                                Modifier.clip(RoundedCornerShape(7.dp))
                                    .background(c.card.copy(alpha = 0.7f))
                                    .padding(2.dp)
                        ) {
                            tabs.forEach { (mode, label) ->
                                val isSelected = viewMode == mode
                                Box(
                                    modifier =
                                        Modifier.clip(RoundedCornerShape(5.dp))
                                            .background(
                                                if (isSelected) c.soft else Color.Transparent
                                            )
                                            .clickable { viewMode = mode }
                                            .padding(horizontal = 8.dp, vertical = 3.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = label,
                                        color = if (isSelected) c.ink else c.muted,
                                        fontSize = 11.sp,
                                        fontWeight =
                                            if (isSelected) FontWeight.SemiBold
                                            else FontWeight.Normal,
                                        maxLines = 1,
                                        softWrap = false,
                                    )
                                }
                            }
                        }
                    }

                    Row(
                        modifier =
                            Modifier.clip(RoundedCornerShape(6.dp))
                                .clickable {
                                    context.copyText(code.trimEnd('\r', '\n'))
                                    copied = true
                                }
                                .padding(horizontal = 6.dp, vertical = 3.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Icon(
                            imageVector = if (copied) RI.Check else RI.ContentCopy,
                            contentDescription = "复制".loc,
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
        }

        HorizontalDivider(color = c.line.copy(alpha = 0.55f), thickness = 0.5.dp)

        if (viewMode == LatexBlockMode.RENDERED && !(isPureFormula && formulaFailed)) {
            if (isPureFormula) {
                DisableSelection {
                    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                        BoxWithConstraints(
                            modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            val availWidthDp = (maxWidth - 28.dp).coerceAtLeast(1.dp)
                            val formula = rendered
                            if (formula != null) {
                                val colorFilter =
                                    if (formula.isMonochrome) ColorFilter.tint(color) else null
                                val needsScroll = formula.widthDp.dp > availWidthDp
                                if (needsScroll) {
                                    Row(
                                        modifier =
                                            Modifier.fillMaxWidth()
                                                .horizontalScroll(rememberScrollState())
                                                .padding(horizontal = 14.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Image(
                                            bitmap = formula.imageBitmap,
                                            contentDescription =
                                                resolveMathFormulaAccessibilityLabel(
                                                    formulaLatex,
                                                    "公式".loc,
                                                ),
                                            contentScale = ContentScale.Fit,
                                            colorFilter = colorFilter,
                                            modifier =
                                                Modifier.size(
                                                    width = formula.widthDp.dp,
                                                    height = formula.heightDp.dp,
                                                ),
                                        )
                                    }
                                } else {
                                    Image(
                                        bitmap = formula.imageBitmap,
                                        contentDescription =
                                            resolveMathFormulaAccessibilityLabel(
                                                formulaLatex,
                                                "公式".loc,
                                            ),
                                        contentScale = ContentScale.Fit,
                                        colorFilter = colorFilter,
                                        modifier =
                                            Modifier.padding(horizontal = 14.dp)
                                                .size(
                                                    width = formula.widthDp.dp,
                                                    height = formula.heightDp.dp,
                                                ),
                                    )
                                }
                            } else {
                                val fallbackText =
                                    remember(formulaLatex) {
                                        MathSymbolProcessor.cleanMathExpression(
                                            formulaLatex.replace("\\\\", "\n")
                                        )
                                    }
                                Box(
                                    modifier =
                                        Modifier.fillMaxWidth()
                                            .horizontalScroll(rememberScrollState())
                                            .padding(horizontal = 14.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = fallbackText,
                                        color = color,
                                        fontSize = (baseMathSp * bodyScale).sp,
                                        fontFamily = FontFamily.Serif,
                                        lineHeight = (baseMathSp * 1.4f * bodyScale).sp,
                                        textAlign = TextAlign.Center,
                                    )
                                }
                            }
                        }
                    }
                }
            } else {
                val previewMarkdown = remember(code) { LaTeXDocumentConverter.toMarkdown(code) }
                Box(modifier = Modifier.fillMaxWidth().padding(12.dp)) {
                    RichText(
                        text = previewMarkdown,
                        font = font,
                        color = color,
                        streaming = false,
                        depth = depth + 1,
                        image = image,
                        selectCode = selectable,
                        link = link,
                    )
                }
            }
        } else {
            val trimmedCode = remember(code) { code.trimEnd() }
            val effectiveLang = lang.ifBlank { "latex" }
            val syncHighlighted =
                remember(trimmedCode, effectiveLang, c.dark) {
                    CodeSyntaxHighlighter.cachedHighlight(trimmedCode, effectiveLang, c.dark)
                        ?: if (
                            trimmedCode.length < CodeSyntaxHighlighter.ASYNC_HIGHLIGHT_CHAR_THRESHOLD
                        ) {
                            CodeSyntaxHighlighter.highlight(trimmedCode, effectiveLang, c.dark)
                        } else {
                            null
                        }
                }
            var asyncHighlighted by
                remember(trimmedCode, effectiveLang, c.dark) {
                    mutableStateOf<AnnotatedString?>(syncHighlighted)
                }
            LaunchedEffect(trimmedCode, effectiveLang, c.dark) {
                if (syncHighlighted != null) {
                    asyncHighlighted = syncHighlighted
                    return@LaunchedEffect
                }
                asyncHighlighted =
                    withContext(Dispatchers.Default) {
                        CodeSyntaxHighlighter.highlight(trimmedCode, effectiveLang, c.dark)
                    }
            }
            val highlighted =
                syncHighlighted ?: asyncHighlighted ?: remember(trimmedCode) { AnnotatedString(trimmedCode) }
            val codeContent: @Composable () -> Unit = {
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    Box(
                        modifier =
                            Modifier.fillMaxWidth()
                                .horizontalScroll(rememberScrollState())
                                .padding(12.dp)
                    ) {
                        Text(
                            text = highlighted,
                            color = c.ink,
                            fontSize = (12.5f * bodyScale).sp,
                            fontFamily = FontFamily.Monospace,
                            lineHeight = (18f * bodyScale).sp,
                        )
                    }
                }
            }
            if (selectable) SelectionContainer(content = codeContent) else codeContent()
        }
    }
}
