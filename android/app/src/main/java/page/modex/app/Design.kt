package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.CancellationException

// Native grouped surfaces and color roles follow Multigravity's Color.kt and
// SettingsSheet.kt. The full MIT notice is in assets/Multigravity-LICENSE.txt.
@Immutable
class Palette(val dark: Boolean) {
    val canvas = if (dark) Color(0xff08090c) else Color.White
    val group = if (dark) Color(0xff090a0c) else Color(0xfff2f2f7)
    val card = if (dark) Color(0xff1c1c1e) else Color.White
    val soft = if (dark) Color(0xff222329) else Color(0xfff2f2f7)
    val line = if (dark) Color(0xff393940) else Color(0xffe3e3ea)
    val ink = if (dark) Color(0xfff6f6fa) else Color(0xff16171b)
    val sub = if (dark) Color(0xffaaabb4) else Color(0xff70717b)
    val muted = if (dark) Color(0xff93949e) else Color(0xff81818a)
    val accent = if (dark) Color(0xff959aff) else Color(0xff5151df)
    val brand = if (dark) Color(0xff5259e3) else Color(0xff4a4fd9)
    val blue = if (dark) Color(0xff5cabff) else Color(0xff0576e9)
    val teal = if (dark) Color(0xff2dd4bf) else Color(0xff0d9488)
    val green = if (dark) Color(0xff3cd781) else Color(0xff1baf58)
    val amber = if (dark) Color(0xfffbbf24) else Color(0xffd97706)
    val orange = if (dark) Color(0xffffab51) else Color(0xffdd710b)
    val red = if (dark) Color(0xffff726b) else Color(0xffdf3038)
    val slate = if (dark) Color(0xff94a3b8) else Color(0xff64748b)

    /**
     * Maps Codex section color labels onto Modex's approved accent palette
     * (Indigo, Blue, Teal, Emerald, Amber/Orange, Red, Slate — strictly zero magenta/purple/pink).
     */
    fun sectionTint(name: String?): Color =
        when (name?.trim()?.lowercase()) {
            "blue", "sky" -> blue
            "teal", "cyan", "mint" -> teal
            "green", "emerald" -> green
            "orange", "amber", "yellow" -> orange
            "red" -> red
            "gray", "grey", "slate" -> slate
            else -> accent
        }
}

enum class FontSizeScale(val key: String, val multiplier: Float, val displayName: String) {
    COMPACT("compact", 0.90f, "紧凑 (90%)"),
    STANDARD("standard", 1.00f, "标准 (100%)"),
    COMFORTABLE("comfortable", 1.15f, "舒适 (115%)"),
    LARGE("large", 1.30f, "大号 (130%)");

    companion object {
        fun fromKey(raw: String?): FontSizeScale =
            entries.firstOrNull { it.key.equals(raw?.trim(), ignoreCase = true) } ?: STANDARD
    }
}

@Immutable
data class UserBubbleColors(
    val background: Color,
    val foreground: Color,
    val border: Color?,
    val isLightSurface: Boolean,
)

/** Seven zero-magenta user-message bubble presets aligned with Modex iOS `UserBubbleStyle`. */
enum class UserBubbleStyle(val key: String, val displayName: String) {
    INDIGO("indigo", "经典靛蓝"),
    GRAY("gray", "柔和灰"),
    BLUE("blue", "沉稳蓝"),
    ICEBLUE("iceblue", "雾蓝灰"),
    SAGE("sage", "松雾绿"),
    TEAL("teal", "深松石"),
    WARM("warm", "暖沙纸");

