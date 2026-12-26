package page.modex.app

import android.graphics.Bitmap
import android.graphics.Canvas as AndroidCanvas
import android.graphics.Matrix
import android.graphics.Paint as AndroidPaint
import android.graphics.Path as AndroidPath
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Redo
import androidx.compose.material.icons.automirrored.rounded.RotateRight
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Immutable
internal data class NormalizedCropRect(
    val left: Float = 0f,
    val top: Float = 0f,
    val right: Float = 1f,
    val bottom: Float = 1f,
) {
    val width get() = right - left
    val height get() = bottom - top
    val isCropped
        get() =
            abs(left) > 0.002f ||
                abs(top) > 0.002f ||
                abs(width - 1f) > 0.002f ||
                abs(height - 1f) > 0.002f

    companion object {
        val FULL = NormalizedCropRect(0f, 0f, 1f, 1f)
    }
}

@Immutable
internal data class MarkupStroke(
    val points: List<Offset>, // Normalized 0..1 coordinates on the current rotated image
    val colorArgb: Int,
    val widthNorm: Float, // Fraction of min(imageW, imageH)
)

private enum class EditorTool {
    CROP,
    DRAW,
}

private enum class CropHandle {
    TL, TR, BL, BR, MOVE
}

@Immutable
private data class EditorSnapshot(
    val crop: NormalizedCropRect = NormalizedCropRect.FULL,
    val strokes: List<MarkupStroke> = emptyList(),
)

// Zero-magenta markup palette
private val MARKUP_COLORS =
    listOf(
        Color(0xFFEF4444), // Red
        Color(0xFFF59E0B), // Amber
        Color(0xFF10B981), // Emerald
        Color(0xFF3B82F6), // Blue
        Color(0xFF5151DF), // Indigo
        Color(0xFFFFFFFF), // White
        Color(0xFF1E293B), // Slate
    )

/**
 * Full-screen quick image editor supporting crop, 90° rotation, and freehand markup with undo/redo.
 * Used from both `AttachmentPickerSheet` (single-photo Edit) and `DraftPhotoPreviewSheet`.
 */
