package page.modex.app

import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*
import kotlin.math.abs

internal const val CARD_SWIPE_LEFT_TRAY_DP = 72f
internal const val CARD_SWIPE_RIGHT_TRAY_DP = 124f
internal const val CARD_SWIPE_ACTION_GAP_DP = 10f

/**
 * Tightened MGY-aligned swipe action container:
 * - 72.dp leading pin/unpin tray, 124.dp trailing archive+delete tray, 10.dp gap
 * - Pure GPU `graphicsLayer { translationX }` on foreground card (zero per-frame relayout)
 * - Haptics on tray snap-open and action tap
 * - Releasing a swipe never mutates a conversation directly
 */
@Composable
internal fun CardSwipe(
    id: String,
    archived: Boolean,
    canManage: Boolean,
    pinned: Boolean,
    open: MutableState<String?>,
    hapticEnabled: Boolean = true,
    pin: () -> Unit,
    archive: () -> Unit,
    delete: () -> Unit,
    content: @Composable (closeTray: () -> Boolean) -> Unit,
) {
    val dp = LocalDensity.current.density
    val haptic = LocalHapticFeedback.current
    val leftTray = CARD_SWIPE_LEFT_TRAY_DP * dp
    val rightTray = CARD_SWIPE_RIGHT_TRAY_DP * dp
    val canPin = !archived
    val cardShape = RoundedCornerShape(14.dp)

    var side by remember(id, canManage) { mutableIntStateOf(0) }
    var drag by remember(id, canManage) { mutableStateOf<Float?>(null) }

    val resting =
        if (open.value == id) {
            when {
                side > 0 -> leftTray
                side < 0 -> -rightTray
                else -> 0f
            }
        } else 0f

    val animated by
        animateFloatAsState(
            targetValue = drag ?: resting,
            animationSpec =
                if (drag != null) snap()
                else spring(stiffness = Spring.StiffnessMediumLow, dampingRatio = 0.92f),
            label = "cardSwipeOffset",
        )
    val offset = drag ?: animated

    fun triggerHaptic() {
        if (hapticEnabled) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
    }

    fun close(): Boolean {
        val wasOpen = open.value != null
        side = 0
        open.value = null
        return wasOpen
    }

    Box(
        Modifier.fillMaxWidth()
            .clip(cardShape)
            .pointerInput(id, canManage, canPin, dp, hapticEnabled) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val from =
                        if (open.value == id) {
                            when {
                                side > 0 -> leftTray
                                side < 0 -> -rightTray
                                else -> 0f
                            }
                        } else 0f
                    val right = if (canManage) rightTray else 0f
                    val (low, high) = resolveConversationSwipeDragBounds(from, canPin, leftTray, right)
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
                                        leftTray,
                                        right,
                                        dp,
                                    )
                                val nextSide =
                                    when {
                                        target > 1f -> 1
                                        target < -1f -> -1
                                        else -> 0
                                    }
                                if (nextSide != 0 && side == 0) {
                                    triggerHaptic()
                                }
                                side = nextSide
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
        val left = offset > 0f
        if (abs(offset) > 1f && (if (left) canPin else canManage)) {
            val revealFraction =
                (abs(offset) / (if (left) leftTray else rightTray)).coerceIn(0f, 1f)
            Box(
                Modifier.matchParentSize(),
                contentAlignment = if (left) Alignment.CenterStart else Alignment.CenterEnd,
            ) {
                if (left) {
                    Box(
                        Modifier.width(CARD_SWIPE_LEFT_TRAY_DP.dp).fillMaxHeight(),
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(
                            Modifier.size(40.dp)
                                .graphicsLayer {
                                    val s = 0.72f + 0.28f * revealFraction
                                    scaleX = s
                                    scaleY = s
                                    alpha = revealFraction
                                }
                                .clip(CircleShape)
                                .background(if (pinned) paint.slate else paint.orange)
                                .clickable(enabled = open.value == id && side > 0 && drag == null) {
                                    triggerHaptic()
                                    close()
                                    pin()
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            PinActionGlyph(pinned = pinned)
                        }
                    }
                } else {
                    Row(
                        Modifier.width(CARD_SWIPE_RIGHT_TRAY_DP.dp)
                            .fillMaxHeight()
                            .padding(horizontal = CARD_SWIPE_ACTION_GAP_DP.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement =
                            Arrangement.spacedBy(
                                CARD_SWIPE_ACTION_GAP_DP.dp,
                                Alignment.CenterHorizontally,
                            ),
                    ) {
                        Box(
                            Modifier.size(40.dp)
                                .graphicsLayer {
                                    val s = 0.72f + 0.28f * revealFraction
                                    scaleX = s
                                    scaleY = s
                                    alpha = revealFraction
                                }
                                .clip(CircleShape)
                                .background(if (archived) paint.brand else paint.slate)
                                .clickable(enabled = open.value == id && side < 0 && drag == null) {
                                    triggerHaptic()
                                    close()
                                    archive()
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Glyph(
                                if (archived) RI.Unarchive else RI.Archive,
                                Color.White,
                                19,
                                if (archived) "取消归档".loc else "归档".loc,
                            )
                        }
                        Box(
                            Modifier.size(40.dp)
                                .graphicsLayer {
                                    val s = 0.72f + 0.28f * revealFraction
                                    scaleX = s
                                    scaleY = s
                                    alpha = revealFraction
                                }
                                .clip(CircleShape)
                                .background(paint.red)
                                .clickable(enabled = open.value == id && side < 0 && drag == null) {
                                    triggerHaptic()
                                    close()
                                    delete()
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Glyph(RI.Delete, Color.White, 19, "删除".loc)
                        }
                    }
                }
            }
        }
        Box(Modifier.graphicsLayer { translationX = offset }) { content(::close) }
    }
}

@Composable
private fun PinActionGlyph(pinned: Boolean) {
    Box(Modifier.size(20.dp), contentAlignment = Alignment.Center) {
        Glyph(
            RI.PushPin,
            Color.White,
            19,
            if (pinned) "取消置顶".loc else "置顶".loc,
        )
        if (pinned) {
            Canvas(Modifier.fillMaxSize()) {
                val stroke = 2.dp.toPx()
                drawLine(
                    color = Color.White,
                    start = Offset(2.dp.toPx(), 2.dp.toPx()),
                    end = Offset(size.width - 2.dp.toPx(), size.height - 2.dp.toPx()),
                    strokeWidth = stroke,
                    cap = StrokeCap.Round,
                )
            }
        }
    }
}
