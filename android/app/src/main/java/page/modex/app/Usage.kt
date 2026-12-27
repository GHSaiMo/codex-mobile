package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import java.time.LocalDate
import java.util.Locale
import kotlinx.coroutines.launch

// Android adaptation of Multigravity's TokenHistoryChartsView. License in
// assets/Multigravity-LICENSE.txt.
internal enum class Chart(private val titleKey: String) {
    BARS("近 14 日趋势"),
    HEAT("近 20 周热力图");

    val title: String
        get() = titleKey.loc
}

internal class UsageSeries(row: Obj, val today: LocalDate = LocalDate.now()) {
    private val summary = row["summary"].obj()

    fun total(key: String): Long? = summary.int(key)?.takeIf { it >= 0 }

    val days =
        row["dailyUsageBuckets"]
            .rows()
            .mapNotNull {
                val day =
                    runCatching { LocalDate.parse(it.str("startDate")) }.getOrNull()
                        ?: return@mapNotNull null
                val count = it.int("tokens") ?: return@mapNotNull null
                if (count < 0 || day.year !in 1..9999) return@mapNotNull null
                day to count
            }
            .toMap()
            .toSortedMap()
    val end = days.keys.lastOrNull() ?: today
    private val anchor = maxOf(today, end)

    private fun dates(n: Int) = (n - 1 downTo 0).map { anchor.minusDays(it.toLong()) }

    val weekRecords = dates(7).mapNotNull { days[it] }
    val week =
        weekRecords
            .takeIf { it.isNotEmpty() }
            ?.let { values ->
                runCatching { values.reduce { a, b -> Math.addExact(a, b) } }.getOrNull()
            }
    val chart = dates(14)
    val peak = chart.mapNotNull { days[it] }.maxOrNull()?.coerceAtLeast(1) ?: 1
    val active = days.count { it.value > 0 }
    val shareable = total("lifetimeTokens") != null || days.isNotEmpty()
    val defaultChart = if (active < 28) Chart.BARS else Chart.HEAT
    private val highest = days.values.maxOrNull()?.coerceAtLeast(1) ?: 1

    // Each column starts on Sunday. No phantom days after the newest available date.
    val weeks: List<List<LocalDate?>> = run {
        val first = anchor.minusDays((anchor.dayOfWeek.value % 7).toLong()).minusWeeks(19)
        List(20) { w ->
            List(7) { d -> first.plusDays((w * 7 + d).toLong()).takeUnless { it > anchor } }
        }
    }

    fun level(date: LocalDate): Int {
        val value = days[date] ?: return -1
        val ratio = value.toDouble() / highest
        return when {
            value == 0L -> 0
            ratio < .2 -> 1
            ratio < .45 -> 2
            ratio < .75 -> 3
            else -> 4
        }
    }
}

internal class UsageState(val data: UsageSeries, savedChart: String) {
    var selected by mutableStateOf(data.end)
    var chart by mutableStateOf(Chart.entries.find { it.name == savedChart } ?: data.defaultChart)
    var export by mutableStateOf("")
}

