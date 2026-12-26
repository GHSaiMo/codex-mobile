package page.modex.app

import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.pulltorefresh.PullToRefreshState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

internal const val MODEX_LOGO_ASPECT_RATIO = 1.00376f
internal const val BASE_LOGO_HEIGHT_DP = 29.0f
private const val PULL_COIL_HEADROOM_ABOVE_SLOT_DP = 30.0f
private const val CONVERGE_DURATION_SEC = 0.54f
private const val MIN_ACTIVE_DURATION_MS = 880L
private const val EXIT_DURATION_SEC = 0.66f
private const val EXIT_HOLD_MS = 238L
private const val HIDE_FRACTION_THRESHOLD = 0.015f

private enum class ModexPullPhase {
    Idle,
    Pulling,
    Converging,
    Refreshing,
    Completing,
}

internal data class RainbowSpringCoilSpec(
    val emergeStart: Float,
    val emergeEnd: Float,
    val coilFrac: Float,
    val scale: Float,
    val strokeWidthDp: Float,
    val pullStiffness: Float,
    val reboundDelaySec: Float,
    val lightColor: Color,
    val darkColor: Color,
    val lightAlpha: Float,
    val darkAlpha: Float,
)

/**
 * 7 whisper-light translucent rainbow wireframe coils stacked upward from the main Modex cloud logo
 * (Coral Red closest -> Orange -> Gold -> Green -> Cyan -> Sky Blue -> Indigo-Violet topmost;
 * strictly zero magenta/purple/pink).
 */
internal val MODEX_RAINBOW_COILS: List<RainbowSpringCoilSpec> = listOf(
    // 1 (closest): Coral Red
    RainbowSpringCoilSpec(
        emergeStart = 0.06f, emergeEnd = 0.30f, coilFrac = 0.15f, scale = 0.97f, strokeWidthDp = 0.92f,
        pullStiffness = 380f, reboundDelaySec = 0.072f,
        lightColor = Color(0xFFE6484F), darkColor = Color(0xFFFF636B),
        lightAlpha = 0.40f, darkAlpha = 0.44f
    ),
    // 2: Warm Orange
    RainbowSpringCoilSpec(
        emergeStart = 0.12f, emergeEnd = 0.40f, coilFrac = 0.29f, scale = 0.93f, strokeWidthDp = 0.86f,
        pullStiffness = 350f, reboundDelaySec = 0.060f,
        lightColor = Color(0xFFEA7622), darkColor = Color(0xFFFF9642),
        lightAlpha = 0.34f, darkAlpha = 0.38f
    ),
    // 3: Solar Gold Yellow
    RainbowSpringCoilSpec(
        emergeStart = 0.18f, emergeEnd = 0.50f, coilFrac = 0.43f, scale = 0.89f, strokeWidthDp = 0.81f,
        pullStiffness = 320f, reboundDelaySec = 0.048f,
        lightColor = Color(0xFFD69B06), darkColor = Color(0xFFFBD34D),
        lightAlpha = 0.29f, darkAlpha = 0.33f
    ),
    // 4: Emerald Green
    RainbowSpringCoilSpec(
        emergeStart = 0.24f, emergeEnd = 0.60f, coilFrac = 0.57f, scale = 0.85f, strokeWidthDp = 0.76f,
        pullStiffness = 292f, reboundDelaySec = 0.036f,
        lightColor = Color(0xFF12A86C), darkColor = Color(0xFF2AE096),
        lightAlpha = 0.24f, darkAlpha = 0.28f
    ),
    // 5: Teal Cyan
    RainbowSpringCoilSpec(
        emergeStart = 0.30f, emergeEnd = 0.70f, coilFrac = 0.71f, scale = 0.81f, strokeWidthDp = 0.70f,
        pullStiffness = 266f, reboundDelaySec = 0.024f,
        lightColor = Color(0xFF089EB8), darkColor = Color(0xFF24D4EE),
        lightAlpha = 0.20f, darkAlpha = 0.23f
    ),
    // 6: Sky Blue
    RainbowSpringCoilSpec(
        emergeStart = 0.36f, emergeEnd = 0.80f, coilFrac = 0.85f, scale = 0.77f, strokeWidthDp = 0.65f,
        pullStiffness = 242f, reboundDelaySec = 0.012f,
        lightColor = Color(0xFF257BE8), darkColor = Color(0xFF4CA3FF),
        lightAlpha = 0.16f, darkAlpha = 0.19f
    ),
    // 7 (topmost): Indigo-Violet (restrained cool indigo, zero magenta; recoils first on release)
    RainbowSpringCoilSpec(
        emergeStart = 0.42f, emergeEnd = 0.90f, coilFrac = 1.00f, scale = 0.73f, strokeWidthDp = 0.60f,
        pullStiffness = 220f, reboundDelaySec = 0.000f,
        lightColor = Color(0xFF5B5CE6), darkColor = Color(0xFF8183FA),
        lightAlpha = 0.12f, darkAlpha = 0.15f
    ),
)

/** Glossy Modex blue-indigo diagonal gradient stops (strictly zero magenta/purple/pink; hues 212°-231°). */
internal val MODEX_LOGO_GRADIENT_COLORS: List<Color> = listOf(
    Color(0xFF60A5FA), // Sky Blue (top-left)
    Color(0xFF4F6EF7), // Luminous Royal Blue
    Color(0xFF3B5BFF), // Vibrant Modex Electric Blue
    Color(0xFF2546F0), // Deep Cobalt
    Color(0xFF1D4ED8), // Rich Royal Blue (bottom-right)
)

/** Top-left cool sky gloss highlight colors inside the Modex cloud (strictly zero magenta). */
internal val MODEX_LOGO_HIGHLIGHT_COLORS: List<Color> = listOf(
    Color(0xFFBFDBFE),
    Color(0xFF60A5FA),
)

/** Luminous blue-sky-cobalt converge ring outline stops (strictly zero magenta). */
internal val MODEX_CONVERGE_RING_COLORS: List<Color> = listOf(
    Color(0xFF38BDF8),
    Color(0xFF60A5FA),
    Color(0xFF4F6EF7),
    Color(0xFF3B5BFF),
    Color(0xFF2546F0),
)

private class RainbowSpringPhysicsState {
    val directLiftDp = FloatArray(MODEX_RAINBOW_COILS.size)
    val oscDp = FloatArray(MODEX_RAINBOW_COILS.size)
    val oscVelDp = FloatArray(MODEX_RAINBOW_COILS.size)
    val liftDp = FloatArray(MODEX_RAINBOW_COILS.size)
    val velDp = FloatArray(MODEX_RAINBOW_COILS.size)
    val active = BooleanArray(MODEX_RAINBOW_COILS.size)
    var mainReleaseOffsetAboveListDp: Float = 24f
    var settleReferenceGapDp: Float = 74f
    var bloomExpandDurationSec: Float = 0f
    var bloomTargetSpanDp: Float = 56f
    var lastRenderedMainYDp: Float = 0f
    var hasLastRenderedMainY: Boolean = false
    var lastRenderedScaleX: Float = 1f
    var lastRenderedScaleY: Float = 1f
    var exitStartOffsetFromSlotTopDp: Float = 36f
    var exitStartSignedGapDp: Float = 74f
    var exitMinSignedGapDp: Float = 74f
    var exitAnchorAboveListDp: Float = 36f
    var exitLiftDistanceDp: Float = 118f
    var exitStartScaleX: Float = 1f
    var exitStartScaleY: Float = 1f
    private var hasSyncedPull = false

    fun resetCoils() {
        bloomExpandDurationSec = 0f
        hasSyncedPull = false
        for (i in liftDp.indices) {
            directLiftDp[i] = 0f
            oscDp[i] = 0f
            oscVelDp[i] = 0f
            liftDp[i] = 0f
            velDp[i] = 0f
            active[i] = false
        }
    }

