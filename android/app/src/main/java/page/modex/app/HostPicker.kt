package page.modex.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import java.util.Collections
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

// Adapted from Multigravity's GatewaySlidePickerOverlay and Modex iOS HostTitle / HostSlidePicker.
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

data class HostSummaryEntry(
    val running: Int,
    val action: Int,
    val unread: Int,
    val connected: Boolean,
    val partial: Boolean,
    val paused: Boolean,
    val platform: String,
    val failed: Boolean,
    val updatedAtMs: Long,
) {
    companion object {
        fun fromSnapshot(snapshot: Snapshot, nowMs: Long = System.currentTimeMillis()): HostSummaryEntry {
            val runningCount = snapshot.chats.count { it.category() == "运行中" }
            val loadedAttention = snapshot.chats.count { it.category() == "待处理" }
            val actionCount = maxOf(loadedAttention, snapshot.pendingAttention)
            val unreadCount = snapshot.chats.count { it.flag("unread") }
            return HostSummaryEntry(
                running = runningCount,
                action = actionCount,
                unread = unreadCount,
                connected = snapshot.connected,
                partial = snapshot.cursor.isNotEmpty(),
                paused = snapshot.access.changed,
                platform = snapshot.platform,
                failed = false,
                updatedAtMs = nowMs,
            )
        }

        fun failed(
            previousPlatform: String = "",
            nowMs: Long = System.currentTimeMillis(),
        ): HostSummaryEntry =
            HostSummaryEntry(
                running = 0,
                action = 0,
                unread = 0,
                connected = false,
                partial = false,
                paused = false,
                platform = previousPlatform,
                failed = true,
                updatedAtMs = nowMs,
            )
    }
}

/**
 * Shared lightweight cache of per-host runtime summaries (OS platform, running/pending/unread counts)
 * populated from active snapshots and periodic 45s background probes of inactive hosts.
 */
object HostSummaryCache {
    var entries by mutableStateOf<Map<String, HostSummaryEntry>>(emptyMap())
        private set

    private val inFlight = Collections.synchronizedSet(HashSet<String>())

    fun summary(deviceId: String): HostSummaryEntry? = entries[deviceId]

    fun record(deviceId: String, snapshot: Snapshot, nowMs: Long = System.currentTimeMillis()) {
        if (deviceId.isBlank()) return
        entries = entries + (deviceId to HostSummaryEntry.fromSnapshot(snapshot, nowMs))
    }

    fun recordFailure(deviceId: String, nowMs: Long = System.currentTimeMillis()) {
        if (deviceId.isBlank()) return
        val prevPlatform = entries[deviceId]?.platform.orEmpty()
        entries = entries + (deviceId to HostSummaryEntry.failed(prevPlatform, nowMs))
    }

    fun clear() {
        entries = emptyMap()
        inFlight.clear()
    }

    fun hasPendingActionOnInactiveHost(hosts: Hosts): Boolean {
        if (hosts.devices.size <= 1) return false
        return hosts.devices.any { device ->
            device.id != hosts.active && (entries[device.id]?.action ?: 0) > 0
        }
    }

    suspend fun refreshInactive(hosts: Hosts, force: Boolean = false) {
        if (hosts.devices.size <= 1) return
        val nowMs = System.currentTimeMillis()
        val targets =
            hosts.devices.filter { device ->
                if (device.id == hosts.active) return@filter false
                if (device.id in inFlight) return@filter false
                val existing = entries[device.id]
                if (!force && existing != null && nowMs - existing.updatedAtMs < 25_000L) {
                    return@filter false
                }
                true
            }
        if (targets.isEmpty()) return
        targets.forEach { inFlight.add(it.id) }
        try {
            val results =
                coroutineScope {
                    targets
                        .map { target ->
                            async(Dispatchers.IO) {
                                val snap =
                                    try {
                                        Gateway(target).state()
                                    } catch (e: CancellationException) {
                                        throw e
                                    } catch (_: Exception) {
                                        null
                                    }
                                target.id to snap
                            }
                        }
                        .awaitAll()
                }
            for ((deviceId, snap) in results) {
                if (snap != null) record(deviceId, snap) else recordFailure(deviceId)
            }
        } finally {
            targets.forEach { inFlight.remove(it.id) }
        }
    }