    fun colors(dark: Boolean): UserBubbleColors =
        when (this) {
            INDIGO ->
                UserBubbleColors(
                    background = if (dark) Color(0xff5e5ce6) else Color(0xff5856d6),
                    foreground = Color.White,
                    border = null,
                    isLightSurface = false,
                )
            GRAY ->
                if (dark)
                    UserBubbleColors(
                        background = Color(0xff2c2c2e),
                        foreground = Color(0xfff5f5f7),
                        border = Color.White.copy(alpha = 0.09f),
                        isLightSurface = false,
                    )
                else
                    UserBubbleColors(
                        background = Color(0xffe5e5ea),
                        foreground = Color(0xff1c1c1e),
                        border = Color.Black.copy(alpha = 0.06f),
                        isLightSurface = true,
                    )
            BLUE ->
                UserBubbleColors(
                    background = if (dark) Color(0xff2356c8) else Color(0xff2563eb),
                    foreground = Color.White,
                    border = null,
                    isLightSurface = false,
                )
            ICEBLUE ->
                if (dark)
                    UserBubbleColors(
                        background = Color(0xff1e2e44),
                        foreground = Color(0xffeaf2fd),
                        border = Color(0xff93c5fd).copy(alpha = 0.16f),
                        isLightSurface = false,
                    )
                else
                    UserBubbleColors(
                        background = Color(0xffdce9fa),
                        foreground = Color(0xff13294b),
                        border = Color(0xff2563eb).copy(alpha = 0.13f),
                        isLightSurface = true,
                    )
            SAGE ->
                if (dark)
                    UserBubbleColors(
                        background = Color(0xff1d3c31),
                        foreground = Color(0xffe9f5ee),
                        border = Color(0xff86efac).copy(alpha = 0.15f),
                        isLightSurface = false,
                    )
                else
                    UserBubbleColors(
                        background = Color(0xffdcefe3),
                        foreground = Color(0xff132b1e),
                        border = Color(0xff15803d).copy(alpha = 0.12f),
                        isLightSurface = true,
                    )
            TEAL ->
                if (dark)
                    UserBubbleColors(
                        background = Color(0xff15575c),
                        foreground = Color.White,
                        border = Color(0xff5eead4).copy(alpha = 0.12f),
                        isLightSurface = false,
                    )
                else
                    UserBubbleColors(
                        background = Color(0xff0e7478),
                        foreground = Color.White,
                        border = null,
                        isLightSurface = false,
                    )
            WARM ->
                if (dark)
                    UserBubbleColors(
                        background = Color(0xff322b23),
                        foreground = Color(0xfff5efe6),
                        border = Color(0xfffde68a).copy(alpha = 0.13f),
                        isLightSurface = false,
                    )
                else
                    UserBubbleColors(
                        background = Color(0xffefe8dc),
                        foreground = Color(0xff2a221a),
                        border = Color(0xff785a32).copy(alpha = 0.12f),
                        isLightSurface = true,
                    )
        }

    companion object {
        fun fromKey(raw: String?): UserBubbleStyle =
            when (raw?.trim()?.lowercase()) {
                "indigo", "靛蓝" -> INDIGO
                "gray", "grey", "浅灰", "柔和灰" -> GRAY
                "blue", "沉稳蓝" -> BLUE
                "iceblue", "雾蓝灰" -> ICEBLUE
                "sage", "松雾绿" -> SAGE
                "teal", "深松石" -> TEAL
                "warm", "暖沙纸" -> WARM
                else -> INDIGO
            }
    }
}

private val LocalPaint = staticCompositionLocalOf { Palette(false) }
val LocalFontScale = compositionLocalOf { 1.0f }
val LocalAppLanguage = compositionLocalOf { L10n.AppLang.SYSTEM }
val paint: Palette
    @Composable get() = LocalPaint.current
val RI
    get() = Icons.Rounded

@Composable
fun ModexStyle(dark: Boolean, fontScale: Float = 1.0f, content: @Composable () -> Unit) {
    val p = remember(dark) { Palette(dark) }
    val colors =
        (if (dark) darkColorScheme() else lightColorScheme()).copy(
            primary = p.accent,
            secondary = p.blue,
            surface = p.card,
            background = p.canvas,
            onBackground = p.ink,
            onSurface = p.ink,
            surfaceVariant = p.soft,
            onSurfaceVariant = p.sub,
            error = p.red,
            outline = p.muted,
            outlineVariant = p.line,
            surfaceTint = Color.Transparent,
        )
    MaterialTheme(colorScheme = colors) {
        CompositionLocalProvider(
            LocalPaint provides p,
            LocalFontScale provides fontScale,
            LocalContentColor provides p.ink,
            content = content,
        )
    }
}