    fun reset() {
        resetCoils()
        mainReleaseOffsetAboveListDp = 24f
        settleReferenceGapDp = 74f
        lastRenderedMainYDp = 0f
        hasLastRenderedMainY = false
        lastRenderedScaleX = 1f
        lastRenderedScaleY = 1f
        exitStartOffsetFromSlotTopDp = 36f
        exitStartSignedGapDp = 74f
        exitMinSignedGapDp = 74f
        exitAnchorAboveListDp = 36f
    }

    fun syncDirectPull(visibleSlotDp: Float, topBleedDp: Float, progress: Float) {
        val mainYDp = computePullMainCenterYDp(visibleSlotDp, topBleedDp, progress)
        val targetSpanDp = computePullSpringSpanDp(visibleSlotDp, mainYDp, topBleedDp)
        val resetOsc = !hasSyncedPull
        hasSyncedPull = true

        for (i in MODEX_RAINBOW_COILS.indices) {
            val spec = MODEX_RAINBOW_COILS[i]
            val target = targetSpanDp * spec.coilFrac
            if (resetOsc) {
                directLiftDp[i] = target
                oscDp[i] = 0f
                oscVelDp[i] = 0f
            } else {
                val delta = target - directLiftDp[i]
                directLiftDp[i] = target
                val rawOsc = oscDp[i] - delta * (0.14f + spec.coilFrac * 0.10f)
                val negBound = min(7.0f, target * 0.16f)
                val posBound = min(9.5f, target * 0.22f)
                oscDp[i] = rawOsc.coerceIn(-negBound, posBound)
            }
            liftDp[i] = max(0f, directLiftDp[i] + oscDp[i])
            active[i] = target > 0.5f || liftDp[i] > 0.5f
        }
    }

    fun stepPull(dt: Float, visibleSlotDp: Float, topBleedDp: Float, progress: Float) {
        syncDirectPull(visibleSlotDp, topBleedDp, progress)
        val substeps = if (dt > 1f / 90f) 2 else 1
        val subDt = dt / substeps
        val zeta = 0.46f

        for (i in MODEX_RAINBOW_COILS.indices) {
            val spec = MODEX_RAINBOW_COILS[i]
            val target = directLiftDp[i]
            val stiffness = spec.pullStiffness * 2.35f
            val damping = 2f * zeta * sqrt(stiffness)
            var o = oscDp[i]
            var v = oscVelDp[i]
            repeat(substeps) {
                val a = -stiffness * o - damping * v
                v += a * subDt
                o += v * subDt
            }
            val negBound = min(7.5f, max(0f, target * 0.18f))
            val posBound = min(10.0f, max(0f, target * 0.24f))
            o = o.coerceIn(-negBound, posBound)
            oscDp[i] = o
            oscVelDp[i] = v
            liftDp[i] = max(0f, target + o)
            active[i] = target > 0.4f || abs(o) > 0.15f
        }
    }

    fun prepareLiftOff(signedSlotGapDp: Float, topBleedDp: Float) {
        val currentListTopYDp = topBleedDp + signedSlotGapDp
        val defaultAnchorDp = (settleReferenceGapDp * 0.50f).coerceIn(22f, 46f)
        val fallbackY = currentListTopYDp - defaultAnchorDp
        exitStartSignedGapDp = signedSlotGapDp
        exitMinSignedGapDp = signedSlotGapDp
        val startLocalYDp = if (hasLastRenderedMainY) {
            min(lastRenderedMainYDp, currentListTopYDp - 14f)
        } else {
            fallbackY
        }
        exitStartOffsetFromSlotTopDp = startLocalYDp - topBleedDp
        exitAnchorAboveListDp = max(18f, currentListTopYDp - startLocalYDp)
        exitStartScaleX = lastRenderedScaleX
        exitStartScaleY = lastRenderedScaleY
        exitLiftDistanceDp = max(96f, max(0f, signedSlotGapDp) + 46f).coerceIn(96f, 128f)
        resetCoils()
    }

    /**
     * Prepares the release choreography directly from the live stretched Y-axis spring.
     * Inserts a short bloom-out beat ONLY if an ultra-shallow rapid flick released before coils opened.
     */
    fun prepareRebound(
        signedSlotGapDp: Float,
        topBleedDp: Float,
        progress: Float,
        reduceMotion: Boolean,
    ): Float {
        val initialSlotDp = max(signedSlotGapDp, 64f)
        settleReferenceGapDp = signedSlotGapDp.coerceIn(64f, 92f)
        val mainYDp = computePullMainCenterYDp(initialSlotDp, topBleedDp, progress)
        val minOffsetAboveList = 12f + BASE_LOGO_HEIGHT_DP * 0.5f
        mainReleaseOffsetAboveListDp = max(minOffsetAboveList, (topBleedDp + initialSlotDp) - mainYDp)

        val spanDp = computePullSpringSpanDp(initialSlotDp, mainYDp, topBleedDp)
        for (i in MODEX_RAINBOW_COILS.indices) {
            val direct = spanDp * MODEX_RAINBOW_COILS[i].coilFrac
            if (!active[i] || liftDp[i] < direct * 0.78f) {
                liftDp[i] = direct
                velDp[i] = 0f
            } else {
                velDp[i] = oscVelDp[i] * 0.35f
            }
            active[i] = liftDp[i] > 0.5f
        }

        val currentTopLift = liftDp.lastOrNull() ?: 0f
        val minFullBloomLift = 44f
        val deficit = ((minFullBloomLift - currentTopLift) / minFullBloomLift).coerceIn(0f, 1f)

        if (!reduceMotion && deficit > 0.18f) {
            bloomExpandDurationSec = 0.16f + deficit * 0.08f
            val lowMainYDp = topBleedDp + max(BASE_LOGO_HEIGHT_DP * 0.5f + 4f, initialSlotDp - 10f - BASE_LOGO_HEIGHT_DP * 0.5f)
            val coilCeilingYDp = max(BASE_LOGO_HEIGHT_DP * 0.5f, topBleedDp - PULL_COIL_HEADROOM_ABOVE_SLOT_DP)
            bloomTargetSpanDp = min(max(50f, lowMainYDp - coilCeilingYDp), 72f)
            for (i in MODEX_RAINBOW_COILS.indices) {
                val spec = MODEX_RAINBOW_COILS[i]
                active[i] = true
                val desired = bloomTargetSpanDp * spec.coilFrac
                val gap = max(0f, desired - liftDp[i])
                velDp[i] = max(velDp[i], gap * 7.8f)
            }
        } else {
            bloomExpandDurationSec = 0f
        }
        return bloomExpandDurationSec
    }

    fun stepConverge(dt: Float, elapsedSec: Float) {
        val substeps = if (dt > 1f / 90f) 2 else 1
        val subDt = dt / substeps

        if (elapsedSec < bloomExpandDurationSec) {
            // Beat 1 (Fast Flick Only): Spring coils swiftly bloom open upward into full rainbow fan.
            val stiffness = 440f
            val zeta = 0.66f
            val damping = 2f * zeta * sqrt(stiffness)
            for (i in MODEX_RAINBOW_COILS.indices) {
                if (!active[i]) continue
                val target = bloomTargetSpanDp * MODEX_RAINBOW_COILS[i].coilFrac
                var x = liftDp[i]
                var v = velDp[i]
                repeat(substeps) {
                    val a = stiffness * (target - x) - damping * v
                    v += a * subDt
                    x += v * subDt
                }
                liftDp[i] = x
                velDp[i] = v
            }
            return
        }

        // Beat 2: Underdamped elastic rebound snapping top-down into the solid Modex cloud logo.
        val reboundElapsed = elapsedSec - bloomExpandDurationSec
        val stiffness = 350f
        val zeta = 0.42f
        val damping = 2f * zeta * sqrt(stiffness)

        for (i in MODEX_RAINBOW_COILS.indices) {
            val spec = MODEX_RAINBOW_COILS[i]
            if (!active[i] || reboundElapsed < spec.reboundDelaySec) continue
            var x = liftDp[i]
            var v = velDp[i]
            repeat(substeps) {
                val a = -stiffness * x - damping * v
                v += a * subDt
                x += v * subDt
            }
            liftDp[i] = x
            velDp[i] = v
        }
    }
}

