package page.modex.app

import java.time.DayOfWeek
import java.time.LocalDate
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class UsageTest {
    @Before
    fun pinSimplifiedChineseLocale() {
        L10n.setLanguage(L10n.AppLang.ZH)
    }

    @After
    fun resetLocale() {
        L10n.setLanguage(L10n.AppLang.SYSTEM)
    }
    private val today = LocalDate.of(2026, 1, 1)

    private fun row(day: LocalDate, count: Long?) =
        fields("startDate" to day.toString(), "tokens" to count)

    private fun sample(vararg days: Obj) =
        UsageSeries(fields("dailyUsageBuckets" to days.toList()), today)

    @Test
    fun staleWindowsNeverBecomeFreshOrInheritAnUnreportedPercentage() {
        val elapsed = fields("usedPercent" to 15, "resetsAt" to 1234)
        assertTrue(elapsed.resetPassed(1234))
        assertFalse(elapsed.resetPassed(1233))
        assertFalse(Empty.resetPassed(1))
        assertEquals(85, elapsed.remaining())
        assertNull(fields("usedPercent" to -1).remaining())
        assertNull(fields("usedPercent" to 101).remaining())
        assertNull(Empty.remaining())
        assertEquals("待更新", remainingTime(1L, 60L))
        assertEquals("即将刷新", remainingTime(70L, 60L))
        assertEquals("1小时1分钟", remainingTime(3720L, 60L))
    }

    @Test
    fun weeksStartOnSundayAndDoNotWrapIntoFutureDates() {
        val data = sample(row(today, 91), row(today.minusDays(3), 0))
        assertEquals(20, data.weeks.size)
        assertTrue(data.weeks.all { it.size == 7 && it.first()?.dayOfWeek == DayOfWeek.SUNDAY })
        assertEquals(today, data.weeks.last()[4])
        assertNull(data.weeks.last()[5])
        assertEquals(0, data.level(today.minusDays(3)))
        assertEquals(-1, data.level(today.minusDays(2)))
        assertEquals(4, data.level(today))
        assertEquals(1, data.active)
        assertEquals(2, data.weekRecords.size)
    }

    @Test
    fun historicDataCannotImplyRecentUsage() {
        val old = today.minusDays(15)
        val data = sample(row(old, 37))
        assertEquals(old, data.end)
        assertEquals(today, data.chart.last())
        assertNull(data.week)
        assertEquals(37L, data.days[data.end])
        val remote = today.plusDays(1)
        val next = sample(row(remote, 9))
        assertEquals(remote, next.chart.last())
        assertEquals(9L, next.week)
    }

    @Test
    fun savedChartTakesPrecedenceOverDensity() {
        val data = sample(*(0..27).map { row(today.minusDays(it.toLong()), 1) }.toTypedArray())
        assertEquals(Chart.HEAT, data.defaultChart)
        assertEquals(Chart.BARS, UsageState(data, "BARS").chart)
        assertEquals(Chart.HEAT, UsageState(data, "unknown").chart)
        assertEquals(Chart.BARS, sample(row(today, 50)).defaultChart)
    }

    @Test
    fun noNegativeOrWrappedTotalsArePresented() {
        assertNull(
            UsageSeries(fields("summary" to fields("lifetimeTokens" to -5)), today)
                .total("lifetimeTokens")
        )
        assertNull(sample(row(today, Long.MAX_VALUE), row(today.minusDays(1), 1)).week)
        assertFalse(sample(row(today, null)).shareable)
        assertTrue(sample(row(today, 0)).shareable)
    }
}
