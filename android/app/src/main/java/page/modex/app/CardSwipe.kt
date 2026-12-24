package page.modex.app

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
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
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.*
import kotlin.math.abs
import kotlin.math.roundToInt

/** Same thresholds as Multigravity. Releasing a swipe never mutates a conversation. */
@Composable
internal fun CardSwipe(
    id: String,
    archived: Boolean,
    canManage: Boolean,
    pinned: Boolean,
    open: MutableState<String?>,
    pin: () -> Unit,
    archive: () -> Unit,
    content: @Composable (closeTray: () -> Boolean) -> Unit,
) {
    val dp = LocalDensity.current.density
    val tray = 89f * dp
    val canPin = !archived
    var side by remember(id, canManage) { mutableIntStateOf(0) }
    var drag by remember(id, canManage) { mutableStateOf<Float?>(null) }
    val resting = if (open.value == id) side * tray else 0f
    val animated by
        animateFloatAsState(
            drag ?: resting,
            animationSpec =
                if (drag != null) snap() else spring(stiffness = 760f, dampingRatio = 1f),
            label = "会话操作",
        )
    val offset = drag ?: animated
    fun close(): Boolean {
        val wasOpen = open.value != null
        side = 0
        open.value = null
        return wasOpen
    }
    Box(
        Modifier.fillMaxWidth().clipToBounds().pointerInput(id, canManage, canPin, dp) {
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false)
                val from = if (open.value == id) side * tray else 0f
                val right = if (canManage) tray else 0f
                val (low, high) = resolveConversationSwipeDragBounds(from, canPin, tray, right)
                val slop = viewConfiguration.touchSlop
                val gate = computeSwipeHorizontalSlopPx(slop, dp)
                val speed = VelocityTracker()
                speed.addPosition(down.uptimeMillis, down.position)
                try {
                    while (true) {
                        val p =
                            awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                        if (p.isConsumed) break
                        val delta = p.position - down.position
                        speed.addPosition(p.uptimeMillis, p.position)
                        if (drag == null) {
                            if (!p.pressed) break
                            when (
                                classifySwipeDirectionLock(
                                    delta.x,
                                    delta.y,
                                    gate,
                                    slop,
                                    high > from,
                                    low < from,
                                )
                            ) {
                                SwipeDirectionLock.LOCK_HORIZONTAL -> open.value = id
                                SwipeDirectionLock.UNDECIDED -> continue
                                SwipeDirectionLock.YIELD_VERTICAL -> break
                            }
                        }
                        p.consume()
                        val at = (from + delta.x).coerceIn(low, high)
                        drag = at
                        if (!p.pressed) {
                            val target =
                                resolveConversationSwipeTargetOffset(
                                    from,
                                    at,
                                    speed.calculateVelocity().x,
                                    canPin,
                                    tray,
                                    right,
                                    dp,
                                )
                            side = (target / tray).roundToInt()
                            if (side == 0) open.value = null
                            break
                        }
                    }
                } finally {
                    drag = null
                }
            }
        }
    ) {
        val left = offset > 0
        if (abs(offset) > 1f && (if (left) canPin else canManage)) {
            Box(
                Modifier.matchParentSize(),
                contentAlignment = if (left) Alignment.CenterStart else Alignment.CenterEnd,
            ) {
                val color = if (left) paint.orange else paint.brand
                val label =
                    if (left) (if (pinned) "取消置顶" else "置顶") else if (archived) "恢复" else "归档"
                Column(
                    Modifier.width((abs(offset) / dp).dp)
                        .fillMaxHeight()
                        .padding(horizontal = 3.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(color)
                        .clickable(enabled = open.value == id && side != 0 && drag == null) {
                            close()
                            if (left) pin() else archive()
                        },
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    if (abs(offset) > 46 * dp) {
                        Glyph(
                            if (left) RI.PushPin else if (archived) RI.Unarchive else RI.Archive,
                            Color.White,
                            19,
                        )
                        Label(label, 12, Color.White, true, lines = 1)
                    }
                }
            }
        }
        Box(Modifier.offset { IntOffset(offset.roundToInt(), 0) }) { content(::close) }
    }
}
