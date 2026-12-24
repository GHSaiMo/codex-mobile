package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties

/**
 * ModelSlidePickerOverlay interaction adapted from Multigravity. All geometry is relative to the
 * original chip until the pointer is lifted.
 */
internal data class Hover(val model: Int = -1, val effort: Int = -1) {
    fun top(count: Int, variants: Int) =
        (model - variants / 2).coerceIn(0, (count - variants).coerceAtLeast(0))

    fun move(x: Float, y: Float, width: Float, height: Float, row: Float, sizes: List<Int>): Hover {
        if (x < -20 || y < -row || y >= height + 6 || sizes.isEmpty()) return Hover()
        if (model in sizes.indices && x > width - if (effort >= 0) 9 else 0) {
            val i = (y / row).toInt() - top(sizes.size, sizes[model])
            return copy(effort = i.coerceIn(0, sizes[model] - 1))
        }
        return Hover((y / row).toInt().coerceIn(0, sizes.lastIndex))
    }
}

internal fun pickerLeft(chipLeft: Float, window: Float, menuWidth: Float, dp: Float): Float =
    (chipLeft - 51 * dp).coerceIn(6 * dp, (window - menuWidth - 6 * dp).coerceAtLeast(6 * dp))

@Composable
fun ModelChip(room: Room) {
    val label = room.selected?.label ?: "默认模型"
    val rows = room.s.models
    val available = room.ready && room.full
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val configuration = LocalConfiguration.current
    var origin by remember { mutableStateOf(Offset.Zero) }
    val allowedHeight = with(density) { origin.y.toDp().value - 58f }
    val rowHeight = (allowedHeight / rows.size.coerceAtLeast(1)).toInt().coerceIn(27, 39)
    val leftWidth = (configuration.screenWidthDp - 148).coerceIn(133, 205)
    val popupLeft =
        with(density) {
            pickerLeft(
                origin.x,
                configuration.screenWidthDp.dp.toPx(),
                (leftWidth + 125).dp.toPx(),
                this.density,
            )
        }
    val visible = rows.size.coerceAtMost((allowedHeight / rowHeight).toInt().coerceAtLeast(1))
    val first =
        (rows.indexOfFirst { it.id == room.selected?.model } - visible / 2).coerceIn(
            0,
            (rows.size - visible).coerceAtLeast(0),
        )
    val displayed = rows.drop(first).take(visible)
    val sizes = displayed.map { it.variants().size }
    val maxVariants = sizes.maxOrNull() ?: 1
    val slots = maxOf(visible, maxVariants)
    var showing by remember { mutableStateOf(false) }
    var hover by remember { mutableStateOf(Hover()) }
    val focus = displayed.getOrNull(hover.model)
    fun pulse() {
        if (room.s.prefs.bool("haptic", true))
            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
    }
    fun quick() {
        if (available) {
            pulse()
            room.cycleModel()
        } else if (!room.full) room.s.notify("选择模型需要「对话控制 · 全部」权限。")
    }
    val chip = if (room.full) paint.accent else paint.sub
    Box(
        Modifier.widthIn(max = 188.dp)
            .height(35.dp)
            .clip(RoundedCornerShape(11.dp))
            .background(chip.copy(.09f))
            .border(.7.dp, chip.copy(.25f), RoundedCornerShape(11.dp))
            .onGloballyPositioned { origin = it.positionInWindow() }
            .semantics {
                contentDescription = "模型 $label"
                role = Role.Button
                onClick("切换常用模型") {
                    quick()
                    true
                }
                if (available)
                    onLongClick("选择模型与强度") {
                        room.page = "模型"
                        true
                    }
            }
            .pointerInput(rows, origin, available, first, visible, popupLeft) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val finished =
                        withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
                            val up = waitForUpOrCancellation()
                            if (up != null) {
                                up.consume()
                                quick()
                            }
                            true
                        }
                    if (finished == true || !available) return@awaitEachGesture
                    if (
                        displayed.isEmpty() ||
                            allowedHeight < 150 ||
                            visible < rows.size ||
                            maxVariants > visible
                    ) {
                        room.page = "模型"
                        return@awaitEachGesture
                    }
                    val h = rowHeight.dp.toPx()
                    val left = leftWidth.dp.toPx()
                    val x0 = popupLeft + 6.dp.toPx() - origin.x
                    val height = h * slots
                    val bottom = 12.dp.toPx()
                    showing = true
                    pulse()
                    try {
                        while (true) {
                            val e =
                                awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                                    ?: break
                            e.consume()
                            val next =
                                hover.move(
                                    e.position.x - x0,
                                    e.position.y + height + bottom,
                                    left,
                                    height,
                                    h,
                                    sizes,
                                )
                            if (next != hover && next.model >= 0) pulse()
                            hover = next
                            if (!e.pressed) {
                                val row = displayed.getOrNull(next.model)
                                if (row != null)
                                    room.choose(
                                        row.variants().getOrNull(next.effort) ?: row.preferred()
                                    )
                                else if ((e.position - down.position).getDistance() < 16.dp.toPx())
                                    room.page = "模型"
                                break
                            }
                        }
                    } finally {
                        showing = false
                        hover = Hover()
                    }
                }
            }
            .padding(horizontal = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Label(label, 13, if (available) chip else paint.sub, true, lines = 1)
        if (showing) {
            val provider =
                remember(density, popupLeft) {
                    object : PopupPositionProvider {
                        override fun calculatePosition(
                            anchorBounds: IntRect,
                            windowSize: IntSize,
                            layoutDirection: LayoutDirection,
                            popupContentSize: IntSize,
                        ): IntOffset =
                            with(density) {
                                IntOffset(
                                    popupLeft.toInt(),
                                    (anchorBounds.top - popupContentSize.height - 6.dp.roundToPx())
                                        .coerceAtLeast(0),
                                )
                            }
                    }
                }
            Popup(provider, properties = PopupProperties(focusable = false)) {
                Row(
                    Modifier.padding(6.dp).height((slots * rowHeight).dp),
                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    Column(
                        Modifier.width(leftWidth.dp)
                            .shadow(8.dp, RoundedCornerShape(17.dp))
                            .background(paint.card, RoundedCornerShape(17.dp))
                            .border(.8.dp, paint.line, RoundedCornerShape(17.dp))
                    ) {
                        displayed.forEachIndexed { i, option ->
                            ModelRow(
                                option.label,
                                rowHeight,
                                hover.model == i,
                                option.id == room.selected?.model,
                                sizes[i] > 1,
                            )
                        }
                    }
                    if (focus != null) {
                        val variants = focus.variants()
                        Column(
                            Modifier.padding(top = (hover.top(slots, variants.size) * rowHeight).dp)
                                .width(106.dp)
                                .shadow(7.dp, RoundedCornerShape(16.dp))
                                .background(paint.card, RoundedCornerShape(16.dp))
                                .border(.8.dp, paint.line, RoundedCornerShape(16.dp))
                        ) {
                            variants.forEachIndexed { i, choice ->
                                ModelRow(
                                    effortName(choice.effort),
                                    rowHeight,
                                    i == hover.effort,
                                    choice == room.selected,
                                    false,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ModelRow(title: String, height: Int, active: Boolean, checked: Boolean, more: Boolean) {
    Row(
        Modifier.fillMaxWidth()
            .height(height.dp)
            .padding(horizontal = 4.dp, vertical = 1.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(if (active) paint.brand else Color.Transparent)
            .padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val tint = if (active) Color.White else if (checked) paint.accent else paint.ink
        Label(title, 13, tint, checked, Modifier.weight(1f), lines = 1)
        if (checked) Glyph(RI.Check, tint, 14)
        if (more) Glyph(RI.ChevronRight, tint, 14)
    }
}