@Composable
fun Label(
    text: String,
    size: Int = 15,
    color: Color = paint.ink,
    bold: Boolean = false,
    modifier: Modifier = Modifier,
    lines: Int = Int.MAX_VALUE,
    mono: Boolean = false,
    center: Boolean = false,
) {
    Text(
        text,
        modifier,
        color,
        fontSize = size.sp,
        fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal,
        fontFamily = if (mono) FontFamily.Monospace else FontFamily.Default,
        lineHeight = (size * 1.39).sp,
        textAlign = if (center) TextAlign.Center else TextAlign.Start,
        maxLines = lines,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
fun Glyph(
    icon: ImageVector,
    color: Color = paint.accent,
    size: Int = 20,
    desc: String? = null,
    modifier: Modifier = Modifier,
) {
    Icon(icon, desc, modifier.size(size.dp), tint = color)
}

@Composable
fun RoundButton(
    icon: ImageVector,
    description: String,
    tint: Color = paint.accent,
    size: Int = 43,
    enabled: Boolean = true,
    action: () -> Unit,
) {
    Box(
        Modifier.size(size.dp)
            .shadow(
                3.dp,
                CircleShape,
                ambientColor = Color.Black.copy(.15f),
                spotColor = Color.Black.copy(.09f),
            )
            .clip(CircleShape)
            .background(paint.card)
            .border(.65.dp, paint.line, CircleShape)
            .clickable(enabled = enabled, onClick = action),
        contentAlignment = Alignment.Center,
    ) {
        Glyph(icon, if (enabled) tint else paint.muted.copy(.5f), size * 55 / 100, description)
    }
}

@Composable
fun Pill(
    text: String,
    selected: Boolean = false,
    color: Color = paint.accent,
    icon: ImageVector? = null,
    modifier: Modifier = Modifier,
    click: (() -> Unit)? = null,
) {
    Row(
        modifier
            .clip(CircleShape)
            .background(if (selected) paint.brand else color.copy(.10f))
            .then(if (click == null) Modifier else Modifier.clickable(onClick = click))
            .padding(horizontal = 10.dp, vertical = if (click == null) 4.dp else 8.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val ink = if (selected) Color.White else color
        if (icon != null) Glyph(icon, ink, 15)
        Label(text, 12, ink, bold = true, lines = 1)
    }
}

@Composable
fun Solid(
    text: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    enabled: Boolean = true,
    color: Color = paint.brand,
    filled: Boolean = true,
    onClick: () -> Unit,
) {
    val tint = if (filled) Color.White else if (color == paint.brand) paint.accent else color
    Row(
        modifier
            .heightIn(min = 44.dp)
            .clip(RoundedCornerShape(13.dp))
            .background(if (!enabled) paint.line else if (filled) color else color.copy(.10f))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) {
            Glyph(icon, if (enabled) tint else paint.muted, 17)
            Spacer(Modifier.width(6.dp))
        }
        Label(text, 14, if (enabled) tint else paint.muted, true, lines = 2, center = true)
    }
}

@Composable
fun DividerLine(start: Int = 0) {
    HorizontalDivider(Modifier.padding(start = start.dp), thickness = .6.dp, color = paint.line)
}

@Composable
fun Panel(
    modifier: Modifier = Modifier,
    color: Color = paint.card,
    contents: @Composable ColumnScope.() -> Unit,
) {
    Column(
        modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(color),
        content = contents,
    )
}

@Composable
fun Heading(text: String) {
    Label(text, 14, paint.sub, true, Modifier.padding(start = 14.dp, top = 12.dp, bottom = 7.dp))
}

@Composable
fun Foot(text: String) {
    Label(text, 12, paint.sub, modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp))
}

@Composable
fun Line(
    text: String,
    detail: String = "",
    icon: ImageVector? = null,
    tint: Color = paint.ink,
    sub: String = "",
    end: @Composable (() -> Unit)? = null,
    detailTint: Color = paint.sub,
    click: (() -> Unit)? = null,
) {
    val density = androidx.compose.ui.platform.LocalDensity.current
    val screen = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp
    val stack =
        detail.isNotBlank() &&
            ((density.fontScale > 1.22f || screen < 368) && text.length + detail.length > 10 ||
                density.fontScale > 1.65f)
    Row(
        Modifier.fillMaxWidth()
            .then(if (click == null) Modifier else Modifier.clickable(onClick = click))
            .heightIn(min = 51.dp)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        if (icon != null) Glyph(icon)
        Column(Modifier.weight(1f)) {
            Label(text, 16, tint)
            if (sub.isNotBlank()) Label(sub, 12, paint.sub)
            if (stack) Label(detail, 14, detailTint, lines = 3)
        }
        if (detail.isNotBlank() && !stack)
            Label(detail, 14, detailTint, modifier = Modifier.widthIn(max = 183.dp), lines = 2)
        if (end != null) end() else if (click != null) Glyph(RI.ChevronRight, paint.muted, 18)
    }
}

@Composable
fun Toggle(text: String, value: Boolean, sub: String = "", changed: (Boolean) -> Unit) {
    Line(
        text,
        sub = sub,
        end = {
            Switch(
                value,
                onCheckedChange = changed,
                colors = SwitchDefaults.colors(checkedTrackColor = paint.green),
            )
        },
    ) {
        changed(!value)
    }
}

@Composable
fun Segment(
    values: List<String>,
    current: String,
    modifier: Modifier = Modifier,
    pick: (String) -> Unit,
) {
    val density = androidx.compose.ui.platform.LocalDensity.current
    BoxWithConstraints(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(paint.muted.copy(.14f))
            .padding(3.dp)
    ) {
        val minWidth =
            with(density) { (values.maxOfOrNull { it.length } ?: 0) * 13.sp.toDp().value } + 12f
        val scroll = values.size * minWidth > maxWidth.value
        Row(
            if (scroll) Modifier.horizontalScroll(rememberScrollState())
            else Modifier.fillMaxWidth()
        ) {
            values.forEach { text ->
                val active = text == current
                Label(
                    text,
                    13,
                    if (active) paint.ink else paint.sub,
                    active,
                    (if (scroll) Modifier.widthIn(min = minWidth.dp) else Modifier.weight(1f))
                        .clip(RoundedCornerShape(9.dp))
                        .background(if (active) paint.card else Color.Transparent)
                        .clickable { pick(text) }
                        .padding(vertical = 7.dp, horizontal = 2.dp),
                    lines = 1,
                    center = true,
                )
            }
        }
    }
}

@Composable
fun Input(
    value: String,
    onChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    maxLines: Int = 1,
    search: Boolean = false,
    background: Color = paint.soft,
    enabled: Boolean = true,
    font: Int = 15,
    keyboard: KeyboardOptions = KeyboardOptions.Default,
    trailing: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier
            .heightIn(min = 43.dp)
            .clip(RoundedCornerShape(if (maxLines == 1) 26.dp else 17.dp))
            .background(background)
            .border(.65.dp, paint.line, RoundedCornerShape(if (maxLines == 1) 26.dp else 17.dp))
            .padding(horizontal = 13.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        if (search) Glyph(RI.Search, paint.muted)
        Box(Modifier.weight(1f)) {
            BasicTextField(
                value,
                onChange,
                Modifier.fillMaxWidth(),
                singleLine = maxLines == 1,
                enabled = enabled,
                maxLines = maxLines,
                keyboardOptions = keyboard,
                textStyle =
                    TextStyle(color = paint.ink, fontSize = font.sp, lineHeight = (font * 1.38).sp),
                cursorBrush = SolidColor(paint.accent),
                decorationBox = { field ->
                    if (value.isEmpty()) Label(placeholder, font, paint.muted, lines = 1)
                    field()
                },
            )
        }
        if (search && value.isNotEmpty())
            Glyph(RI.Cancel, paint.muted, 20, "清空".loc, Modifier.clickable { onChange("") })
        trailing?.invoke()
    }
}

@Composable
internal fun shortWindow(): Boolean {
    val size = androidx.compose.ui.platform.LocalConfiguration.current
    return size.screenHeightDp < 500
}

@Composable
internal fun compactEditing(): Boolean =
    shortWindow() &&
        WindowInsets.ime.getBottom(androidx.compose.ui.platform.LocalDensity.current) > 0

/**
 * Safe-top-inset body wrapper for Modex Android bottom sheets (adapted from Multigravity's
 * `TallSheetBody`).
 *
 * The enclosing [ModalBottomSheet] runs edge-to-edge (`fillMaxSize()`, transparent container,
 * `RectangleShape`, `dragHandle = null`, `contentWindowInsets = { WindowInsets(0, 0, 0, 0) }`).
 * This body reserves a guaranteed transparent dismiss gap at the top that always clears the status
 * bar and display cutout (`maxOf(minTopInset, safeDrawingTop, 24.dp) + 10.dp`), draws the rounded
 * sheet card flush to the bottom edge, and applies safe navigation-bar + IME insets to the card's
 * inner content.
 */
@Composable
fun TallSheetBody(
    containerColor: Color,
    onDismiss: () -> Unit,
    minTopInset: Dp = 0.dp,
    minBottomInset: Dp = 0.dp,
    full: Boolean = true,
    content: @Composable ColumnScope.() -> Unit,
) {
    val dialogTopInset = WindowInsets.safeDrawing.asPaddingValues().calculateTopPadding()
    val dialogBottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val topGap = maxOf(minTopInset, dialogTopInset, 24.dp) + 10.dp
    val bottomInset = maxOf(minBottomInset, dialogBottomInset)

    Box(modifier = Modifier.fillMaxSize()) {
        // Transparent top safe-inset strip: always clears status bar & display cutout and dismisses on tap.
        Box(
            modifier =
                Modifier.fillMaxWidth()
                    .height(topGap)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = onDismiss,
                    )
        )
        if (full) {
            Column(
                modifier =
                    Modifier.align(Alignment.BottomCenter)
                        .fillMaxSize()
                        .padding(top = topGap)
                        .clip(RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp))
                        .background(containerColor)
                        .padding(bottom = bottomInset)
                        .imePadding(),
                content = content,
            )
        } else {
            Column(modifier = Modifier.fillMaxSize().padding(top = topGap)) {
                Box(
                    modifier =
                        Modifier.fillMaxWidth()
                            .weight(1f)
                            .clickable(
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                                onClick = onDismiss,
                            )
                )
                Column(
                    modifier =
                        Modifier.fillMaxWidth()
                            .heightIn(max = 560.dp)
                            .clip(RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp))
                            .background(containerColor)
                            .padding(bottom = bottomInset)
                            .imePadding(),
                    content = content,
                )
            }
        }
    }
}