    fun platformIcon(platform: String?): ImageVector {
        val normalized = platform?.trim()?.lowercase().orEmpty()
        return when {
            normalized.contains("darwin") || normalized.contains("mac") -> RI.LaptopMac
            normalized.contains("win") -> RI.DesktopWindows
            normalized.contains("linux") -> RI.Dns
            else -> RI.LaptopMac
        }
    }
}

internal fun resolveHomeTitleText(
    useHostTitle: Boolean,
    activeLabel: String?,
): String {
    if (!useHostTitle) return "Modex"
    return activeLabel?.trim()?.takeIf { it.isNotEmpty() } ?: "Modex"
}

internal fun shouldShowHostChevron(hostCount: Int): Boolean = hostCount > 1

internal fun shouldShowInactiveHostPendingDot(
    hostCount: Int,
    collapsed: Boolean,
    hasInactivePending: Boolean,
): Boolean = hostCount > 1 && collapsed && hasInactivePending

internal fun Snapshot.hostStatus(): String {
    if (access.changed) return "账号已切换".loc
    if (!connected) return "未连接".loc
    val partial = if (cursor.isEmpty()) "" else "+"
    val pending = maxOf(chats.count { it.category() == "待处理" }, pendingAttention)
    val active = chats.count { it.category() == "运行中" }
    val unread = chats.count { it.flag("unread") }
    return listOfNotNull(
            "$pending$partial ${"待确认".loc}".takeIf { pending > 0 },
            "$active$partial ${"工作中".loc}".takeIf { active > 0 },
            "$unread$partial ${"未读".loc}".takeIf { unread > 0 && pending == 0 },
        )
        .joinToString(" · ")
        .ifEmpty { if (partial.isEmpty()) "空闲".loc else "已连接".loc }
}

@Composable
private fun HostStatusPill(text: String, color: Color) {
    Text(
        text = text,
        color = color,
        fontSize = 10.5.sp,
        fontWeight = FontWeight.SemiBold,
        maxLines = 1,
        softWrap = false,
        modifier =
            Modifier.clip(CircleShape)
                .background(color.copy(alpha = 0.14f))
                .padding(horizontal = 6.dp, vertical = 2.dp),
    )
}

@Composable
private fun HostStatusCapsules(m: Mobile, d: Device, selected: Boolean) {
    val activeSnapshot = if (selected) m.session?.snapshot else null
    val entry =
        if (selected && activeSnapshot != null) {
            HostSummaryEntry.fromSnapshot(activeSnapshot)
        } else {
            HostSummaryCache.summary(d.id)
        }

    LaunchedEffect(d.id, selected, m.foreground) {
        if (!selected && m.foreground && HostSummaryCache.summary(d.id) == null) {
            try {
                val snap = withContext(Dispatchers.IO) { Gateway(d).state() }
                HostSummaryCache.record(d.id, snap)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                HostSummaryCache.recordFailure(d.id)
            }
        }
    }

    val offlineSelected = selected && m.issue != null && m.session?.access?.changed != true
    when {
        entry?.paused == true -> HostStatusPill("账号已切换".loc, paint.orange)
        offlineSelected -> HostStatusPill("未连接".loc, paint.slate)
        entry != null && entry.connected -> {
            if (entry.action > 0 || entry.running > 0 || entry.unread > 0) {
                val more = if (entry.partial) "+" else ""
                Row(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (entry.action > 0) {
                        HostStatusPill("${entry.action}$more ${"待确认".loc}", paint.amber)
                    }
                    if (entry.running > 0) {
                        HostStatusPill("${entry.running}$more ${"工作中".loc}", paint.blue)
                    }
                    if (entry.unread > 0 && entry.action == 0) {
                        HostStatusPill("${entry.unread}$more ${"未读".loc}", paint.accent)
                    }
                }
            } else {
                Label(
                    if (entry.partial) "已连接".loc else "空闲".loc,
                    11,
                    paint.sub,
                    lines = 1,
                )
            }
        }
        !selected && entry == null -> {
            CircularProgressIndicator(Modifier.size(13.dp), color = paint.sub, strokeWidth = 1.5.dp)
        }
        else -> HostStatusPill("未连接".loc, paint.slate)
    }
}