private fun computePullMainCenterYDp(visibleSlotDp: Float, topBleedDp: Float, progress: Float): Float {
    val reveal = smoothstep(0.05f, 0.28f, progress)
    val mainScale = lerpF(0.84f, 1.0f, reveal)
    val logoH = BASE_LOGO_HEIGHT_DP * mainScale
    val bottomMargin = min(14f, max(7f, visibleSlotDp * 0.18f))
    return topBleedDp + visibleSlotDp - bottomMargin - logoH * 0.5f
}

private fun computePullSpringSpanDp(visibleSlotDp: Float, mainCenterYDp: Float, topBleedDp: Float): Float {
    val effectiveY = max(0f, visibleSlotDp - 12f)
    val coilCeilingYDp = max(BASE_LOGO_HEIGHT_DP * 0.5f, topBleedDp - PULL_COIL_HEADROOM_ABOVE_SLOT_DP)
    val headroom = max(0f, mainCenterYDp - coilCeilingYDp)
    val onset = smoothstep(0f, 12f, effectiveY)
    val rawSpan = min(headroom * 0.92f, effectiveY * 0.98f) * onset
    return if (rawSpan <= 116f) {
        rawSpan
    } else {
        116f + (1f - exp(-(rawSpan - 116f) / 52f)) * 48f
    }
}

private fun upwardScrollOpacity(signedSlotGapDp: Float, topBleedDp: Float): Float {
    if (signedSlotGapDp >= 0f) return 1f
    val fadeDistance = max(44f, topBleedDp * 0.58f)
    return 1f - smoothstep(0f, fadeDistance, -signedSlotGapDp)
}