/** Crisp top grab handle matching Multigravity Android's safe-inset bottom sheets. */
@Composable
fun SheetGrabHandle(color: Color = paint.muted.copy(alpha = 0.42f)) {
    Box(
        modifier = Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Box(modifier = Modifier.width(36.dp).height(5.dp).clip(CircleShape).background(color))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Sheet(
    title: String,
    dismiss: () -> Unit,
    full: Boolean = true,
    trailing: (@Composable () -> Unit)? = null,
    immersive: Boolean = false,
    leading: (@Composable () -> Unit)? = null,
    body: @Composable ColumnScope.() -> Unit,
) {
    val hostTopInset = WindowInsets.safeDrawing.asPaddingValues().calculateTopPadding()
    val hostBottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = state,
        sheetMaxWidth = Dp.Unspecified,
        containerColor = Color.Transparent,
        contentColor = paint.ink,
        shape = RectangleShape,
        tonalElevation = 0.dp,
        dragHandle = null,
        contentWindowInsets = { WindowInsets(0, 0, 0, 0) },
        modifier = Modifier.fillMaxSize(),
    ) {
        TallSheetBody(
            containerColor = paint.group,
            onDismiss = dismiss,
            minTopInset = hostTopInset,
            minBottomInset = hostBottomInset,
            full = full,
        ) {
            SheetGrabHandle()
            if (!immersive || !shortWindow())
                Box(Modifier.fillMaxWidth().height(45.dp), contentAlignment = Alignment.Center) {
                    if (leading != null)
                        Box(Modifier.align(Alignment.CenterStart).padding(start = 16.dp)) {
                            leading()
                        }
                    Label(
                        title,
                        17,
                        bold = true,
                        modifier =
                            Modifier.padding(
                                horizontal =
                                    if (leading == null && trailing == null) 16.dp else 62.dp
                            ),
                        lines = 1,
                    )
                    if (trailing != null)
                        Box(Modifier.align(Alignment.CenterEnd).padding(end = 16.dp)) { trailing() }
                }
            body()
        }
    }
}

@Composable
fun ScrollBody(content: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier.fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(start = 16.dp, end = 16.dp, bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
        content = content,
    )
}

@Composable
fun Confirm(
    title: String,
    body: String,
    accept: String,
    cancel: () -> Unit,
    danger: Boolean = false,
    ok: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = cancel,
        title = { Label(title, 19, bold = true) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) { Label(body, 15, paint.sub) }
        },
        confirmButton = {
            TextButton(onClick = ok) {
                Label(accept, 15, if (danger) paint.red else paint.accent, true)
            }
        },
        dismissButton = { TextButton(onClick = cancel) { Label("取消".loc, 15, paint.sub) } },
    )
}

