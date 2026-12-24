package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException

// Adapted from Multigravity's GatewaySlidePickerOverlay and the iOS HostSlidePicker.
// Keep the card in the list column on tablets, including while the title is collapsed.
internal data class HostMenu(
    val left: Float,
    val top: Float,
    val width: Float,
    val count: Int,
    val dp: Float,
) {
    val height = (61f + 52f * count) * dp

    fun index(x: Float, y: Float): Int? {
        if (x !in left..(left + width) || y !in top..(top + height)) return null
        return (((y - top) / dp - 6f).coerceAtLeast(0f) / 52f).toInt().coerceAtMost(count)
    }
}

internal fun Snapshot.hostStatus(): String {
    if (access.changed) return "授权已暂停"
    if (!connected) return "未连接"
    val partial = if (cursor.isEmpty()) "" else "+"
    val pending = chats.count { it.category() == "待处理" }
    val active = chats.count { it.category() == "运行中" }
    val unread = chats.count { it.flag("unread") }
    return listOfNotNull(
            "$pending$partial 待确认".takeIf { pending > 0 },
            "$active$partial 工作中".takeIf { active > 0 },
            "$unread$partial 未读".takeIf { unread > 0 && pending == 0 },
        )
        .joinToString(" · ")
        .ifEmpty { if (partial.isEmpty()) "空闲" else "已连接" }
}

@Composable
private fun HostStatus(m: Mobile, d: Device, selected: Boolean) {
    // Don't fetch models, account metadata or chat bodies for an inactive device.
    val foreground = m.foreground
    var other by remember(d.id, foreground) { mutableStateOf<String?>(null) }
    LaunchedEffect(d.id, selected, foreground) {
        if (!selected && foreground) {
            other =
                try {
                    Gateway(d).state().hostStatus()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    "未连接"
                }
        }
    }
    val status =
        if (!selected) other
        else if (m.issue != null && m.session?.access?.changed != true) "未连接"
        else m.session?.snapshot?.hostStatus()
    if (status == null)
        CircularProgressIndicator(Modifier.size(13.dp), color = paint.sub, strokeWidth = 1.5.dp)
    else
        Label(
            status,
            11,
            when {
                status == "未连接" || status == "授权已暂停" || "待确认" in status -> paint.orange
                "工作中" in status || "未读" in status -> paint.accent
                else -> paint.sub
            },
            lines = 1,
        )
}