@Composable
private fun Metric(title: String, value: Long?, detail: String, modifier: Modifier) {
    Column(
        modifier.clip(RoundedCornerShape(15.dp)).background(paint.card).padding(13.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Label(title, 13, paint.sub, bold = true)
        Label(compact(value), 22, bold = true, lines = 1)
        Label(detail, 12, paint.muted)
    }
}

@Composable
internal fun Usage(state: UsageState, save: (Chart) -> Unit) {
    val data = state.data
    val active = data.total("currentStreakDays")
    val longest = data.total("longestStreakDays")
    Column(
        Modifier.fillMaxWidth().padding(top = 7.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().height(IntrinsicSize.Min),
            horizontalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Metric(
                if (data.end == data.today) "今日消耗".loc else "最新单日".loc,
                data.days[data.end],
                active?.let { "连续活跃 %d 天".loc(it) } ?: "按上报日期".loc,
                Modifier.weight(1f).fillMaxHeight(),
            )
            Metric(
                "近 7 日".loc,
                data.week,
                "%d 天有记录".loc(data.weekRecords.size),
                Modifier.weight(1f).fillMaxHeight(),
            )
        }
        Row(
            Modifier.fillMaxWidth().height(IntrinsicSize.Min),
            horizontalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Metric(
                "累计总 Token".loc,
                data.total("lifetimeTokens"),
                "账号累计用量".loc,
                Modifier.weight(1f).fillMaxHeight(),
            )
            Metric(
                "单日峰值".loc,
                data.total("peakDailyTokens"),
                longest?.let { "最长连续 %d 天".loc(it) } ?: "历史最高".loc,
                Modifier.weight(1f).fillMaxHeight(),
            )
        }
        data.total("longestRunningTurnSec")?.let {
            val duration =
                String.format(Locale.ROOT, "%d:%02d:%02d", it / 3600, it / 60 % 60, it % 60)
            Panel(color = paint.accent.copy(.075f)) {
                Line("最长单轮运行时间".loc, duration, RI.AccessTime, paint.accent)
            }
        }
        if (data.days.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(13.dp))
                    .background(paint.card)
                    .padding(13.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Label(
                    "记录中有 %d 个活跃日".loc(data.active),
                    13,
                    paint.sub,
                    modifier = Modifier.weight(1f),
                )
                Label(state.chart.title, 13, paint.sub)
            }
            HistoryCharts(state, save)
            Panel {
                Line(
                    "%s 用量明细".loc(state.selected.toString()),
                    formatted(data.days[state.selected]),
                    detailTint = paint.blue,
                )
            }
            Foot("按 Codex 返回的日期统计。横滑切换图表，轻点查看当天用量。缺少记录的日期不计入合计。".loc)
        } else Foot("暂无每日用量记录".loc)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun HistoryCharts(state: UsageState, save: (Chart) -> Unit) {
    val pager = rememberPagerState(initialPage = state.chart.ordinal) { Chart.entries.size }
    val scope = rememberCoroutineScope()
    LaunchedEffect(pager.settledPage) {
        val chart = Chart.entries[pager.settledPage]
        if (state.chart != chart) {
            state.chart = chart
            save(chart)
        }
    }
    Panel {
        BoxWithConstraints(Modifier.fillMaxWidth().padding(top = 13.dp)) {
            val labelSpace = with(LocalDensity.current) { 48.sp.toDp() }
            HorizontalPager(state = pager, modifier = Modifier.fillMaxWidth()) { page ->
                Column(
                    Modifier.fillMaxWidth()
                        .height(labelSpace + maxOf(116.dp, maxWidth * .34f))
                        .padding(horizontal = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (Chart.entries[page] == Chart.BARS) BarChart(state) else HeatChart(state)
                }
            }
        }
        Row(Modifier.align(Alignment.CenterHorizontally).padding(bottom = 4.dp)) {
            Chart.entries.forEach { chart ->
                val active = pager.currentPage == chart.ordinal
                Box(
                    Modifier.size(34.dp, 26.dp)
                        .semantics {
                            contentDescription = chart.title
                            selected = active
                        }
                        .clickable { scope.launch { pager.animateScrollToPage(chart.ordinal) } },
                    contentAlignment = Alignment.Center,
                ) {
                    Box(
                        Modifier.size(if (active) 17.dp else 6.dp, 6.dp)
                            .clip(CircleShape)
                            .background(if (active) paint.sub else paint.line)
                    )
                }
            }
        }
    }
}

@Composable
private fun ColumnScope.BarChart(state: UsageState) {
    val data = state.data
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Label("近 14 日趋势".loc, 13, bold = true)
        Label(
            "峰值 %s".loc(compact(data.chart.mapNotNull { data.days[it] }.maxOrNull())),
            12,
            paint.sub,
        )
    }
    Row(
        Modifier.fillMaxWidth().weight(1f),
        verticalAlignment = Alignment.Bottom,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        data.chart.forEach { day ->
            val n = data.days[day]
            Box(
                Modifier.weight(1f).fillMaxHeight().dayPicker(state, day),
                contentAlignment = Alignment.BottomCenter,
            ) {
                val fraction = (n ?: 0L).toFloat() / data.peak
                val tint =
                    when {
                        n == null -> paint.line
                        day == state.selected -> paint.accent
                        else -> paint.green
                    }
                Box(
                    Modifier.fillMaxWidth()
                        .fillMaxHeight(fraction.coerceIn(.026f, 1f))
                        .clip(RoundedCornerShape(4.dp))
                        .background(tint)
                )
            }
        }
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        listOf(0, 6, 13).forEach { i -> Label(data.chart[i].toString().drop(5), 11, paint.sub) }
    }
}

@Composable
private fun heatColor(level: Int) =
    when (level) {
        -1 -> paint.line.copy(.45f)
        0 -> paint.line
        1 -> paint.green.copy(.26f)
        2 -> paint.green.copy(.50f)
        3 -> paint.green.copy(.78f)
        else -> paint.green
    }

private fun Modifier.dayPicker(state: UsageState, day: LocalDate): Modifier {
    val amount = state.data.days[day] ?: return this
    return semantics {
            contentDescription = "%s，%s Token".loc(day.toString(), formatted(amount))
            selected = state.selected == day
        }
        .clickable { state.selected = day }
}

@Composable
private fun ColumnScope.HeatChart(state: UsageState) {
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Label("每日活跃密度".loc, 13, bold = true, modifier = Modifier.weight(1f))
        Label("少".loc, 11, paint.sub)
        repeat(5) {
            Box(Modifier.size(8.dp).clip(RoundedCornerShape(2.dp)).background(heatColor(it)))
        }
        Label("多".loc, 11, paint.sub)
    }
    Row(
        Modifier.fillMaxWidth().weight(1f),
        horizontalArrangement = Arrangement.spacedBy(3.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        state.data.weeks.forEach { week ->
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                week.forEach { day ->
                    val cell = Modifier.fillMaxWidth().aspectRatio(1f)
                    if (day == null) Spacer(cell)
                    else
                        Box(
                            cell
                                .clip(RoundedCornerShape(3.dp))
                                .background(heatColor(state.data.level(day)))
                                .then(
                                    if (state.selected == day)
                                        Modifier.border(
                                            1.5.dp,
                                            paint.blue,
                                            RoundedCornerShape(3.dp),
                                        )
                                    else Modifier
                                )
                                .dayPicker(state, day)
                        )
                }
            }
        }
    }
}