/**
 * Custom "Modex 7-Color Rainbow Spring" pull-to-refresh container for the home list.
 *
 * Pushes list content downward smoothly via GPU [graphicsLayer] translation (zero relayout) and
 * renders the four-stage choreography synced with Multigravity & Modex iOS:
 * 1. Pulling: Glossy royal-blue Modex cloud with a true hollow transparent M cutout (`EvenOdd`)
 *    rides near the bottom of the open pull gap while 7 feather-light translucent rainbow wireframe
 *    coils (Coral Red closest -> Indigo-Violet topmost) stretch upward like a real damped spring.
 * 2. Converging: Releasing above threshold fires a staggered top-down underdamped spring recoil
 *    into the main Modex cloud logo with elastic overshoot, squash-and-bounce, diagonal sheen, and
 *    a luminous blue contour ring.
 * 3. Refreshing: Unified Modex cloud floats weightlessly in clean negative space with a gentle breath.
 * 4. Completing: Diagonal specular sheen sweeps across the blue cloud + single echo contour, then
 *    the logo lifts weightlessly upward and dissolves cleanly before unmounting at `Idle`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ModexPullToRefreshBox(
    isRefreshing: Boolean,
    onRefresh: () -> Unit,
    state: PullToRefreshState,
    refreshTriggerToken: Int,
    topBarHeight: Dp,
    isDark: Boolean,
    modifier: Modifier = Modifier,
    hapticEnabled: Boolean = true,
    revealHeight: Dp = 92.dp,
    listScrollOffsetPxProvider: () -> Float = { 0f },
    topBarOverlay: @Composable BoxScope.() -> Unit = {},
    content: @Composable BoxScope.() -> Unit,
) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val view = LocalView.current
    val currentIsRefreshing by rememberUpdatedState(isRefreshing)
    val currentHapticEnabled by rememberUpdatedState(hapticEnabled)
    val currentScrollOffsetProvider by rememberUpdatedState(listScrollOffsetPxProvider)

    val reduceMotion = remember(context) {
        runCatching {
            Settings.Global.getFloat(
                context.contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE,
                1f
            ) == 0f
        }.getOrDefault(false)
    }

    val springPhysics = remember { RainbowSpringPhysicsState() }
    var visualRefreshing by remember { mutableStateOf(isRefreshing) }
    var phase by remember { mutableStateOf(if (isRefreshing) ModexPullPhase.Refreshing else ModexPullPhase.Idle) }
    var phaseStartNanos by remember { mutableLongStateOf(0L) }
    var frameNanos by remember { mutableLongStateOf(0L) }
    var convergeStartProgress by remember { mutableFloatStateOf(1f) }
    var wasRefreshing by remember { mutableStateOf(isRefreshing) }
    var sawRealRefreshing by remember { mutableStateOf(isRefreshing) }
    var activeStartMs by remember { mutableLongStateOf(0L) }
    var requiredActiveDurationMs by remember { mutableLongStateOf(MIN_ACTIVE_DURATION_MS) }
    var didFireThresholdHaptic by remember { mutableStateOf(false) }
    var upwardDismissPx by remember { mutableFloatStateOf(0f) }
    var internalTriggerToken by remember { mutableIntStateOf(0) }

    fun fireLightHaptic() {
        if (currentHapticEnabled) {
            view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        }
    }

    val topBleedDp = topBarHeight
    val topBleedPx = with(density) { topBleedDp.toPx() }
    val revealPx = with(density) { revealHeight.toPx() }
    val dampedTranslationPx by remember(state, revealPx) {
        derivedStateOf {
            val raw = state.distanceFraction.coerceAtLeast(0f)
            if (raw <= 0.001f) {
                0f
            } else {
                val damped = if (raw <= 1f) {
                    raw
                } else {
                    1f + (1f - exp(-(raw - 1f) * 1.15f)) * 0.85f
                }
                revealPx * damped
            }
        }
    }
    val effectiveTranslationPx by remember(state, revealPx) {
        derivedStateOf {
            (dampedTranslationPx - upwardDismissPx).coerceAtLeast(0f)
        }
    }
    val signedSlotGapPx by remember(state, revealPx) {
        derivedStateOf {
            effectiveTranslationPx - currentScrollOffsetProvider()
        }
    }

    val activeRefreshDismissNestedScroll = remember(state, revealPx) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                val currentPhase = phase
                val isActiveOrCompleting = currentPhase == ModexPullPhase.Converging ||
                    currentPhase == ModexPullPhase.Refreshing ||
                    currentPhase == ModexPullPhase.Completing
                if (!isActiveOrCompleting) return Offset.Zero

                val rawTrans = dampedTranslationPx
                if (rawTrans <= 0.5f) return Offset.Zero

                // Synchronously fold the active refresh gap 1:1 with the user's upward drag/fling
                // before LazyColumn scrolls, so the list body and logo move upward together
                // without hovering over cards or jumping when the refresh finishes.
                if (available.y < 0f) {
                    val remainingGap = (rawTrans - upwardDismissPx).coerceAtLeast(0f)
                    if (remainingGap > 0f) {
                        val consume = min(-available.y, remainingGap)
                        upwardDismissPx += consume
                        return Offset(0f, -consume)
                    }
                } else if (available.y > 0f &&
                    currentPhase != ModexPullPhase.Completing &&
                    upwardDismissPx > 0f &&
                    currentScrollOffsetProvider() <= 0.5f
                ) {
                    val restore = min(available.y, upwardDismissPx)
                    upwardDismissPx = (upwardDismissPx - restore).coerceAtLeast(0f)
                    return Offset(0f, restore)
                }
                return Offset.Zero
            }
        }
    }

    fun startConvergeCycle() {
        val nowNanos = System.nanoTime()
        activeStartMs = System.currentTimeMillis()
        upwardDismissPx = 0f
        val p = state.distanceFraction.coerceIn(0.85f, 2.4f)
        convergeStartProgress = p
        val signedGapDp = with(density) { (dampedTranslationPx - currentScrollOffsetProvider()).toDp().value }
        val slotDp = max(signedGapDp, 72f)
        val bloomSec = springPhysics.prepareRebound(
            signedSlotGapDp = slotDp,
            topBleedDp = topBleedDp.value,
            progress = p,
            reduceMotion = reduceMotion
        )
        requiredActiveDurationMs = max(MIN_ACTIVE_DURATION_MS, (bloomSec * 1000f).toLong() + 800L)
        phaseStartNanos = nowNanos
        frameNanos = nowNanos
        visualRefreshing = true
        wasRefreshing = true
        phase = if (reduceMotion) ModexPullPhase.Refreshing else ModexPullPhase.Converging
        if (!didFireThresholdHaptic) {
            didFireThresholdHaptic = true
            fireLightHaptic()
        }
    }

    LaunchedEffect(state) {
        snapshotFlow { state.distanceFraction }.collect { frac ->
            if (!visualRefreshing && phase != ModexPullPhase.Completing) {
                if (frac >= 1f && !didFireThresholdHaptic) {
                    didFireThresholdHaptic = true
                    fireLightHaptic()
                } else if (frac < 0.72f) {
                    didFireThresholdHaptic = false
                }
            }
        }
    }

    LaunchedEffect(isRefreshing, refreshTriggerToken, internalTriggerToken) {
        if (isRefreshing) {
            sawRealRefreshing = true
            if (!wasRefreshing) {
                startConvergeCycle()
            }
        } else if (wasRefreshing) {
            if (!sawRealRefreshing) {
                delay(120L)
                if (currentIsRefreshing) return@LaunchedEffect
            }
            val elapsedMs = System.currentTimeMillis() - activeStartMs
            val waitMs = (requiredActiveDurationMs - elapsedMs).coerceAtLeast(0L)
            if (waitMs > 0L) {
                delay(waitMs)
            }
            if (currentIsRefreshing) return@LaunchedEffect

            val nowNanos = System.nanoTime()
            val currentSignedGapDp = with(density) { signedSlotGapPx.toDp().value }
            springPhysics.prepareLiftOff(signedSlotGapDp = currentSignedGapDp, topBleedDp = topBleedDp.value)
            phaseStartNanos = nowNanos
            frameNanos = nowNanos
            phase = ModexPullPhase.Completing

            delay(EXIT_HOLD_MS)
            if (currentIsRefreshing) return@LaunchedEffect

            visualRefreshing = false
            wasRefreshing = false
            sawRealRefreshing = false

            withFrameNanos { }
            withFrameNanos { }
            if (state.isAnimating) {
                snapshotFlow { state.isAnimating }.first { !it }
            }
            if (!currentIsRefreshing && state.distanceFraction > 0f && !state.isAnimating) {
                state.animateToHidden()
                if (state.distanceFraction != 0f) {
                    state.snapTo(0f)
                }
            }
            val elapsedExitMs = ((System.nanoTime() - phaseStartNanos).coerceAtLeast(0L)) / 1_000_000L
            val remainExitMs = ((EXIT_DURATION_SEC * 1000f).toLong() + 30L - elapsedExitMs).coerceAtLeast(0L)
            if (remainExitMs > 0L) {
                delay(remainExitMs)
            }
            if (!currentIsRefreshing && !wasRefreshing && phase == ModexPullPhase.Completing) {
                springPhysics.reset()
                upwardDismissPx = 0f
                phase = ModexPullPhase.Idle
                didFireThresholdHaptic = false
            }
        } else if (state.distanceFraction > 0f && !state.isAnimating) {
            state.snapTo(0f)
            springPhysics.reset()
            upwardDismissPx = 0f
            phase = ModexPullPhase.Idle
        }
    }

    val effectivePhase by remember(state) {
        derivedStateOf {
            when (phase) {
                ModexPullPhase.Converging,
                ModexPullPhase.Refreshing,
                ModexPullPhase.Completing -> phase
                ModexPullPhase.Idle,
                ModexPullPhase.Pulling -> {
                    if (state.distanceFraction > HIDE_FRACTION_THRESHOLD) {
                        ModexPullPhase.Pulling
                    } else {
                        ModexPullPhase.Idle
                    }
                }
            }
        }
    }

    LaunchedEffect(effectivePhase, reduceMotion) {
        if (effectivePhase == ModexPullPhase.Idle) {
            springPhysics.reset()
            if (dampedTranslationPx <= 0.5f) {
                upwardDismissPx = 0f
            }
            return@LaunchedEffect
        }
        if (effectivePhase == ModexPullPhase.Pulling) {
            upwardDismissPx = 0f
        }
        if (reduceMotion && effectivePhase == ModexPullPhase.Pulling) return@LaunchedEffect

        var prevNanos = 0L
        while (true) {
            val now = withFrameNanos { it }
            val dt = if (prevNanos == 0L) {
                1f / 60f
            } else {
                ((now - prevNanos) / 1_000_000_000f).coerceIn(1f / 240f, 1f / 30f)
            }
            prevNanos = now
            frameNanos = now

            when (effectivePhase) {
                ModexPullPhase.Pulling -> {
                    val slotDp = with(density) { max(0f, signedSlotGapPx).toDp().value }
                    val prog = state.distanceFraction.coerceIn(0f, 2.6f)
                    springPhysics.stepPull(
                        dt = dt,
                        visibleSlotDp = slotDp,
                        topBleedDp = topBleedDp.value,
                        progress = prog
                    )
                }
                ModexPullPhase.Converging -> {
                    val elapsedSec = ((now - phaseStartNanos).coerceAtLeast(0L)) / 1_000_000_000f
                    springPhysics.stepConverge(dt = dt, elapsedSec = elapsedSec)
                    if (elapsedSec >= springPhysics.bloomExpandDurationSec + CONVERGE_DURATION_SEC) {
                        springPhysics.resetCoils()
                        phase = ModexPullPhase.Refreshing
                        phaseStartNanos = now
                    }
                }
                ModexPullPhase.Refreshing -> {
                    val liveGapDp = with(density) { signedSlotGapPx.toDp().value }
                    if (upwardDismissPx <= 0.5f && liveGapDp >= 56f) {
                        springPhysics.settleReferenceGapDp = liveGapDp.coerceIn(64f, 92f)
                    }
                }
                ModexPullPhase.Completing -> {
                    if (!visualRefreshing && dampedTranslationPx <= 0.5f && upwardDismissPx > 0f) {
                        upwardDismissPx = 0f
                    }
                    val liveGapDp = with(density) { signedSlotGapPx.toDp().value }
                    springPhysics.exitMinSignedGapDp = min(springPhysics.exitMinSignedGapDp, liveGapDp)
                }
                else -> Unit
            }
        }
    }

    PullToRefreshBox(
        isRefreshing = visualRefreshing,
        onRefresh = {
            sawRealRefreshing = false
            internalTriggerToken++
            startConvergeCycle()
            onRefresh()
        },
        modifier = modifier.clipToBounds(),
        state = state,
        indicator = {
            if (effectivePhase != ModexPullPhase.Idle) {
                val hideThresholdPx = -(topBleedPx + with(density) { 24.dp.toPx() })
                if (signedSlotGapPx > hideThresholdPx) {
                    val visibleSlotDp = with(density) { max(0f, signedSlotGapPx).toDp() }
                    val signedGapDp = with(density) { signedSlotGapPx.toDp().value }
                    ModexPullRefreshCanvas(
                        phase = effectivePhase,
                        pullFraction = state.distanceFraction,
                        signedSlotGapDp = signedGapDp,
                        springPhysics = springPhysics,
                        topBleedDp = topBleedDp,
                        frameTick = frameNanos,
                        phaseElapsedSec = ((frameNanos - phaseStartNanos).coerceAtLeast(0L)) / 1_000_000_000f,
                        isDark = isDark,
                        reduceMotion = reduceMotion,
                        modifier = Modifier
                            .align(Alignment.TopCenter)
                            .fillMaxWidth()
                            .height(topBleedDp + visibleSlotDp)
                            .clipToBounds()
                    )
                }
            }
        }
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .nestedScroll(activeRefreshDismissNestedScroll)
                .graphicsLayer {
                    translationY = effectiveTranslationPx
                },
            content = content
        )
        topBarOverlay()
    }
}

@Composable
private fun ModexPullRefreshCanvas(
    phase: ModexPullPhase,
    pullFraction: Float,
    signedSlotGapDp: Float,
    springPhysics: RainbowSpringPhysicsState,
    topBleedDp: Dp,
    frameTick: Long,
    phaseElapsedSec: Float,
    isDark: Boolean,
    reduceMotion: Boolean,
    modifier: Modifier = Modifier,
) {
    val logoPath = remember { Path() }
    val echoPath = remember { Path() }
    val layerPaint = remember { Paint() }

    Canvas(modifier = modifier) {
        @Suppress("UNUSED_EXPRESSION")
        frameTick // Observe frame invalidation for live spring physics redraws
        val w = size.width
        val h = size.height
        if (w < 10f || h < 4f) return@Canvas

        val dpPx = 1.dp.toPx()
        val topBleedPx = topBleedDp.toPx()
        val visibleSlotPx = max(0f, h - topBleedPx)
        val visibleSlotDp = visibleSlotPx / dpPx
        val bleedDp = topBleedDp.value
        val listTopLocalYDp = bleedDp + signedSlotGapDp
        val listTopLocalYPx = listTopLocalYDp * dpPx
        val settleRefDp = springPhysics.settleReferenceGapDp
        val refreshAnchorAboveListDp = (settleRefDp * 0.50f).coerceIn(22f, 46f)
        val centerX = w * 0.5f
        val baseH = BASE_LOGO_HEIGHT_DP * dpPx
        val baseW = baseH * MODEX_LOGO_ASPECT_RATIO

        val pullCollapseAlpha = smoothstep(4f, 26f, visibleSlotDp)
        val pullCollapseFrost = 1f - smoothstep(10f, 42f, visibleSlotDp)
        val scrollFade = upwardScrollOpacity(signedSlotGapDp, bleedDp)

        if (reduceMotion) {
            val logoCenterYDp = when (phase) {
                ModexPullPhase.Idle -> return@Canvas
                ModexPullPhase.Pulling -> listTopLocalYDp - min(refreshAnchorAboveListDp, max(12f, visibleSlotDp * 0.50f))
                ModexPullPhase.Converging,
                ModexPullPhase.Refreshing -> {
                    val anchor = if (signedSlotGapDp >= settleRefDp) signedSlotGapDp * 0.50f else refreshAnchorAboveListDp
                    listTopLocalYDp - anchor
                }
                ModexPullPhase.Completing -> {
                    val anchoredTopDp = bleedDp + min(springPhysics.exitMinSignedGapDp, signedSlotGapDp)
                    anchoredTopDp - springPhysics.exitAnchorAboveListDp
                }
            }
            if (logoCenterYDp + BASE_LOGO_HEIGHT_DP * 0.70f <= 0f) return@Canvas
            val alpha = when (phase) {
                ModexPullPhase.Idle -> 0f
                ModexPullPhase.Pulling -> smoothstep(0.15f, 0.85f, pullFraction)
                ModexPullPhase.Converging,
                ModexPullPhase.Refreshing -> 0.72f + 0.28f * sin(phaseElapsedSec * 3.0f)
                ModexPullPhase.Completing -> (1f - (phaseElapsedSec / EXIT_DURATION_SEC).coerceIn(0f, 1f))
            } * scrollFade
            if (alpha > 0.01f) {
                drawBrandModexLogo(
                    logoPath = logoPath,
                    layerPaint = layerPaint,
                    center = Offset(centerX, logoCenterYDp * dpPx),
                    width = baseW,
                    height = baseH,
                    alpha = alpha,
                    shimmerProgress = null
                )
            }
            return@Canvas
        }

        when (phase) {
            ModexPullPhase.Idle -> return@Canvas

            ModexPullPhase.Pulling -> {
                if (pullCollapseAlpha <= 0.01f || scrollFade <= 0.01f) return@Canvas
                val p = pullFraction.coerceIn(0f, 2.6f)
                val reveal = smoothstep(0.05f, 0.28f, p)
                val mainScale = lerpF(0.84f, 1.0f, reveal)
                val mainCenterYDp = computePullMainCenterYDp(visibleSlotDp, bleedDp, p) + min(0f, signedSlotGapDp)
                if (mainCenterYDp + BASE_LOGO_HEIGHT_DP * 0.70f <= 0f) return@Canvas
                val mainAlpha = smoothstep(0.05f, 0.22f, p) * pullCollapseAlpha * scrollFade
                val mainCenterY = mainCenterYDp * dpPx
                val liveSpanDp = computePullSpringSpanDp(visibleSlotDp, mainCenterYDp, bleedDp)

                val armedBoost = if (p >= 1f) 1.06f else 1f
                for (i in MODEX_RAINBOW_COILS.lastIndex downTo 0) {
                    val spec = MODEX_RAINBOW_COILS[i]
                    val liftDp = max(0f, liveSpanDp * spec.coilFrac + springPhysics.oscDp[i])
                    if (liftDp <= 0.8f) continue
                    val py = mainCenterY - liftDp * dpPx
                    if (py + baseH * 0.60f <= 0f || py >= h - 2f * dpPx) continue

                    val revealK = smoothstep(1.5f, 10.0f + spec.coilFrac * 18.0f, liftDp)
                    if (revealK <= 0.01f) continue

                    val stretchRatio = ((liftDp - spec.coilFrac * 42f) / 95f).coerceIn(0f, 1f)
                    val scaleK = (liftDp / max(12f, spec.coilFrac * 56f)).coerceIn(0f, 1f)
                    val s = lerpF(0.98f, spec.scale, easeOutCubic(scaleK))
                    val sx = s * (1f - stretchRatio * 0.045f)
                    val sy = s * (1f + stretchRatio * 0.055f)
                    val c = if (isDark) spec.darkColor else spec.lightColor
                    val maxA = (if (isDark) spec.darkAlpha else spec.lightAlpha) * armedBoost
                    val alpha = (revealK * maxA).coerceIn(0f, 0.56f) * pullCollapseAlpha * scrollFade
                    drawColoredOutline(
                        path = echoPath,
                        center = Offset(centerX, py),
                        width = baseW * sx,
                        height = baseH * sy,
                        color = c.copy(alpha = alpha),
                        strokeWidthPx = spec.strokeWidthDp * dpPx
                    )
                }

                if (mainAlpha > 0.01f) {
                    springPhysics.lastRenderedMainYDp = mainCenterYDp
                    springPhysics.hasLastRenderedMainY = true
                    springPhysics.lastRenderedScaleX = mainScale
                    springPhysics.lastRenderedScaleY = mainScale
                    drawBrandModexLogo(
                        logoPath = logoPath,
                        layerPaint = layerPaint,
                        center = Offset(centerX, mainCenterY),
                        width = baseW * mainScale,
                        height = baseH * mainScale,
                        alpha = mainAlpha,
                        shimmerProgress = null,
                        frostBlur = pullCollapseFrost * 0.35f
                    )
                }
            }

            ModexPullPhase.Converging -> {
                val elapsed = phaseElapsedSec.coerceAtLeast(0f)
                val bloomDur = springPhysics.bloomExpandDurationSec
                val isBlooming = elapsed < bloomDur
                val reboundElapsed = max(0f, elapsed - bloomDur)
                val t = (reboundElapsed / CONVERGE_DURATION_SEC).coerceIn(0f, 1f)

                val lowOffsetAboveListDp = 12f + BASE_LOGO_HEIGHT_DP * 0.5f
                val settleOffsetAboveListDp = if (signedSlotGapDp >= settleRefDp) {
                    signedSlotGapDp * 0.50f
                } else {
                    refreshAnchorAboveListDp
                }
                val startOffsetAboveListDp = max(lowOffsetAboveListDp, springPhysics.mainReleaseOffsetAboveListDp)

                val lowMainY = listTopLocalYPx - lowOffsetAboveListDp * dpPx
                val settleMainY = listTopLocalYPx - settleOffsetAboveListDp * dpPx
                val startMainY = listTopLocalYPx - startOffsetAboveListDp * dpPx
                val baseMainY = if (isBlooming) {
                    val bu = (elapsed / max(bloomDur, 0.01f)).coerceIn(0f, 1f)
                    lerpF(startMainY, lowMainY, easeOutCubic(bu))
                } else {
                    val reboundStartY = if (bloomDur > 0f) lowMainY else startMainY
                    lerpF(reboundStartY, settleMainY, easeOutCubic((t / 0.55f).coerceIn(0f, 1f)))
                }

                val impactT = if (isBlooming) 0f else ((t - 0.18f) / 0.68f).coerceIn(0f, 1f)
                val bounceWave = sin(impactT * 2.5f * PI.toFloat()) * exp(-impactT * 3.2f)
                val mainScaleX = 1f + bounceWave * 0.115f
                val mainScaleY = 1f - bounceWave * 0.095f
                val mainCenterY = baseMainY + bounceWave * 4.0f * dpPx
                val mainCenterYDp = mainCenterY / dpPx

                springPhysics.lastRenderedMainYDp = mainCenterYDp
                springPhysics.hasLastRenderedMainY = true
                springPhysics.lastRenderedScaleX = mainScaleX
                springPhysics.lastRenderedScaleY = mainScaleY

                if (mainCenterYDp + BASE_LOGO_HEIGHT_DP * 0.85f <= 0f) return@Canvas
                val visibility = scrollFade
                if (visibility <= 0.01f) return@Canvas

                val bloomVisibility = if (isBlooming) {
                    smoothstep(0f, 0.35f, (elapsed / max(bloomDur, 0.01f)).coerceIn(0f, 1f))
                } else {
                    1f
                }
                for (i in MODEX_RAINBOW_COILS.lastIndex downTo 0) {
                    val spec = MODEX_RAINBOW_COILS[i]
                    if (!springPhysics.active[i]) continue
                    val localRebound = max(0f, reboundElapsed - spec.reboundDelaySec)
                    val localT = (localRebound / (CONVERGE_DURATION_SEC - spec.reboundDelaySec)).coerceIn(0f, 1f)
                    if (!isBlooming && localT >= 0.96f) continue

                    val liftDp = springPhysics.liftDp[i]
                    val py = mainCenterY - liftDp * dpPx
                    if (py + baseH * 0.60f <= 0f || py >= h - 1f * dpPx) continue
                    val proximity = (abs(liftDp) / max(18f, spec.coilFrac * 70f)).coerceIn(0f, 1f)
                    val s = lerpF(1f, spec.scale, proximity)
                    val bloomStretch = if (isBlooming) (liftDp / 90f).coerceIn(0f, 1f) else 0f
                    val sx = s * (1f - bloomStretch * 0.04f)
                    val sy = s * (1f + bloomStretch * 0.05f)
                    val c = if (isDark) spec.darkColor else spec.lightColor
                    val maxA = if (isDark) spec.darkAlpha else spec.lightAlpha
                    val alpha = if (isBlooming) {
                        (maxA * 1.06f * max(bloomVisibility, (liftDp / 16f).coerceIn(0f, 1f))).coerceIn(0f, 0.56f)
                    } else {
                        val boost = 1f + sin((localT / 0.55f).coerceIn(0f, 1f) * PI.toFloat()) * 0.16f
                        val fade = 1f - smoothstep(0.52f, 0.94f, localT)
                        (maxA * boost * fade).coerceIn(0f, 0.56f)
                    } * visibility
                    if (alpha <= 0.01f) continue

                    drawColoredOutline(
                        path = echoPath,
                        center = Offset(centerX, py),
                        width = baseW * sx,
                        height = baseH * sy,
                        color = c.copy(alpha = alpha),
                        strokeWidthPx = spec.strokeWidthDp * dpPx
                    )
                }

                val ringU = if (isBlooming) 0f else ((t - 0.26f) / 0.56f).coerceIn(0f, 1f)
                if (ringU > 0.01f && ringU < 0.99f) {
                    val grow = easeOutCubic(ringU)
                    val fade = sin(ringU * PI.toFloat()) * (1f - ringU * 0.30f)
                    drawBrandGradientOutline(
                        path = echoPath,
                        center = Offset(centerX, mainCenterY),
                        width = baseW * (1.03f + grow * 0.46f),
                        height = baseH * (1.03f + grow * 0.44f),
                        alpha = fade * (if (isDark) 0.64f else 0.58f) * visibility,
                        strokeWidthPx = 1.45f * dpPx
                    )
                }

                val mergeSheen = if (!isBlooming && t > 0.28f && t < 0.72f) ((t - 0.28f) / 0.44f).coerceIn(0f, 1f) else null
                drawBrandModexLogo(
                    logoPath = logoPath,
                    layerPaint = layerPaint,
                    center = Offset(centerX, mainCenterY),
                    width = baseW * mainScaleX,
                    height = baseH * mainScaleY,
                    alpha = visibility,
                    shimmerProgress = mergeSheen
                )
            }

            ModexPullPhase.Refreshing -> {
                val hoverAge = phaseElapsedSec.coerceAtLeast(0f)
                val hoverAnchorDp = if (signedSlotGapDp >= settleRefDp) {
                    signedSlotGapDp * 0.50f
                } else {
                    refreshAnchorAboveListDp
                }
                val baseCenterY = listTopLocalYPx - hoverAnchorDp * dpPx
                val idleBobDamping = smoothstep(settleRefDp - 22f, settleRefDp - 4f, signedSlotGapDp)
                val floatWave = sin(hoverAge * 3.6f) * idleBobDamping
                val breathWave = sin(hoverAge * 3.6f - 0.75f) * idleBobDamping
                val sx = 1f + breathWave * 0.026f
                val sy = 1f + breathWave * 0.028f
                val logoCenterY = baseCenterY + floatWave * 2.4f * dpPx
                val logoCenterYDp = logoCenterY / dpPx

                springPhysics.lastRenderedMainYDp = logoCenterYDp
                springPhysics.hasLastRenderedMainY = true
                springPhysics.lastRenderedScaleX = sx
                springPhysics.lastRenderedScaleY = sy

                if (logoCenterYDp + BASE_LOGO_HEIGHT_DP * 0.85f <= 0f) return@Canvas
                val visibility = scrollFade
                if (visibility <= 0.01f) return@Canvas

                val cycle = (hoverAge % 1.35f) / 1.35f
                if (cycle < 0.72f && idleBobDamping > 0.15f) {
                    val eu = cycle / 0.72f
                    val grow = easeOutCubic(eu)
                    val fade = sin(eu * PI.toFloat()) * (1f - eu * 0.42f) * idleBobDamping
                    val nc = if (isDark) Color(0.76f, 0.84f, 0.96f) else Color(0.45f, 0.50f, 0.58f)
                    drawColoredOutline(
                        path = echoPath,
                        center = Offset(centerX, logoCenterY),
                        width = baseW * (1.04f + grow * 0.38f),
                        height = baseH * (1.04f + grow * 0.36f),
                        color = nc.copy(alpha = (fade * (if (isDark) 0.26f else 0.22f) * visibility).coerceIn(0f, 1f)),
                        strokeWidthPx = 1.15f * dpPx
                    )
                }

                drawBrandModexLogo(
                    logoPath = logoPath,
                    layerPaint = layerPaint,
                    center = Offset(centerX, logoCenterY),
                    width = baseW * sx,
                    height = baseH * sy,
                    alpha = visibility,
                    shimmerProgress = null
                )
            }

            ModexPullPhase.Completing -> {
                // Stage 4: Weightless Upward Float & Uniform Dissolve.
                // Floats unobstructed upward across the Top Bar with pure uniform alpha fade
                // (zero mid-air mask or occlusion), staying above the list top.
                val elapsed = phaseElapsedSec.coerceAtLeast(0f)
                val t = (elapsed / EXIT_DURATION_SEC).coerceIn(0f, 1f)

                val lift = 0.30f * (t * t) + 0.70f * smoothstep(0f, 1f, t)
                val naturalYDp = (bleedDp + springPhysics.exitStartOffsetFromSlotTopDp) - lift * springPhysics.exitLiftDistanceDp
                val anchoredListTopYDp = bleedDp + min(springPhysics.exitMinSignedGapDp, signedSlotGapDp)
                val minClearanceAboveListDp = min(springPhysics.exitAnchorAboveListDp, BASE_LOGO_HEIGHT_DP * 0.5f + 8f)
                val maxYAnchoredToListDp = anchoredListTopYDp - minClearanceAboveListDp
                val logoCenterYDp = min(naturalYDp, maxYAnchoredToListDp)
                if (logoCenterYDp + BASE_LOGO_HEIGHT_DP * 0.85f <= 0f) return@Canvas
                val logoCenterY = logoCenterYDp * dpPx

                val launchBreath = sin((t / 0.36f).coerceIn(0f, 1f) * PI.toFloat()) * 0.032f
                val sx = lerpF(springPhysics.exitStartScaleX, 0.86f, lift) + launchBreath
                val sy = lerpF(springPhysics.exitStartScaleY, 0.88f, lift) + launchBreath

                val shimmerU = (t / 0.42f).coerceIn(0f, 1f)
                val fadeU = smoothstep(0.14f, 0.96f, t)
                val logoAlpha = (1f - fadeU).coerceAtLeast(0f).pow(1.35f) * scrollFade
                val frostAmount = smoothstep(0.32f, 0.96f, t) * 0.38f

                val eu = ((t - 0.04f) / 0.56f).coerceIn(0f, 1f)
                if (eu > 0f && eu < 1f && scrollFade > 0.01f) {
                    val grow = easeOutCubic(eu)
                    val fade = sin(eu * PI.toFloat()) * (1f - eu * 0.38f) * scrollFade
                    val nc = if (isDark) Color(0.76f, 0.84f, 0.96f) else Color(0.45f, 0.50f, 0.58f)
                    drawColoredOutline(
                        path = echoPath,
                        center = Offset(centerX, logoCenterY),
                        width = baseW * (1.04f + grow * 0.42f),
                        height = baseH * (1.04f + grow * 0.40f),
                        color = nc.copy(alpha = (fade * (if (isDark) 0.36f else 0.30f)).coerceIn(0f, 1f)),
                        strokeWidthPx = 1.25f * dpPx
                    )
                }

                if (logoAlpha > 0.008f) {
                    drawBrandModexLogo(
                        logoPath = logoPath,
                        layerPaint = layerPaint,
                        center = Offset(centerX, logoCenterY),
                        width = baseW * sx,
                        height = baseH * sy,
                        alpha = logoAlpha,
                        shimmerProgress = if (shimmerU > 0.01f && shimmerU < 0.99f) shimmerU else null,
                        frostBlur = frostAmount
                    )
                }
            }
        }
    }
}

private fun DrawScope.drawColoredOutline(
    path: Path,
    center: Offset,
    width: Float,
    height: Float,
    color: Color,
    strokeWidthPx: Float,
) {
    if (width <= 2f || height <= 2f || color.alpha <= 0.008f) return
    val left = center.x - width * 0.5f
    val top = center.y - height * 0.5f
    buildModexLogoPath(path, left, top, width, height)
    drawPath(
        path = path,
        color = color,
        style = Stroke(width = strokeWidthPx, cap = StrokeCap.Round, join = StrokeJoin.Round)
    )
}

private fun DrawScope.drawBrandGradientOutline(
    path: Path,
    center: Offset,
    width: Float,
    height: Float,
    alpha: Float,
    strokeWidthPx: Float,
) {
    if (width <= 2f || height <= 2f || alpha <= 0.008f) return
    val left = center.x - width * 0.5f
    val top = center.y - height * 0.5f
    buildModexLogoPath(path, left, top, width, height)
    val brush = Brush.linearGradient(
        colorStops = arrayOf(
            0.00f to MODEX_CONVERGE_RING_COLORS[0],
            0.28f to MODEX_CONVERGE_RING_COLORS[1],
            0.55f to MODEX_CONVERGE_RING_COLORS[2],
            0.80f to MODEX_CONVERGE_RING_COLORS[3],
            1.00f to MODEX_CONVERGE_RING_COLORS[4],
        ),
        start = Offset(left, top),
        end = Offset(left + width, top + height)
    )
    drawPath(
        path = path,
        brush = brush,
        alpha = alpha.coerceIn(0f, 1f),
        style = Stroke(width = strokeWidthPx, cap = StrokeCap.Round, join = StrokeJoin.Round)
    )
}

private fun DrawScope.drawBrandModexLogo(
    logoPath: Path,
    layerPaint: Paint,
    center: Offset,
    width: Float,
    height: Float,
    alpha: Float,
    shimmerProgress: Float?,
    frostBlur: Float = 0f,
) {
    if (width <= 2f || height <= 2f) return
    val left = center.x - width * 0.5f
    val top = center.y - height * 0.5f

    if (frostBlur > 0.03f) {
        val f = frostBlur.coerceIn(0f, 1f)
        val haloRadius = max(width, height) * (0.72f + f * 0.36f)
        val haloBrush = Brush.radialGradient(
            colorStops = arrayOf(
                0.00f to Color(0xFF60A5FA).copy(alpha = (alpha * f * 0.24f).coerceIn(0f, 1f)),
                0.55f to Color(0xFF60A5FA).copy(alpha = (alpha * f * 0.10f).coerceIn(0f, 1f)),
                1.00f to Color.Transparent,
            ),
            center = center,
            radius = haloRadius
        )
        drawCircle(brush = haloBrush, radius = haloRadius, center = center)
    }

    buildModexLogoPath(logoPath, left, top, width, height)

    val cloudBaseBrush = Brush.linearGradient(
        colorStops = arrayOf(
            0.00f to MODEX_LOGO_GRADIENT_COLORS[0],
            0.28f to MODEX_LOGO_GRADIENT_COLORS[1],
            0.55f to MODEX_LOGO_GRADIENT_COLORS[2],
            0.80f to MODEX_LOGO_GRADIENT_COLORS[3],
            1.00f to MODEX_LOGO_GRADIENT_COLORS[4],
        ),
        start = Offset(left + width * 0.14f, top + height * 0.04f),
        end = Offset(left + width * 0.88f, top + height * 0.96f)
    )

    val topGlossCenter = Offset(left + width * 0.34f, top + height * 0.18f)
    val topGlossBrush = Brush.radialGradient(
        colorStops = arrayOf(
            0.00f to MODEX_LOGO_HIGHLIGHT_COLORS[0].copy(alpha = 0.42f),
            0.45f to MODEX_LOGO_HIGHLIGHT_COLORS[1].copy(alpha = 0.14f),
            1.00f to MODEX_LOGO_HIGHLIGHT_COLORS[1].copy(alpha = 0.00f),
        ),
        center = topGlossCenter,
        radius = width * 0.52f
    )

    val bounds = Rect(left - 4f, top - 4f, left + width + 4f, top + height + 4f)
    drawIntoCanvas { canvas ->
        layerPaint.alpha = alpha.coerceIn(0f, 1f)
        canvas.saveLayer(bounds, layerPaint)
        clipPath(logoPath) {
            drawRect(brush = cloudBaseBrush, topLeft = Offset(left, top), size = Size(width, height))
            drawRect(brush = topGlossBrush, topLeft = Offset(left, top), size = Size(width, height))
            if (shimmerProgress != null) {
                val sweepX = lerpF(left - width * 0.45f, left + width * 1.45f, shimmerProgress)
                val bandW = width * 0.34f
                val sheenAlpha = (sin(shimmerProgress * PI.toFloat()) * 0.74f).coerceIn(0f, 1f)
                val shimmerBrush = Brush.linearGradient(
                    colorStops = arrayOf(
                        0.00f to Color.White.copy(alpha = 0f),
                        0.50f to Color.White.copy(alpha = sheenAlpha),
                        1.00f to Color.White.copy(alpha = 0f)
                    ),
                    start = Offset(sweepX - bandW, top - height * 0.2f),
                    end = Offset(sweepX + bandW, top + height * 1.2f)
                )
                drawRect(
                    brush = shimmerBrush,
                    topLeft = Offset(left, top),
                    size = Size(width, height),
                    blendMode = BlendMode.Screen
                )
            }
        }
        canvas.restore()
    }
}

internal const val MODEX_CLOUD_START_X = 0.91938f
internal const val MODEX_CLOUD_START_Y = 0.39220f

/** 21 cubic Bezier segments normalized to [0, 1] x [0, 1] traced from `drawable-nodpi/modex.png`. */
internal val MODEX_CLOUD_CUBICS: FloatArray = floatArrayOf(
    0.96357f, 0.43896f, 0.99659f, 0.48839f, 0.99970f, 0.55515f,
    1.00000f, 0.64144f, 0.96662f, 0.71533f, 0.89932f, 0.76815f,
    0.87342f, 0.78847f, 0.84250f, 0.80066f, 0.81152f, 0.81041f,
    0.78111f, 0.91442f, 0.68967f, 0.99467f, 0.57926f, 0.99971f,
    0.50328f, 1.00000f, 0.43787f, 0.97625f, 0.38459f, 0.92228f,
    0.38377f, 0.92241f, 0.38303f, 0.92157f, 0.38220f, 0.92154f,
    0.37763f, 0.92139f, 0.37173f, 0.92439f, 0.36722f, 0.92539f,
    0.35901f, 0.92721f, 0.35021f, 0.92866f, 0.34186f, 0.92968f,
    0.31727f, 0.93267f, 0.29194f, 0.93048f, 0.26770f, 0.92573f,
    0.17193f, 0.90697f, 0.09193f, 0.82196f, 0.06887f, 0.72841f,
    0.05802f, 0.68438f, 0.06234f, 0.64432f, 0.07144f, 0.60069f,
    0.02952f, 0.55202f, 0.00156f, 0.50578f, 0.00005f, 0.43923f,
    0.00000f, 0.36134f, 0.03968f, 0.27955f, 0.10323f, 0.23455f,
    0.12973f, 0.21578f, 0.15855f, 0.20395f, 0.18827f, 0.19275f,
    0.19675f, 0.16472f, 0.20718f, 0.13716f, 0.22406f, 0.11292f,
    0.27113f, 0.04528f, 0.34660f, 0.00362f, 0.42860f, 0.00018f,
    0.47529f, 0.00000f, 0.52650f, 0.01230f, 0.56568f, 0.03820f,
    0.58383f, 0.05020f, 0.59910f, 0.06496f, 0.61462f, 0.08002f,
    0.64628f, 0.07480f, 0.67881f, 0.06778f, 0.71139f, 0.07287f,
    0.82378f, 0.09042f, 0.90487f, 0.17348f, 0.92583f, 0.28488f,
    0.93268f, 0.32127f, 0.92469f, 0.35653f, 0.91938f, 0.39220f,
)