@Composable
fun HostTitle(
    m: Mobile,
    collapsed: Boolean = false,
    gestureEnabled: Boolean = true,
    manage: () -> Unit,
) {
    val devices = if (m.isDemoMode) listOfNotNull(m.active) else m.hosts.devices
    val ids = devices.map { it.id }
    val active = m.active?.id.orEmpty()
    val multiHost = shouldShowHostChevron(ids.size)
    val density = LocalDensity.current
    val dp = density.density
    val config = LocalConfiguration.current
    val haptic = LocalHapticFeedback.current

    // Record active host summary whenever snapshot updates
    val currentSnapshot = m.session?.snapshot
    LaunchedEffect(active, currentSnapshot) {
        if (active.isNotBlank() && currentSnapshot != null) {
            HostSummaryCache.record(active, currentSnapshot)
        }
    }

    // Periodic 45s inactive host probe while foregrounded and multi-host (run once from collapsed/expanded)
    LaunchedEffect(m.foreground, active, ids.size, collapsed, m.isDemoMode) {
        if (m.isDemoMode || !collapsed || !m.foreground || ids.size <= 1) return@LaunchedEffect
        while (true) {
            HostSummaryCache.refreshInactive(m.hosts, force = false)
            delay(45_000L)
        }
    }

    val title = resolveHomeTitleText(m.prefs.hostTitle, m.session?.host ?: m.active?.label)
    val hasPendingAction =
        !m.isDemoMode &&
            shouldShowInactiveHostPendingDot(
                hostCount = ids.size,
                collapsed = collapsed,
                hasInactivePending = HostSummaryCache.hasPendingActionOnInactiveHost(m.hosts),
            )

    var anchor by remember { mutableStateOf(Rect.Zero) }
    val widthPx = minOf(336f, (config.screenWidthDp - 28f).coerceAtLeast(220f)) * dp
    val leftPx =
        (if (collapsed) anchor.center.x - widthPx / 2f else anchor.left).coerceIn(
            14f * dp,
            (config.screenWidthDp * dp - widthPx - 14f * dp).coerceAtLeast(14f * dp),
        )
    val topPx = (anchor.bottom + 8f * dp).coerceAtLeast(54f * dp)
    val maxPopupHeightPx =
        ((config.screenHeightDp * dp) - topPx - 28f * dp).coerceAtLeast(180f * dp)
    val menu = HostMenu(leftPx, topPx, widthPx, ids.size, dp)

    var visible by remember { mutableStateOf(false) }
    var dragging by remember { mutableStateOf(false) }
    var hover by remember { mutableStateOf<Int?>(null) }
    var horizontalDragPx by remember { mutableFloatStateOf(0f) }
    var renamingDevice by remember { mutableStateOf<Device?>(null) }
    var removingDevice by remember { mutableStateOf<Device?>(null) }

    val animatedDragX by
        animateFloatAsState(
            targetValue = horizontalDragPx,
            animationSpec = spring(dampingRatio = 0.8f, stiffness = Spring.StiffnessMedium),
            label = "hostTitleHorizontalDrag",
        )
    val chevronRotation by
        animateFloatAsState(
            targetValue = if (visible) 180f else 0f,
            animationSpec = spring(dampingRatio = 0.82f, stiffness = Spring.StiffnessMediumLow),
            label = "hostTitleChevronRotation",
        )

    val blocked = m.pairing || m.session?.busy == true

    fun hide() {
        visible = false
        dragging = false
        hover = null
    }

    fun pulse() {
        if (m.prefs.bool("haptic", true)) {
            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        }
    }

    fun switchToHost(target: Device) {
        if (blocked || active == target.id) return
        pulse()
        m.select(target.id)
        m.showSwitchBanner("已切换至 %s".loc(target.label), 1800L)
    }

    fun selectIndex(index: Int) {
        hide()
        if (blocked) return
        val target = devices.getOrNull(index)
        if (target == null) manage() else switchToHost(target)
    }

    fun openInteractive() {
        if (blocked || !multiHost) return
        visible = true
    }

    LaunchedEffect(visible) {
        if (visible && multiHost) {
            HostSummaryCache.refreshInactive(m.hosts, force = true)
        }
    }

    LaunchedEffect(blocked, m.foreground, gestureEnabled) {
        if (blocked || !m.foreground || !gestureEnabled) hide()
    }

    val maxDampedPx = 14f * dp
    val swipeTriggerPx = 36f * dp
    val quickFlickPx = 20f * dp

    Box(
        Modifier.fillMaxWidth()
            .heightIn(min = if (collapsed) 39.dp else 46.dp)
            .onGloballyPositioned { anchor = it.boundsInWindow() }
            .semantics {
                role = if (multiHost) Role.Button else Role.Tab
                if (multiHost) {
                    onClick("切换主机".loc) {
                        openInteractive()
                        true
                    }
                }
                onLongClick("管理主机".loc) {
                    manage()
                    true
                }
            }
            .pointerInput(ids, active, anchor, blocked, menu, multiHost, gestureEnabled) {
                if (blocked || !gestureEnabled) return@pointerInput
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val downPos = down.position
                    val downTimeMs = down.uptimeMillis
                    val slop = viewConfiguration.touchSlop
                    var movedBeyondSlop = false
                    var startedHorizontal = false
                    var firstDx = 0f
                    var releasedEarly = false

                    val holdOutcome =
                        withTimeoutOrNull(220L) {
                            while (true) {
                                val p =
                                    awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                                        ?: break
                                if (p.isConsumed) break
                                if (!p.pressed) {
                                    releasedEarly = true
                                    break
                                }
                                val move = p.position - downPos
                                if (abs(move.y) > slop && abs(move.y) >= abs(move.x)) {
                                    movedBeyondSlop = true
                                    break
                                }
                                if (abs(move.x) > slop) {
                                    movedBeyondSlop = true
                                    if (multiHost && abs(move.x) > abs(move.y) * 1.35f) {
                                        startedHorizontal = true
                                        firstDx = move.x
                                        p.consume()
                                    }
                                    break
                                }
                            }
                        }

                    if (startedHorizontal) {
                        var triggered = false
                        horizontalDragPx = (firstDx * 0.35f).coerceIn(-maxDampedPx, maxDampedPx)
                        if (abs(firstDx) >= swipeTriggerPx) {
                            triggered = true
                            val step = if (firstDx < 0f) 1 else -1
                            val nextIdx = (ids.indexOf(active) + step + ids.size) % ids.size
                            devices.getOrNull(nextIdx)?.let(::switchToHost)
                        }
                        try {
                            while (true) {
                                val p =
                                    awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                                        ?: break
                                val dx = p.position.x - downPos.x
                                if (!p.pressed) {
                                    p.consume()
                                    val elapsed = p.uptimeMillis - downTimeMs
                                    if (!triggered && abs(dx) >= quickFlickPx && elapsed <= 260L) {
                                        val step = if (dx < 0f) 1 else -1
                                        val nextIdx =
                                            (ids.indexOf(active) + step + ids.size) % ids.size
                                        devices.getOrNull(nextIdx)?.let(::switchToHost)
                                    }
                                    break
                                }
                                p.consume()
                                horizontalDragPx = (dx * 0.35f).coerceIn(-maxDampedPx, maxDampedPx)
                                if (!triggered && abs(dx) >= swipeTriggerPx) {
                                    triggered = true
                                    val step = if (dx < 0f) 1 else -1
                                    val nextIdx =
                                        (ids.indexOf(active) + step + ids.size) % ids.size
                                    devices.getOrNull(nextIdx)?.let(::switchToHost)
                                }
                            }
                        } finally {
                            horizontalDragPx = 0f
                        }
                        return@awaitEachGesture
                    }

                    if (releasedEarly) {
                        if (!movedBeyondSlop && multiHost) {
                            openInteractive()
                        }
                        return@awaitEachGesture
                    }
                    if (movedBeyondSlop || holdOutcome != null) {
                        return@awaitEachGesture
                    }

                    // Long press fired: on single-host directly open add/manage host; on multi-host open slide picker
                    pulse()
                    if (!multiHost) {
                        manage()
                        return@awaitEachGesture
                    }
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
                            val pointY = anchor.top + p.position.y
                            // Match rows purely by vertical band so thumb can slide beside names
                            val next =
                                if (pointY in (menu.top - 2f * dp)..(menu.top + minOf(menu.height, maxPopupHeightPx) + 20f * dp)) {
                                    (((pointY - menu.top) / dp - 6f).coerceAtLeast(0f) / 52f)
                                        .toInt()
                                        .coerceAtMost(ids.size)
                                } else {
                                    null
                                }
                            if (next != hover && next != null) {
                                pulse()
                                entered = true
                            }
                            hover = next
                            if (!p.pressed) {
                                dragging = false
                                when {
                                    next != null -> selectIndex(next)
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
        Row(
            modifier = Modifier.graphicsLayer { translationX = animatedDragX },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = title,
                color = paint.ink,
                fontSize = if (collapsed) 17.sp else 30.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false),
            )
            // CRITICAL FIX: Strictly hide dropdown triangle AND amber dot when ids.size <= 1!
            if (multiHost) {
                Glyph(
                    icon = RI.KeyboardArrowDown,
                    color = paint.muted,
                    size = if (collapsed) 17 else 23,
                    desc = "切换主机".loc,
                    modifier = Modifier.graphicsLayer { rotationZ = chevronRotation },
                )
                if (hasPendingAction) {
                    Box(
                        Modifier.size(5.5.dp)
                            .clip(CircleShape)
                            .background(paint.amber)
                    )
                }
            }
        }

        if (visible && multiHost) {
            val provider =
                remember(leftPx, topPx) {
                    object : PopupPositionProvider {
                        override fun calculatePosition(
                            anchorBounds: IntRect,
                            windowSize: IntSize,
                            layoutDirection: LayoutDirection,
                            popupContentSize: IntSize,
                        ) = IntOffset(leftPx.roundToInt(), topPx.roundToInt())
                    }
                }
            Popup(provider, ::hide, PopupProperties(focusable = !dragging)) {
                Column(
                    Modifier.width(with(density) { widthPx.toDp() })
                        .heightIn(max = with(density) { maxPopupHeightPx.toDp() })
                        .shadow(14.dp, RoundedCornerShape(18.dp))
                        .clip(RoundedCornerShape(18.dp))
                        .background(paint.card)
                        .border(0.8.dp, paint.line, RoundedCornerShape(18.dp))
                        .verticalScroll(rememberScrollState())
                        .padding(6.dp)
                ) {
                    devices.forEachIndexed { i, d ->
                        key(d.id) {
                            val selected = active == d.id
                            val isHovered = hover == i
                            val platform =
                                if (selected) {
                                    currentSnapshot?.platform?.ifBlank {
                                        HostSummaryCache.summary(d.id)?.platform
                                    }
                                } else {
                                    HostSummaryCache.summary(d.id)?.platform
                                }
                            val osIcon = HostSummaryCache.platformIcon(platform)
                            var rowMenuOpen by remember { mutableStateOf(false) }

                            Row(
                                Modifier.fillMaxWidth()
                                    .height(48.dp)
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(
                                        when {
                                            isHovered -> paint.accent.copy(alpha = 0.19f)
                                            selected -> paint.accent.copy(alpha = 0.09f)
                                            else -> Color.Transparent
                                        }
                                    )
                                    .border(
                                        width = if (isHovered) 1.1.dp else if (selected) 0.7.dp else 0.dp,
                                        color =
                                            when {
                                                isHovered -> paint.accent.copy(alpha = 0.45f)
                                                selected -> paint.accent.copy(alpha = 0.22f)
                                                else -> Color.Transparent
                                            },
                                        shape = RoundedCornerShape(12.dp),
                                    )
                                    .clickable { selectIndex(i) }
                                    .padding(start = 8.dp, end = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Box(
                                    Modifier.size(28.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(
                                            if (selected || isHovered) paint.accent.copy(alpha = 0.16f)
                                            else paint.soft
                                        ),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Glyph(
                                        osIcon,
                                        if (selected || isHovered) paint.accent else paint.sub,
                                        15,
                                    )
                                }
                                Row(
                                    Modifier.weight(1f),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Label(
                                        d.label,
                                        14,
                                        if (selected || isHovered) paint.ink else paint.ink,
                                        bold = selected || isHovered,
                                        modifier = Modifier.weight(1f, fill = false),
                                        lines = 1,
                                    )
                                    if (selected) Glyph(RI.Check, paint.accent, 14)
                                }
                                HostStatusCapsules(m, d, selected)
                                Box {
                                    Box(
                                        Modifier.size(28.dp)
                                            .clip(CircleShape)
                                            .clickable { rowMenuOpen = true },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Glyph(RI.MoreHoriz, paint.muted, 16, "更多操作".loc)
                                    }
                                    DropdownMenu(
                                        expanded = rowMenuOpen,
                                        onDismissRequest = { rowMenuOpen = false },
                                        containerColor = paint.card,
                                    ) {
                                        MenuEntry("重命名主机".loc, RI.DriveFileRenameOutline) {
                                            rowMenuOpen = false
                                            hide()
                                            renamingDevice = d
                                        }
                                        MenuEntry("移除此主机".loc, RI.Delete, danger = true) {
                                            rowMenuOpen = false
                                            hide()
                                            removingDevice = d
                                        }
                                    }
                                }
                            }
                            if (i < ids.lastIndex) Spacer(Modifier.height(4.dp))
                        }
                    }
                    Box(Modifier.height(9.dp), contentAlignment = Alignment.Center) {
                        DividerLine(8)
                    }
                    Row(
                        Modifier.fillMaxWidth()
                            .height(44.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(
                                if (hover == ids.size) paint.accent.copy(alpha = 0.16f)
                                else Color.Transparent
                            )
                            .clickable { selectIndex(ids.size) }
                            .padding(horizontal = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Glyph(RI.AddCircle, paint.accent, 19)
                        Label("添加或管理主机".loc, 14, paint.accent, true)
                    }
                }
            }
        }
    }

    renamingDevice?.let { target ->
        EditDialog(
            title = "重命名主机".loc,
            old = target.label,
            prompt = "显示名称".loc,
            dismiss = { renamingDevice = null },
            max = 48,
        ) { newName ->
            m.rename(target.id, newName)
            renamingDevice = null
        }
    }

    removingDevice?.let { target ->
        AlertDialog(
            onDismissRequest = { removingDevice = null },
            containerColor = paint.card,
            title = { Label("解除与「%s」的配对？".loc(target.label), 18, bold = true) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Label(
                        "通知电脑会同时从网关移除该设备。如果只从手机移除，仍需在电脑端管理页手动移除。".loc,
                        14,
                        paint.sub,
                    )
                    TextButton(
                        onClick = {
                            removingDevice = null
                            m.remove(target, false)
                        }
                    ) {
                        Text("仅从手机移除".loc, color = paint.red)
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        removingDevice = null
                        m.remove(target, true)
                    }
                ) {
                    Text("通知电脑并移除".loc, color = paint.red)
                }
            },
            dismissButton = {
                TextButton(onClick = { removingDevice = null }) { Text("取消".loc) }
            },
        )
    }
}

@Composable
internal fun BoxScope.HostSwitchToastBanner(bannerText: String?) {
    AnimatedVisibility(
        visible = !bannerText.isNullOrBlank(),
        enter = slideInVertically { -it } + fadeIn(),
        exit = slideOutVertically { -it } + fadeOut(),
        modifier = Modifier.align(Alignment.TopCenter).padding(top = 10.dp),
    ) {
        Surface(
            shape = CircleShape,
            color = paint.card.copy(alpha = 0.96f),
            shadowElevation = 8.dp,
            tonalElevation = 0.dp,
        ) {
            Row(
                modifier =
                    Modifier.border(0.8.dp, paint.line, CircleShape)
                        .padding(horizontal = 14.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Glyph(RI.CheckCircle, paint.accent, 15)
                Label(bannerText.orEmpty(), 13, paint.ink, bold = true, lines = 1)
            }
        }
    }
}
