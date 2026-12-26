// Adapted from Multigravity for Android, MIT. See assets/Multigravity-LICENSE.txt.
package page.modex.app.markdown

import android.widget.Toast
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.DisableSelection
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
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import page.modex.app.LocalFontScale
import page.modex.app.copyText
import page.modex.app.loc
import page.modex.app.paint

/**
 * Native display math block (`$$ ... $$` / `\[ ... \]` / `\begin{align}...\end{align}`).
 * Renders cached high-DPI KaTeX bitmaps via [KaTeXRenderEngine] with instant Unicode fallback
 * while rendering or on incomplete streaming syntax, plus horizontal scrolling for wide formulas.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun MathBlockView(
    latex: String,
    font: Int = 16,
    color: Color = paint.ink,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val densityObj = LocalDensity.current
    val density = densityObj.density
    val haptic = LocalHapticFeedback.current
    val isDark = paint.dark
    val bodyScale = LocalFontScale.current.coerceIn(0.75f, 1.5f)
    val effectiveSystemFontScale = densityObj.fontScale.coerceIn(0.75f, 1.8f)
    val baseMathSp = (font * 0.97f).coerceIn(13f, 22f)
    val fontSizeSp = baseMathSp * bodyScale * effectiveSystemFontScale

    var rendered by
        remember(latex, fontSizeSp, isDark) {
            mutableStateOf(
                KaTeXRenderEngine.cached(
                    latex = latex,
                    displayMode = true,
                    fontSizeSp = fontSizeSp,
                    isDark = isDark,
                )
            )
        }

    LaunchedEffect(latex, fontSizeSp, isDark) {
        if (rendered != null) return@LaunchedEffect
        rendered =
            KaTeXRenderEngine.render(
                context = context,
                latex = latex,
                displayMode = true,
                fontSizeSp = fontSizeSp,
                density = density,
                isDark = isDark,
            )
    }

    val shape = RoundedCornerShape(8.dp)
    val formulaFallback = "公式".loc
    val mathA11yLabel =
        remember(latex, formulaFallback) {
            resolveMathFormulaAccessibilityLabel(latex, formulaFallback)
        }

    DisableSelection {
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            BoxWithConstraints(
                modifier =
                    modifier
                        .fillMaxWidth()
                        .clip(shape)
                        .combinedClickable(
                            onLongClickLabel = "复制".loc,
                            onClick = {},
                            onLongClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                context.copyText(latex.trim())
                                if (android.os.Build.VERSION.SDK_INT >= 33) {
                                    Toast.makeText(
                                            context,
                                            "已复制 LaTeX 公式".loc,
                                            Toast.LENGTH_SHORT,
                                        )
                                        .show()
                                }
                            },
                        )
                        .padding(vertical = 10.dp),
                contentAlignment = Alignment.Center,
            ) {
                val availWidthDp = (maxWidth - 16.dp).coerceAtLeast(1.dp)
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
                                    .padding(horizontal = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Image(
                                bitmap = formula.imageBitmap,
                                contentDescription = mathA11yLabel,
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
                            contentDescription = mathA11yLabel,
                            contentScale = ContentScale.Fit,
                            colorFilter = colorFilter,
                            modifier =
                                Modifier.padding(horizontal = 8.dp)
                                    .size(
                                        width = formula.widthDp.dp,
                                        height = formula.heightDp.dp,
                                    ),
                        )
                    }
                } else {
                    val fallbackText =
                        remember(latex) {
                            MathSymbolProcessor.cleanMathExpression(latex.replace("\\\\", "\n"))
                        }
                    Box(
                        modifier =
                            Modifier.fillMaxWidth()
                                .horizontalScroll(rememberScrollState())
                                .padding(horizontal = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = fallbackText,
                            color = color,
                            fontSize = (baseMathSp * 0.94f * bodyScale).sp,
                            fontFamily = FontFamily.Serif,
                            lineHeight = (baseMathSp * 1.38f * bodyScale).sp,
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            }
        }
    }
}

internal fun resolveMathFormulaAccessibilityLabel(latex: String, fallback: String): String =
    MathSymbolProcessor.cleanMathExpression(latex.replace("\\\\", " ")).trim().ifBlank { fallback }