internal const val MODEX_HOLLOW_M_START_X = 0.25900f
internal const val MODEX_HOLLOW_M_START_Y = 0.33746f

/** 30 cubic Bezier segments normalized to the cloud [0, 1] x [0, 1] frame for the inner hollow M cutout. */
internal val MODEX_HOLLOW_M_CUBICS: FloatArray = floatArrayOf(
    0.26786f, 0.31918f, 0.27742f, 0.30291f, 0.29049f, 0.28736f,
    0.29835f, 0.27801f, 0.31104f, 0.27011f, 0.32252f, 0.26625f,
    0.33110f, 0.26336f, 0.33872f, 0.26212f, 0.34770f, 0.26167f,
    0.41851f, 0.25811f, 0.44685f, 0.33441f, 0.46873f, 0.38835f,
    0.47488f, 0.40351f, 0.47997f, 0.41923f, 0.48848f, 0.43327f,
    0.49146f, 0.43819f, 0.49504f, 0.44402f, 0.50088f, 0.44586f,
    0.50877f, 0.44834f, 0.51537f, 0.44002f, 0.51860f, 0.43388f,
    0.52786f, 0.41622f, 0.53489f, 0.39795f, 0.54210f, 0.37933f,
    0.56344f, 0.32420f, 0.60218f, 0.24631f, 0.67485f, 0.26338f,
    0.71459f, 0.27271f, 0.73593f, 0.31543f, 0.75020f, 0.34975f,
    0.78307f, 0.42879f, 0.79240f, 0.51493f, 0.82331f, 0.59473f,
    0.83231f, 0.61795f, 0.84462f, 0.64018f, 0.85967f, 0.66003f,
    0.86734f, 0.67014f, 0.88292f, 0.68296f, 0.88086f, 0.69733f,
    0.87634f, 0.72877f, 0.83882f, 0.71579f, 0.82161f, 0.70488f,
    0.77926f, 0.67802f, 0.75456f, 0.63037f, 0.73110f, 0.58757f,
    0.72240f, 0.57170f, 0.71268f, 0.55643f, 0.70260f, 0.54139f,
    0.68683f, 0.51785f, 0.65506f, 0.48780f, 0.62708f, 0.51217f,
    0.61982f, 0.51849f, 0.61428f, 0.52602f, 0.60934f, 0.53421f,
    0.58658f, 0.57195f, 0.57917f, 0.61700f, 0.55740f, 0.65522f,
    0.54756f, 0.67249f, 0.53263f, 0.69420f, 0.51142f, 0.69786f,
    0.48345f, 0.70268f, 0.46318f, 0.68133f, 0.45020f, 0.65929f,
    0.42780f, 0.62127f, 0.41934f, 0.57684f, 0.39736f, 0.53870f,
    0.38781f, 0.52214f, 0.37687f, 0.50559f, 0.35648f, 0.50270f,
    0.32685f, 0.49848f, 0.29647f, 0.54441f, 0.28473f, 0.56674f,
    0.26533f, 0.60366f, 0.24462f, 0.64196f, 0.21730f, 0.67361f,
    0.19971f, 0.69398f, 0.17647f, 0.71276f, 0.14917f, 0.71724f,
    0.12859f, 0.72062f, 0.11700f, 0.70203f, 0.12507f, 0.68405f,
    0.13094f, 0.67098f, 0.14301f, 0.66060f, 0.15125f, 0.64894f,
    0.16660f, 0.62722f, 0.17793f, 0.60238f, 0.18648f, 0.57724f,
    0.21331f, 0.49842f, 0.22248f, 0.41284f, 0.25900f, 0.33746f,
)