@Composable
fun EditDialog(
    title: String,
    old: String,
    prompt: String,
    dismiss: () -> Unit,
    max: Int = 128,
    multiline: Boolean = false,
    onSave: (String) -> Unit,
) {
    var v by remember { mutableStateOf(old) }
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Label(title, 18, bold = true) },
        text = {
            Input(v, { if (it.length <= max) v = it }, prompt, maxLines = if (multiline) 6 else 1)
        },
        confirmButton = {
            TextButton(
                onClick = { onSave(v.trim()) },
                enabled = v.isNotBlank() && v.trim() != old,
            ) {
                Text("保存".loc)
            }
        },
        dismissButton = { TextButton(onClick = dismiss) { Text("取消".loc) } },
    )
}

@Composable
fun EmptyView(
    text: String,
    detail: String = "",
    icon: ImageVector = RI.ChatBubbleOutline,
    retry: (() -> Unit)? = null,
) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 26.dp, vertical = 35.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Glyph(icon, paint.muted, 35)
        Label(text, 16, paint.sub, true, center = true)
        if (detail.isNotEmpty()) Label(detail, 13, paint.sub, center = true)
        if (retry != null) TextButton(onClick = retry) { Text("重新加载".loc) }
    }
}

@Composable
fun Busy() =
    Box(Modifier.fillMaxWidth().padding(28.dp), contentAlignment = Alignment.Center) {
        CircularProgressIndicator(Modifier.size(23.dp), strokeWidth = 2.dp)
    }

@Composable
fun Fetch(key: Any?, load: suspend () -> Value, content: @Composable (Value) -> Unit) {
    var serial by remember { mutableIntStateOf(0) }
    var error by remember(key, serial) { mutableStateOf<String?>(null) }
    var result by remember(key, serial) { mutableStateOf<Value?>(null) }
    LaunchedEffect(key, serial) {
        try {
            result = load()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice().loc
        }
    }
    when {
        error != null -> EmptyView("暂时无法加载".loc, error.orEmpty(), RI.CloudOff) { serial++ }
        result == null -> Busy()
        else -> content(requireNotNull(result))
    }
}