@Composable
fun HostTitle(m: Mobile, collapsed: Boolean = false, manage: () -> Unit) {
    val devices = m.hosts.devices
    val ids = devices.map { it.id }
    val active = m.hosts.active
    val density = LocalDensity.current
    val dp = density.density
    val config = LocalConfiguration.current
    val haptic = LocalHapticFeedback.current
    val show = m.prefs.bool("hostTitle", true) && ids.size > 1
    val title = if (show) m.active?.label.orEmpty() else "Modex"
    var anchor by remember { mutableStateOf(androidx.compose.ui.geometry.Rect.Zero) }
    val width = minOf(320f, config.screenWidthDp - 28f) * dp
    val left =
        (if (collapsed) anchor.center.x - width / 2 else anchor.left).coerceIn(
            14 * dp,
            (config.screenWidthDp * dp - width - 14 * dp).coerceAtLeast(14 * dp),
        )
    val menu = HostMenu(left, anchor.bottom + 8 * dp, width, ids.size, dp)
    val fits = menu.top + menu.height <= (config.screenHeightDp - 28) * dp
    var visible by remember { mutableStateOf(false) }
    var dragging by remember { mutableStateOf(false) }
    var hover by remember { mutableStateOf<Int?>(null) }
    val blocked = m.pairing || m.session?.busy == true
    fun hide() {
        visible = false
        dragging = false
        hover = null
    }
    fun pulse() {
        if (m.prefs.bool("haptic", true)) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
    }
    fun select(index: Int) {
        hide()
        if (blocked) return
        val id = ids.getOrNull(index)
        if (id == null) manage()
        else if (active != id) {
            pulse()
            m.select(id)
        }
    }
    fun open() {
        if (blocked) return
        if (fits) visible = true else manage()
    }
    LaunchedEffect(blocked, m.foreground, fits) { if (blocked || !m.foreground || !fits) hide() }
    Box(
        Modifier.fillMaxWidth()
            .heightIn(min = if (collapsed) 39.dp else 44.dp)
            .onGloballyPositioned { anchor = it.boundsInWindow() }
            .semantics {
                role = Role.Button
                onClick("切换主机") {
                    open()
                    true
                }
                onLongClick("管理主机") {
                    manage()
                    true
                }
            }
            .pointerInput(ids, active, anchor, blocked, menu, fits) {
                if (blocked) return@pointerInput
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val slop = viewConfiguration.touchSlop
                    // A vertical drag still belongs to the list, until long press has fired.
                    val tap =
                        withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
                            var horizontal = false
                            var tapped = false
                            while (true) {
                                val p =
                                    awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                                        ?: break
                                if (p.isConsumed) break
                                val move = p.position - down.position
                                if (!horizontal && abs(move.y) > slop && abs(move.y) >= abs(move.x))
                                    break
                                if (abs(move.x) > slop) horizontal = true
                                if (horizontal || !p.pressed) p.consume()
                                if (!p.pressed) {
                                    if (!horizontal) tapped = true
                                    else if (ids.size > 1 && abs(move.x) >= 50 * dp) {
                                        val step = if (move.x < 0) 1 else -1
                                        select((ids.indexOf(active) + step + ids.size) % ids.size)
                                    }
                                    break
                                }
                            }
                            tapped
                        }
                    if (tap != null) {
                        if (tap) open()
                        return@awaitEachGesture
                    }
                    if (!fits) {
                        manage()
                        return@awaitEachGesture
                    }
                    pulse()
                    dragging = true
                    visible = true
                    var entered = false
                    try {
                        while (true) {
                            val p =
                                awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                                    ?: break
                            if (p.isConsumed) break
                            p.consume()
                            val next =
                                menu.index(anchor.left + p.position.x, anchor.top + p.position.y)
                            if (next != hover && next != null) {
                                pulse()
                                entered = true
                            }
                            hover = next
                            if (!p.pressed) {
                                dragging = false
                                when {
                                    next != null -> select(next)
                                    entered -> hide()
                                }
                                break
                            }
                        }
                    } finally {
                        if (dragging) hide()
                    }
                }
            },
        contentAlignment = if (collapsed) Alignment.Center else Alignment.CenterStart,
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Label(
                title,
                if (collapsed) 17 else 32,
                bold = true,
                modifier = Modifier.weight(1f, false),
                lines = 1,
            )
            if (ids.size > 1 || collapsed)
                Glyph(
                    if (visible) RI.ExpandLess else RI.ExpandMore,
                    paint.muted,
                    if (collapsed) 16 else 23,
                )
        }
        if (visible) {
            val provider =
                remember(menu) {
                    object : PopupPositionProvider {
                        override fun calculatePosition(
                            anchorBounds: IntRect,
                            windowSize: IntSize,
                            layoutDirection: LayoutDirection,
                            popupContentSize: IntSize,
                        ) = IntOffset(menu.left.roundToInt(), menu.top.roundToInt())
                    }
                }
            Popup(provider, ::hide, PopupProperties(focusable = !dragging)) {
                Column(
                    Modifier.width(with(density) { width.toDp() })
                        .shadow(14.dp, RoundedCornerShape(22.dp))
                        .clip(RoundedCornerShape(22.dp))
                        .background(paint.card)
                        .border(.7.dp, paint.line, RoundedCornerShape(22.dp))
                        .padding(6.dp)
                ) {
                    devices.forEachIndexed { i, d ->
                        key(d.id) {
                            val selected = active == d.id
                            val tint = if (selected) paint.accent else paint.ink
                            Row(
                                Modifier.fillMaxWidth()
                                    .height(48.dp)
                                    .clip(RoundedCornerShape(14.dp))
                                    .background(
                                        if (hover == i) paint.accent.copy(.19f)
                                        else if (selected) paint.accent.copy(.08f)
                                        else Color.Transparent
                                    )
                                    .clickable { select(i) }
                                    .padding(horizontal = 9.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(7.dp),
                            ) {
                                Glyph(RI.Computer, tint, 19)
                                Label(d.label, 15, tint, true, Modifier.weight(1f), 1)
                                Box(Modifier.widthIn(max = 130.dp)) { HostStatus(m, d, selected) }
                                if (selected) Glyph(RI.Check, paint.accent, 17)
                            }
                            if (i < ids.lastIndex) Spacer(Modifier.height(4.dp))
                        }
                    }
                    Box(Modifier.height(9.dp), contentAlignment = Alignment.Center) {
                        DividerLine(10)
                    }
                    Row(
                        Modifier.fillMaxWidth()
                            .height(44.dp)
                            .clip(RoundedCornerShape(14.dp))
                            .background(
                                if (hover == ids.size) paint.accent.copy(.16f)
                                else Color.Transparent
                            )
                            .clickable { select(ids.size) }
                            .padding(horizontal = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                    ) {
                        Glyph(RI.AddCircle, paint.accent, 20)
                        Label("添加或管理主机", 15, paint.accent, true)
                    }
                }
            }
        }
    }
}