private fun buildModexLogoPath(
    path: Path,
    left: Float,
    top: Float,
    width: Float,
    height: Float,
) {
    path.reset()
    path.fillType = PathFillType.EvenOdd
    path.moveTo(left + MODEX_CLOUD_START_X * width, top + MODEX_CLOUD_START_Y * height)
    var i = 0
    while (i < MODEX_CLOUD_CUBICS.size) {
        path.cubicTo(
            left + MODEX_CLOUD_CUBICS[i] * width,
            top + MODEX_CLOUD_CUBICS[i + 1] * height,
            left + MODEX_CLOUD_CUBICS[i + 2] * width,
            top + MODEX_CLOUD_CUBICS[i + 3] * height,
            left + MODEX_CLOUD_CUBICS[i + 4] * width,
            top + MODEX_CLOUD_CUBICS[i + 5] * height,
        )
        i += 6
    }
    path.close()

    path.moveTo(left + MODEX_HOLLOW_M_START_X * width, top + MODEX_HOLLOW_M_START_Y * height)
    i = 0
    while (i < MODEX_HOLLOW_M_CUBICS.size) {
        path.cubicTo(
            left + MODEX_HOLLOW_M_CUBICS[i] * width,
            top + MODEX_HOLLOW_M_CUBICS[i + 1] * height,
            left + MODEX_HOLLOW_M_CUBICS[i + 2] * width,
            top + MODEX_HOLLOW_M_CUBICS[i + 3] * height,
            left + MODEX_HOLLOW_M_CUBICS[i + 4] * width,
            top + MODEX_HOLLOW_M_CUBICS[i + 5] * height,
        )
        i += 6
    }
    path.close()
}

private fun lerpF(a: Float, b: Float, t: Float): Float = a + (b - a) * t

private fun smoothstep(edge0: Float, edge1: Float, x: Float): Float {
    val t = ((x - edge0) / (edge1 - edge0)).coerceIn(0f, 1f)
    return t * t * (3f - 2f * t)
}

private fun easeOutCubic(t: Float): Float {
    val u = 1f - t
    return 1f - u * u * u
}
