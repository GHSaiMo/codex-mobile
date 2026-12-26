package page.modex.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import androidx.core.graphics.createBitmap
import androidx.core.graphics.withTranslation
import page.modex.app.markdown.MarkdownBlock as Block

/**
 * Fallback Canvas renderer retained for non-Compose headless export utilities.
 * Uses strictly zero-magenta palette tokens (Indigo/Slate).
 */
internal class ReplyRenderer(private val dark: Boolean) {
    private val paper = if (dark) 0xff15171e.toInt() else 0xffffffff.toInt()
    private val ink = if (dark) 0xfff4f5fa.toInt() else 0xff1c1c21.toInt()
    private val muted = if (dark) 0xffa6abb8.toInt() else 0xff636674.toInt()
    private val accent = if (dark) 0xff959aff.toInt() else 0xff5151df.toInt()
    private val panel = if (dark) 0xff222530.toInt() else 0xfff3f4f9.toInt()
    private val edge = if (dark) 0xff363a49.toInt() else 0xffe6e7f1.toInt()
    private val width = 1080
    private val left = 64
    private val span = width - left * 2
    private var top = 54
    private val commands = mutableListOf<Canvas.() -> Unit>()

    private fun typeset(
        value: String,
        size: Int,
        max: Int,
        color: Int,
        bold: Boolean,
        mono: Boolean = false,
    ): StaticLayout {
        val style =
            TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                textSize = size.toFloat()
                this.color = color
                typeface =
                    if (mono) Typeface.MONOSPACE
                    else if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            }
        return StaticLayout.Builder.obtain(value, 0, value.length, style, max)
            .setIncludePad(false)
            .setAlignment(Layout.Alignment.ALIGN_NORMAL)
            .setLineSpacing(6f, 1.08f)
            .setBreakStrategy(android.graphics.text.LineBreaker.BREAK_STRATEGY_SIMPLE)
            .build()
    }

    private fun place(text: StaticLayout, x: Int, y: Int) {
        commands += { withTranslation(x.toFloat(), y.toFloat()) { text.draw(this) } }
    }

    private fun fill(x: Int, y: Int, w: Int, h: Int, tint: Int, r: Float = 0f) {
        commands += {
            drawRoundRect(
                RectF(x.toFloat(), y.toFloat(), (x + w).toFloat(), (y + h).toFloat()),
                r,
                r,
                Paint(Paint.ANTI_ALIAS_FLAG).apply { color = tint },
            )
        }
    }

    private fun paragraph(value: String, size: Int = 40, color: Int = ink, bold: Boolean = false) {
        val line = typeset(value, size, span, color, bold)
        place(line, left, top)
        top += line.height + 28
    }

    private fun table(block: Block.Table) {
        val count = (block.rows + listOf(block.headers)).maxOfOrNull { it.size } ?: 0
        if (count !in 1..6) {
            paragraph(block.plainContent(), 33)
            return
        }
        val column = span / count
        for ((i, row) in (listOf(block.headers) + block.rows).withIndex()) {
            val cells =
                row.map {
                    typeset(it.plainInline(), 34, column - 32, if (i == 0) accent else ink, i == 0)
                }
            val h = (cells.maxOfOrNull { it.height } ?: 0) + 32
            if (i % 2 == 0) fill(left, top, span, h, panel)
            cells.forEachIndexed { c, text -> place(text, left + 16 + c * column, top + 16) }
            top += h
            fill(left, top, span, 2, edge)
            require(top < 8192)
        }
        top += 32
    }

    private fun image(photo: Bitmap) {
        val scale = minOf(span.toFloat() / photo.width, 1550f / photo.height, 1f)
        val w = photo.width * scale
        val h = photo.height * scale
        val rect = RectF((width - w) / 2f, top.toFloat(), (width + w) / 2f, top + h)
        commands += { drawBitmap(photo, null, rect, Paint(Paint.FILTER_BITMAP_FLAG)) }
        top += h.toInt() + 28
    }

    fun draw(ctx: Context, blocks: List<Block>, photos: Map<String, Bitmap>): Bitmap {
        require(blocks.isNotEmpty())
        for (b in blocks) {
            require(top < 8110)
            when (b) {
                is Block.Heading ->
                    paragraph(b.plainContent(), (59 - 4 * b.level).coerceIn(42, 55), ink, true)
                is Block.Table -> table(b)
                is Block.Divider -> {
                    fill(left, top, span, 3, edge)
                    top += 28
                }
                is Block.CodeBlock,
                is Block.MathBlock,
                is Block.Alert,
                is Block.Blockquote,
                is Block.Frontmatter -> {
                    val mono =
                        b is Block.CodeBlock || b is Block.Frontmatter || b is Block.MathBlock
                    val text =
                        typeset(
                            b.plainContent(),
                            if (mono) 32 else 37,
                            span - 56,
                            if (mono) ink else muted,
                            false,
                            mono,
                        )
                    fill(left, top, span, text.height + 50, panel, 19f)
                    if (!mono) fill(left, top, 7, text.height + 50, accent, 4f)
                    place(text, left + 28, top + 25)
                    top += text.height + 78
                }
                is Block.Image ->
                    photos[b.url]?.let { image(it) } ?: paragraph(b.plainContent(), 34, muted)
                else -> paragraph(b.plainContent())
            }
        }
        top += 14
        fill(left, top, span, 2, edge)
        val footY = top + 34
        place(typeset("Modex", 36, span - 82, ink, true), left + 78, footY + 8)
        val height = footY + 110
        require(height in 1..8192)
        val bitmap = createBitmap(width, height)
        val canvas = Canvas(bitmap)
        canvas.drawColor(paper)
        commands.forEach { draw -> canvas.draw() }
        val icon =
            BitmapFactory.decodeResource(
                ctx.resources,
                R.drawable.modex,
                BitmapFactory.Options().apply { inSampleSize = 4 },
            )
        canvas.drawBitmap(
            icon,
            null,
            RectF(left.toFloat(), footY.toFloat(), left + 62f, footY + 62f),
            Paint(Paint.FILTER_BITMAP_FLAG),
        )
        return bitmap
    }
}