@Composable
fun QuickImageEditorSheet(
    sourceUri: Uri? = null,
    sourceBitmap: Bitmap? = null,
    onCancel: () -> Unit,
    onDone: (Photo) -> Unit,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()

    var baseBitmap by remember { mutableStateOf<Bitmap?>(sourceBitmap) }
    var loadError by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }

    LaunchedEffect(sourceUri, sourceBitmap) {
        if (sourceBitmap != null) {
            baseBitmap = sourceBitmap
            return@LaunchedEffect
        }
        if (sourceUri == null) {
            loadError = true
            return@LaunchedEffect
        }
        val decoded =
            withContext(Dispatchers.IO) {
                runCatching { boundedBitmap(ctx, sourceUri, 1800) }.getOrNull()
            }
        if (decoded != null) baseBitmap = decoded else loadError = true
    }

    var workingBitmap by remember(baseBitmap) { mutableStateOf(baseBitmap) }
    var tool by remember { mutableStateOf(EditorTool.CROP) }
    var history by remember { mutableStateOf(listOf(EditorSnapshot())) }
    var cursor by remember { mutableIntStateOf(0) }
    val currentSnap = history[cursor.coerceIn(0, history.lastIndex)]

    var liveCrop by remember(currentSnap) { mutableStateOf(currentSnap.crop) }
    var activeStrokePoints by remember { mutableStateOf<List<Offset>>(emptyList()) }
    var selectedColor by remember { mutableStateOf(MARKUP_COLORS.first()) }
    var brushNorm by remember { mutableFloatStateOf(0.010f) }

    fun pushSnapshot(next: EditorSnapshot) {
        val prefix = history.take(cursor + 1)
        history = (prefix + next).takeLast(40)
        cursor = history.lastIndex
    }

    fun rotateClockwise() {
        val bmp = workingBitmap ?: return
        scope.launch {
            val rotated =
                withContext(Dispatchers.Default) {
                    val m = Matrix().apply { postRotate(90f) }
                    Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, m, true)
                }
            workingBitmap = rotated
            history = listOf(EditorSnapshot())
            cursor = 0
            liveCrop = NormalizedCropRect.FULL
        }
    }

    Dialog(
        onDismissRequest = { if (!saving) onCancel() },
        properties =
            DialogProperties(
                usePlatformDefaultWidth = false,
                decorFitsSystemWindows = false,
            ),
    ) {
        Column(
            Modifier.fillMaxSize()
                .background(Color(0xFF0A0B0E))
                .systemBarsPadding()
        ) {
            // Top bar
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                TextButton(enabled = !saving, onClick = onCancel) {
                    Label("取消".loc, 15, Color.White.copy(0.85f))
                }
                Spacer(Modifier.weight(1f))
                IconButton(
                    enabled = cursor > 0 && !saving,
                    onClick = { if (cursor > 0) cursor-- },
                ) {
                    Glyph(
                        androidx.compose.material.icons.Icons.AutoMirrored.Rounded.Undo,
                        if (cursor > 0) Color.White else Color.White.copy(0.30f),
                        20,
                        "撤销".loc,
                    )
                }
                IconButton(
                    enabled = cursor < history.lastIndex && !saving,
                    onClick = { if (cursor < history.lastIndex) cursor++ },
                ) {
                    Glyph(
                        androidx.compose.material.icons.Icons.AutoMirrored.Rounded.Redo,
                        if (cursor < history.lastIndex) Color.White else Color.White.copy(0.30f),
                        20,
                        "重做".loc,
                    )
                }
                IconButton(
                    enabled = (currentSnap.crop.isCropped || currentSnap.strokes.isNotEmpty()) && !saving,
                    onClick = { pushSnapshot(EditorSnapshot()) },
                ) {
                    Glyph(
                        RI.RestartAlt,
                        if (currentSnap.crop.isCropped || currentSnap.strokes.isNotEmpty()) Color.White
                        else Color.White.copy(0.30f),
                        20,
                        "重置".loc,
                    )
                }
                Spacer(Modifier.weight(1f))
                Button(
                    enabled = workingBitmap != null && !saving,
                    onClick = {
                        val bmp = workingBitmap ?: return@Button
                        saving = true
                        scope.launch {
                            try {
                                val photo =
                                    withContext(Dispatchers.Default) {
                                        val rendered = renderEditedBitmap(bmp, liveCrop, currentSnap.strokes)
                                        Photo.fromBitmap(rendered)
                                    }
                                onDone(photo)
                            } catch (ce: CancellationException) {
                                throw ce
                            } catch (_: Exception) {
                                saving = false
                            }
                        }
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = paint.brand),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
                    shape = CircleShape,
                ) {
                    if (saving) {
                        CircularProgressIndicator(
                            Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = Color.White,
                        )
                    } else {
                        Label("完成".loc, 14, Color.White, bold = true)
                    }
                }
            }

            // Canvas area
            Box(
                Modifier.weight(1f).fillMaxWidth().padding(16.dp),
                contentAlignment = Alignment.Center,
            ) {
                val bmp = workingBitmap
                when {
                    loadError -> EmptyView("无法加载图片".loc, icon = RI.BrokenImage)
                    bmp == null -> Busy()
                    else -> {
                        var canvasSize by remember { mutableStateOf(IntSize.Zero) }
                        val aspect = bmp.width.toFloat() / bmp.height.coerceAtLeast(1).toFloat()
                        Box(
                            Modifier.aspectRatio(aspect)
                                .fillMaxSize()
                                .onSizeChanged { canvasSize = it }
                        ) {
                            Image(
                                bmp.asImageBitmap(),
                                "编辑图片".loc,
                                Modifier.fillMaxSize(),
                                contentScale = ContentScale.FillBounds,
                            )

                            // Existing & active markup strokes + crop overlay
                            Canvas(
                                Modifier.fillMaxSize().pointerInput(tool, selectedColor, brushNorm, currentSnap) {
                                    awaitEachGesture {
                                        val down = awaitFirstDown(requireUnconsumed = false)
                                        val w = size.width.toFloat().coerceAtLeast(1f)
                                        val h = size.height.toFloat().coerceAtLeast(1f)

                                        if (tool == EditorTool.DRAW) {
                                            down.consume()
                                            val pts = mutableListOf(
                                                Offset((down.position.x / w).coerceIn(0f, 1f), (down.position.y / h).coerceIn(0f, 1f))
                                            )
                                            activeStrokePoints = pts.toList()
                                            while (true) {
                                                val ev = awaitPointerEvent()
                                                val ch = ev.changes.firstOrNull { it.id == down.id } ?: break
                                                ch.consume()
                                                pts.add(
                                                    Offset(
                                                        (ch.position.x / w).coerceIn(0f, 1f),
                                                        (ch.position.y / h).coerceIn(0f, 1f),
                                                    )
                                                )
                                                activeStrokePoints = pts.toList()
                                                if (!ch.pressed) break
                                            }
                                            if (pts.size >= 2) {
                                                pushSnapshot(
                                                    currentSnap.copy(
                                                        strokes =
                                                            currentSnap.strokes +
                                                                MarkupStroke(
                                                                    points = pts.toList(),
                                                                    colorArgb = selectedColor.toArgb(),
                                                                    widthNorm = brushNorm,
                                                                )
                                                    )
                                                )
                                            }
                                            activeStrokePoints = emptyList()
                                        } else {
                                            // Crop handle hit-test
                                            val startRect = liveCrop
                                            val l = startRect.left * w
                                            val t = startRect.top * h
                                            val r = startRect.right * w
                                            val b = startRect.bottom * h
                                            val cornerTol = 44f
                                            val handle =
                                                when {
                                                    hypot(down.position.x - l, down.position.y - t) <= cornerTol -> CropHandle.TL
                                                    hypot(down.position.x - r, down.position.y - t) <= cornerTol -> CropHandle.TR
                                                    hypot(down.position.x - l, down.position.y - b) <= cornerTol -> CropHandle.BL
                                                    hypot(down.position.x - r, down.position.y - b) <= cornerTol -> CropHandle.BR
                                                    down.position.x in l..r && down.position.y in t..b -> CropHandle.MOVE
                                                    else -> null
                                                } ?: return@awaitEachGesture
                                            down.consume()
                                            var cur = startRect
                                            val minSpan = 0.12f
                                            while (true) {
                                                val ev = awaitPointerEvent()
                                                val ch = ev.changes.firstOrNull { it.id == down.id } ?: break
                                                ch.consume()
                                                val dx = (ch.position.x - down.position.x) / w
                                                val dy = (ch.position.y - down.position.y) / h
                                                cur =
                                                    when (handle) {
                                                        CropHandle.TL ->
                                                            NormalizedCropRect(
                                                                left = (startRect.left + dx).coerceIn(0f, startRect.right - minSpan),
                                                                top = (startRect.top + dy).coerceIn(0f, startRect.bottom - minSpan),
                                                                right = startRect.right,
                                                                bottom = startRect.bottom,
                                                            )
                                                        CropHandle.TR ->
                                                            NormalizedCropRect(
                                                                left = startRect.left,
                                                                top = (startRect.top + dy).coerceIn(0f, startRect.bottom - minSpan),
                                                                right = (startRect.right + dx).coerceIn(startRect.left + minSpan, 1f),
                                                                bottom = startRect.bottom,
                                                            )
                                                        CropHandle.BL ->
                                                            NormalizedCropRect(
                                                                left = (startRect.left + dx).coerceIn(0f, startRect.right - minSpan),
                                                                top = startRect.top,
                                                                right = startRect.right,
                                                                bottom = (startRect.bottom + dy).coerceIn(startRect.top + minSpan, 1f),
                                                            )
                                                        CropHandle.BR ->
                                                            NormalizedCropRect(
                                                                left = startRect.left,
                                                                top = startRect.top,
                                                                right = (startRect.right + dx).coerceIn(startRect.left + minSpan, 1f),
                                                                bottom = (startRect.bottom + dy).coerceIn(startRect.top + minSpan, 1f),
                                                            )
                                                        CropHandle.MOVE -> {
                                                            val nl = (startRect.left + dx).coerceIn(0f, 1f - startRect.width)
                                                            val nt = (startRect.top + dy).coerceIn(0f, 1f - startRect.height)
                                                            NormalizedCropRect(nl, nt, nl + startRect.width, nt + startRect.height)
                                                        }
                                                    }
                                                liveCrop = cur
                                                if (!ch.pressed) break
                                            }
                                            if (cur != startRect) {
                                                pushSnapshot(currentSnap.copy(crop = cur))
                                            }
                                        }
                                    }
                                }
                            ) {
                                val minDim = min(size.width, size.height)
                                // Draw committed strokes
                                currentSnap.strokes.forEach { stroke ->
                                    if (stroke.points.size >= 2) {
                                        val path = Path().apply {
                                            moveTo(stroke.points[0].x * size.width, stroke.points[0].y * size.height)
                                            for (i in 1 until stroke.points.size) {
                                                lineTo(stroke.points[i].x * size.width, stroke.points[i].y * size.height)
                                            }
                                        }
                                        drawPath(
                                            path,
                                            Color(stroke.colorArgb),
                                            style =
                                                Stroke(
                                                    width = (stroke.widthNorm * minDim).coerceAtLeast(3f),
                                                    cap = StrokeCap.Round,
                                                    join = StrokeJoin.Round,
                                                ),
                                        )
                                    }
                                }
                                // Active live stroke
                                if (activeStrokePoints.size >= 2) {
                                    val path = Path().apply {
                                        moveTo(activeStrokePoints[0].x * size.width, activeStrokePoints[0].y * size.height)
                                        for (i in 1 until activeStrokePoints.size) {
                                            lineTo(activeStrokePoints[i].x * size.width, activeStrokePoints[i].y * size.height)
                                        }
                                    }
                                    drawPath(
                                        path,
                                        selectedColor,
                                        style =
                                            Stroke(
                                                width = (brushNorm * minDim).coerceAtLeast(3f),
                                                cap = StrokeCap.Round,
                                                join = StrokeJoin.Round,
                                            ),
                                    )
                                }

                                // Crop mask & handles
                                val l = liveCrop.left * size.width
                                val t = liveCrop.top * size.height
                                val r = liveCrop.right * size.width
                                val b = liveCrop.bottom * size.height
                                val mask = Color.Black.copy(alpha = if (tool == EditorTool.CROP) 0.56f else 0.72f)
                                drawRect(mask, Offset.Zero, Size(size.width, t))
                                drawRect(mask, Offset(0f, b), Size(size.width, size.height - b))
                                drawRect(mask, Offset(0f, t), Size(l, b - t))
                                drawRect(mask, Offset(r, t), Size(size.width - r, b - t))

                                if (tool == EditorTool.CROP || liveCrop.isCropped) {
                                    val borderW = 2.dp.toPx()
                                    drawRect(
                                        Color.White,
                                        Offset(l, t),
                                        Size(r - l, b - t),
                                        style = Stroke(borderW),
                                    )
                                    if (tool == EditorTool.CROP) {
                                        // Rule-of-thirds grid
                                        val gridColor = Color.White.copy(0.32f)
                                        val thirdW = (r - l) / 3f
                                        val thirdH = (b - t) / 3f
                                        for (i in 1..2) {
                                            drawLine(gridColor, Offset(l + thirdW * i, t), Offset(l + thirdW * i, b), 1f)
                                            drawLine(gridColor, Offset(l, t + thirdH * i), Offset(r, t + thirdH * i), 1f)
                                        }
                                        // Corner handles
                                        val arm = 16.dp.toPx()
                                        val thick = 3.5.dp.toPx()
                                        drawLine(Color.White, Offset(l, t), Offset(l + arm, t), thick)
                                        drawLine(Color.White, Offset(l, t), Offset(l, t + arm), thick)
                                        drawLine(Color.White, Offset(r, t), Offset(r - arm, t), thick)
                                        drawLine(Color.White, Offset(r, t), Offset(r, t + arm), thick)
                                        drawLine(Color.White, Offset(l, b), Offset(l + arm, b), thick)
                                        drawLine(Color.White, Offset(l, b), Offset(l, b - arm), thick)
                                        drawLine(Color.White, Offset(r, b), Offset(r - arm, b), thick)
                                        drawLine(Color.White, Offset(r, b), Offset(r, b - arm), thick)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Markup palette bar when DRAW mode active
            if (tool == EditorTool.DRAW) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        MARKUP_COLORS.forEach { c ->
                            val picked = c == selectedColor
                            Box(
                                Modifier.size(if (picked) 28.dp else 24.dp)
                                    .clip(CircleShape)
                                    .background(c)
                                    .border(
                                        if (picked) 2.5.dp else 1.dp,
                                        if (picked) paint.accent else Color.White.copy(0.45f),
                                        CircleShape,
                                    )
                                    .clickable { selectedColor = c }
                            )
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        listOf(0.006f to "细".loc, 0.011f to "中".loc, 0.019f to "粗".loc).forEach { (w, lbl) ->
                            val active = abs(brushNorm - w) < 0.001f
                            Pill(lbl, selected = active, color = Color.White) { brushNorm = w }
                        }
                    }
                }
            }

            // Bottom tool bar (Crop / Rotate / Draw)
            Row(
                Modifier.fillMaxWidth()
                    .background(Color(0xFF14161B))
                    .padding(horizontal = 24.dp, vertical = 14.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                EditorToolButton(
                    icon = RI.Crop,
                    label = "裁剪".loc,
                    selected = tool == EditorTool.CROP,
                    onClick = { tool = EditorTool.CROP },
                )
                EditorToolButton(
                    icon = Icons.AutoMirrored.Rounded.RotateRight,
                    label = "旋转 90°".loc,
                    selected = false,
                    onClick = { rotateClockwise() },
                )
                EditorToolButton(
                    icon = RI.Draw,
                    label = "涂鸦标注".loc,
                    selected = tool == EditorTool.DRAW,
                    onClick = { tool = EditorTool.DRAW },
                )
            }
        }
    }
}

@Composable
private fun EditorToolButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Column(
        Modifier.clip(RoundedCornerShape(12.dp))
            .background(if (selected) paint.brand.copy(0.28f) else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 18.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Glyph(icon, if (selected) paint.accent else Color.White.copy(0.82f), 22)
        Label(label, 12, if (selected) Color.White else Color.White.copy(0.75f), bold = selected)
    }
}

private fun renderEditedBitmap(
    source: Bitmap,
    crop: NormalizedCropRect,
    strokes: List<MarkupStroke>,
): Bitmap {
    val working = source.copy(Bitmap.Config.ARGB_8888, true)
    if (strokes.isNotEmpty()) {
        val canvas = AndroidCanvas(working)
        val minDim = min(working.width, working.height).toFloat()
        val p =
            AndroidPaint(AndroidPaint.ANTI_ALIAS_FLAG).apply {
                style = AndroidPaint.Style.STROKE
                strokeCap = AndroidPaint.Cap.ROUND
                strokeJoin = AndroidPaint.Join.ROUND
            }
        for (s in strokes) {
            if (s.points.size < 2) continue
            p.color = s.colorArgb
            p.strokeWidth = (s.widthNorm * minDim).coerceAtLeast(3f)
            val path = AndroidPath().apply {
                moveTo(s.points[0].x * working.width, s.points[0].y * working.height)
                for (i in 1 until s.points.size) {
                    lineTo(s.points[i].x * working.width, s.points[i].y * working.height)
                }
            }
            canvas.drawPath(path, p)
        }
    }
    if (!crop.isCropped) return working
    val left = (crop.left * working.width).roundToInt().coerceIn(0, working.width - 1)
    val top = (crop.top * working.height).roundToInt().coerceIn(0, working.height - 1)
    val right = (crop.right * working.width).roundToInt().coerceIn(left + 1, working.width)
    val bottom = (crop.bottom * working.height).roundToInt().coerceIn(top + 1, working.height)
    return Bitmap.createBitmap(working, left, top, (right - left).coerceAtLeast(1), (bottom - top).coerceAtLeast(1))
}
