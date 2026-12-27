package page.modex.app

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ModexPullToRefreshTest {
    private fun hueDegrees(argb: Int): Double? {
        val r = ((argb shr 16) and 0xff) / 255.0
        val g = ((argb shr 8) and 0xff) / 255.0
        val b = (argb and 0xff) / 255.0
        val maxC = maxOf(r, g, b)
        val minC = minOf(r, g, b)
        val delta = maxC - minC
        if (delta < 0.04) return null
        val raw =
            when (maxC) {
                r -> ((g - b) / delta) % 6.0
                g -> ((b - r) / delta) + 2.0
                else -> ((r - g) / delta) + 4.0
            }
        val deg = raw * 60.0
        return if (deg < 0.0) deg + 360.0 else deg
    }

    private fun lightness(argb: Int): Double {
        val r = ((argb shr 16) and 0xff) / 255.0
        val g = ((argb shr 8) and 0xff) / 255.0
        val b = (argb and 0xff) / 255.0
        return (maxOf(r, g, b) + minOf(r, g, b)) * 0.5
    }

    private fun assertNoMagentaPurpleOrPink(label: String, color: Color) {
        val argb = color.toArgb()
        val hue = hueDegrees(argb) ?: return
        assertFalse(
            "$label (#%08x) hue=%.1f° violates zero-magenta/purple/pink redline".format(argb, hue),
            hue in 255.0..350.0,
        )
    }

    private fun assertModexBlueBand(label: String, color: Color) {
        assertNoMagentaPurpleOrPink(label, color)
        val argb = color.toArgb()
        val hue = hueDegrees(argb)
        assertTrue(
            "$label (#%08x) hue=$hue must stay within monochromatic Modex blue band [195°, 235°]".format(argb),
            hue != null && hue in 195.0..235.0,
        )
    }

    @Test
    fun modexCloudAndHollowMCubicsAreValidClosedAndStrictlyNormalized() {
        assertTrue(MODEX_LOGO_ASPECT_RATIO in 0.95f..1.10f)
        assertTrue(BASE_LOGO_HEIGHT_DP in 26.0f..32.0f)

        // Outer cloud silhouette
        assertEquals(0, MODEX_CLOUD_CUBICS.size % 6)
        assertTrue("Cloud should have >= 12 cubic segments", MODEX_CLOUD_CUBICS.size / 6 >= 12)
        var cloudMinX = Float.POSITIVE_INFINITY
        var cloudMaxX = Float.NEGATIVE_INFINITY
        var cloudMinY = Float.POSITIVE_INFINITY
        var cloudMaxY = Float.NEGATIVE_INFINITY
        for (i in MODEX_CLOUD_CUBICS.indices step 2) {
            val x = MODEX_CLOUD_CUBICS[i]
            val y = MODEX_CLOUD_CUBICS[i + 1]
            assertTrue("Cloud x[$i]=$x must be finite and in [0, 1]", x.isFinite() && x in 0f..1f)
            assertTrue("Cloud y[${i + 1}]=$y must be finite and in [0, 1]", y.isFinite() && y in 0f..1f)
            cloudMinX = minOf(cloudMinX, x)
            cloudMaxX = maxOf(cloudMaxX, x)
            cloudMinY = minOf(cloudMinY, y)
            cloudMaxY = maxOf(cloudMaxY, y)
        }
        assertTrue("Cloud spans full normalized width", cloudMinX <= 0.01f && cloudMaxX >= 0.99f)
        assertTrue("Cloud spans full normalized height", cloudMinY <= 0.01f && cloudMaxY >= 0.99f)
        assertEquals(MODEX_CLOUD_START_X, MODEX_CLOUD_CUBICS[MODEX_CLOUD_CUBICS.size - 2], 1e-5f)
        assertEquals(MODEX_CLOUD_START_Y, MODEX_CLOUD_CUBICS[MODEX_CLOUD_CUBICS.size - 1], 1e-5f)

        // Inner hollow M cutout
        assertEquals(0, MODEX_HOLLOW_M_CUBICS.size % 6)
        assertTrue("Hollow M should have >= 16 cubic segments", MODEX_HOLLOW_M_CUBICS.size / 6 >= 16)
        var mMinX = Float.POSITIVE_INFINITY
        var mMaxX = Float.NEGATIVE_INFINITY
        var mMinY = Float.POSITIVE_INFINITY
        var mMaxY = Float.NEGATIVE_INFINITY
        for (i in MODEX_HOLLOW_M_CUBICS.indices step 2) {
            val x = MODEX_HOLLOW_M_CUBICS[i]
            val y = MODEX_HOLLOW_M_CUBICS[i + 1]
            assertTrue("Hollow M x[$i]=$x must be strictly inside cloud", x.isFinite() && x in 0.05f..0.95f)
            assertTrue("Hollow M y[${i + 1}]=$y must be strictly inside cloud", y.isFinite() && y in 0.15f..0.85f)
            mMinX = minOf(mMinX, x)
            mMaxX = maxOf(mMaxX, x)
            mMinY = minOf(mMinY, y)
            mMaxY = maxOf(mMaxY, y)
        }
        assertTrue("Hollow M horizontally centered inside cloud", mMinX in 0.08f..0.18f && mMaxX in 0.82f..0.92f)
        assertTrue("Hollow M vertically centered inside cloud", mMinY in 0.20f..0.32f && mMaxY in 0.68f..0.78f)
        assertEquals(MODEX_HOLLOW_M_START_X, MODEX_HOLLOW_M_CUBICS[MODEX_HOLLOW_M_CUBICS.size - 2], 1e-5f)
        assertEquals(MODEX_HOLLOW_M_START_Y, MODEX_HOLLOW_M_CUBICS[MODEX_HOLLOW_M_CUBICS.size - 1], 1e-5f)
    }

    @Test
    fun blueSpringCoilsProgressFromDeepToLightToTranslucentWithinModexBlueBand() {
        assertEquals(7, MODEX_BLUE_COILS.size)
        for (i in MODEX_BLUE_COILS.indices) {
            val coil = MODEX_BLUE_COILS[i]
            assertModexBlueBand("coil[$i].light", coil.lightColor)
            assertModexBlueBand("coil[$i].dark", coil.darkColor)
            if (i > 0) {
                val prev = MODEX_BLUE_COILS[i - 1]
                assertTrue(coil.coilFrac > prev.coilFrac)
                assertTrue(coil.reboundDelaySec < prev.reboundDelaySec)
                assertTrue(coil.strokeWidthDp < prev.strokeWidthDp)
                // Strictly deep -> light blue progression along the tail
                assertTrue(
                    "coil[$i].light must lighten from coil[${i - 1}].light",
                    lightness(coil.lightColor.toArgb()) > lightness(prev.lightColor.toArgb()),
                )
                assertTrue(
                    "coil[$i].dark must lighten from coil[${i - 1}].dark",
                    lightness(coil.darkColor.toArgb()) > lightness(prev.darkColor.toArgb()),
                )
                // Strictly solid/rich -> translucent fade along the tail
                assertTrue(coil.lightAlpha < prev.lightAlpha)
                assertTrue(coil.darkAlpha < prev.darkAlpha)
            }
        }
        assertEquals(1.0f, MODEX_BLUE_COILS.last().coilFrac, 1e-5f)
        assertEquals(0.0f, MODEX_BLUE_COILS.last().reboundDelaySec, 1e-5f)
        assertTrue(MODEX_BLUE_COILS.last().lightAlpha <= 0.16f)
        assertTrue(MODEX_BLUE_COILS.last().darkAlpha <= 0.16f)

        fun assertGradientListClean(prefix: String, colors: List<Color>) {
            colors.forEachIndexed { idx, c -> assertModexBlueBand("$prefix[$idx]", c) }
            for (i in 0 until colors.lastIndex) {
                val a = colors[i]
                val b = colors[i + 1]
                val mid = Color(
                    red = (a.red + b.red) * 0.5f,
                    green = (a.green + b.green) * 0.5f,
                    blue = (a.blue + b.blue) * 0.5f,
                    alpha = 1f,
                )
                assertModexBlueBand("$prefix.mid[$i]", mid)
            }
        }

        assertGradientListClean("logoGradient", MODEX_LOGO_GRADIENT_COLORS)
        assertGradientListClean("logoHighlight", MODEX_LOGO_HIGHLIGHT_COLORS)
        assertGradientListClean("convergeRing", MODEX_CONVERGE_RING_COLORS)
    }
}
