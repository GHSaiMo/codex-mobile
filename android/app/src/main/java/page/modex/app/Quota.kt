package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.*
import java.text.NumberFormat
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

internal fun compact(n: Long?): String {
    if (n == null) return "—"
    for ((divisor, unit) in listOf(1e12 to "T", 1e9 to "B", 1e6 to "M", 1e3 to "K")) {
        if (n >= divisor) return String.format(Locale.ROOT, "%.2f%s", n / divisor, unit)
    }
    return n.toString()
}

internal fun formatted(n: Long?) = n?.let { NumberFormat.getIntegerInstance().format(it) } ?: "—"

private fun Obj.tier() =
    when (val plan = str("plan")) {
        "prolite" -> "Pro Lite"
        "promax" -> "Pro Max"
        "hc_consumption" -> "HC"
        else -> plan.replace("_", " ").replaceFirstChar { it.uppercase() }
    }

internal fun Obj.remaining() =
    int("usedPercent")?.takeIf { it in 0L..100L }?.let { 100 - it.toInt() }

internal fun Obj.resetPassed(now: Long) = int("resetsAt")?.let { it in 1..now } == true

@Composable
private fun quotaClock(): Long {
    val now by
        produceState(System.currentTimeMillis() / 1000) {
            while (true) {
                delay(30_000)
                value = System.currentTimeMillis() / 1000
            }
        }
    return now
}

private fun Obj.interval(): String {
    val t = int("windowDurationMins") ?: 0
    return when {
        t <= 0 -> "当前周期"
        t % 1440 == 0L -> "${t/1440} 天"
        t % 60 == 0L -> "${t/60} 小时"
        else -> "$t 分钟"
    }
}

@Composable
private fun quotaColor(amount: Int?) =
    when {
        amount == null -> paint.muted
        amount <= 10 -> paint.red
        amount <= 30 -> paint.orange
        else -> paint.green
    }

@Composable
fun Track(fraction: Float, color: Color, modifier: Modifier = Modifier, height: Int = 5) {
    Box(modifier.height(height.dp).clip(CircleShape).background(paint.muted.copy(.21f))) {
        Box(
            Modifier.fillMaxHeight()
                .fillMaxWidth(fraction.coerceIn(0f, 1f))
                .clip(CircleShape)
                .background(color)
        )
    }
}

@Composable
fun QuotaStrip(s: Session, open: () -> Unit) {
    val data = s.limits
    val first = data["primary"].obj().ifEmpty { data["secondary"].obj() }.let { Obj(it) }
    val amount = first.remaining()
    val now = quotaClock()
    val color = if (first.resetPassed(now)) paint.muted else quotaColor(amount)
    val caption =
        listOf(data.tier(), if (amount == null) "账户与配额" else first.interval())
            .filter { it.isNotEmpty() }
            .joinToString(" · ")
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(paint.soft)
            .clickable(onClick = open)
            .padding(horizontal = 11.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Glyph(RI.Bolt, color, 17)
        Label(caption, 12, bold = true, lines = 1)
        if (amount != null) {
            Track(amount / 100f, color, Modifier.weight(1f), 4)
            Label("$amount%", 12, color, true)
            if (LocalDensity.current.fontScale <= 1.25f)
                Label(remainingTime(first.int("resetsAt"), now), 11, paint.sub, lines = 1)
        } else Spacer(Modifier.weight(1f))
        Box(
            Modifier.size(8.dp)
                .clip(CircleShape)
                .background(
                    if (s.mobile.issue == null && s.quotaProblem == null) paint.green
                    else paint.orange
                )
        )
    }
}

internal fun remainingTime(epoch: Long?, now: Long): String {
    if (epoch == null || epoch <= 0) return ""
    if (epoch <= now) return "待更新"
    val minutes = (epoch - now) / 60
    return when {
        minutes <= 0 -> "即将刷新"
        minutes >= 1440 -> "${minutes / 1440}天${minutes % 1440 / 60}小时"
        minutes >= 60 -> "${minutes / 60}小时${minutes % 60}分钟"
        else -> "$minutes 分钟"
    }
}

@Composable
private fun Windows(row: Obj, caption: String = "Codex", stale: Boolean = false) {
    val windows =
        listOf("primary", "secondary").map { row[it].obj() }.filter { it.remaining() != null }
    val now = quotaClock()
    @Composable
    fun window(w: Obj, modifier: Modifier) {
        val n = w.remaining() ?: return
        val expired = w.resetPassed(now)
        val tint = if (stale || expired) paint.muted else quotaColor(n)
        Column(
            modifier.clip(RoundedCornerShape(11.dp)).background(paint.soft).padding(9.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Label("$caption · ${w.interval()}", 12, paint.sub, modifier = Modifier.weight(1f))
                Label("$n%", 13, tint, true)
            }
            Track(n / 100f, tint, Modifier.fillMaxWidth(), 4)
            val reset = clock(w.int("resetsAt"), "MM/dd HH:mm")
            if (reset.isNotEmpty())
                BoxWithConstraints(Modifier.fillMaxWidth()) {
                    val wait = remainingTime(w.int("resetsAt"), now)
                    val prefix =
                        when {
                            expired -> "重置时间已过"
                            stale -> "重置"
                            wait == "即将刷新" -> wait
                            else -> "${wait}后重置"
                        }
                    val long = "$prefix  $reset"
                    val style =
                        LocalTextStyle.current.copy(fontSize = 11.sp, lineHeight = (11 * 1.39).sp)
                    val measured = rememberTextMeasurer().measure(long, style, softWrap = false)
                    val short = if (expired) "已过  $reset" else reset
                    Label(
                        if (measured.size.width <= constraints.maxWidth * .94f) long else short,
                        11,
                        paint.sub,
                        lines = 1,
                    )
                }
        }
    }
    if (windows.isNotEmpty())
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            if (maxWidth < 287.dp || LocalDensity.current.fontScale > 1.17f || windows.size == 1) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    windows.forEach { window(it, Modifier.fillMaxWidth()) }
                }
            } else
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    windows.forEach { window(it, Modifier.weight(1f)) }
                }
        }
    if (row.flag("spendLimited")) Label("已达到消费限制", 12, paint.orange)
}

@Composable
private fun QuotaAccount(row: Obj, name: String, current: Boolean) {
    val tier = row.tier()
    val status = row.str("status")
    val old = status == "stale"
    Column(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(paint.card)
            .then(
                if (current) Modifier.border(1.dp, paint.blue.copy(.4f), RoundedCornerShape(18.dp))
                else Modifier
            )
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Label(name, 16, bold = true, lines = 1, modifier = Modifier.weight(1f, fill = false))
            if (tier.isNotBlank()) {
                val tint =
                    when (tier) {
                        "Free" -> paint.sub
                        "Pro",
                        "Pro Max",
                        "Pro Lite" -> paint.blue
                        "Team",
                        "Business" -> paint.orange
                        else -> paint.accent
                    }
                Label(
                    tier.uppercase(Locale.ROOT),
                    11,
                    tint,
                    true,
                    modifier =
                        Modifier.clip(RoundedCornerShape(5.dp))
                            .background(tint.copy(.11f))
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    lines = 1,
                )
            }
        }
        Windows(row, stale = old)
        row["additional"].rows().forEach { Windows(it, "额度 ${it.int("number") ?: ""}", old) }
        if (row.int("resets") != null) Label("可用重置次数  ${row.int("resets")}", 13, paint.accent)
        if (row.flag("partial")) Label("部分额度未能读取", 12, paint.orange)
        if (row.str("ordinaryAllowed") == "false") Label("当前账号常规用量受限", 12, paint.orange)
        val updated = clock(row.int("updated"), "MM-dd HH:mm")
        if (row["primary"].obj().isEmpty() && row["secondary"].obj().isEmpty()) {
            Label(
                when (status) {
                    "failed" -> "读取失败"
                    "unavailable" -> "暂无缓存"
                    else -> "暂无周期配额数据"
                },
                13,
                if (status in listOf("failed", "unavailable")) paint.orange else paint.sub,
            )
        }
        if (old || (!current && updated.isNotEmpty()))
            Label(
                (if (old) "缓存已过期" else "缓存") + "  " + updated,
                11,
                if (old) paint.orange else paint.sub,
            )
    }
}

// Account grouping follows Multigravity's AccountQuotaSheet. The gateway supplies
// masked labels and reported limits only. Missing values remain absent.
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuotaSheet(s: Session, close: () -> Unit) {
    val prefs = s.prefs
    val allow = s.access.allows("cockpitQuotas")
    val history = s.access.allows("usageHistory")
    var tab by remember { mutableStateOf("实时配额") }
    var backups by remember { mutableStateOf(Empty) }
    var report by remember { mutableStateOf(Empty) }
    var attempt by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    val hide = prefs.bool("hideAccount")
    val showingHistory = tab == "Token 历史"
    val chartKey = s.key("usageChart")
    val usage = remember(report) { UsageState(UsageSeries(report), prefs.text(chartKey)) }
    LaunchedEffect(attempt, tab) {
        loading = true
        error = ""
        try {
            if (tab == "Token 历史") {
                if (report.isEmpty() || attempt > 0) report = s.library("usage").obj()
            } else {
                s.updateLibrary(true)
                if (allow) backups = s.library("cockpit").obj()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice()
        } finally {
            loading = false
        }
    }
    Sheet(
        "账户与配额",
        close,
        leading = {
            if (showingHistory) {
                if (usage.data.shareable)
                    RoundButton(RI.PhotoLibrary, "预览 Token 海报", paint.blue, 39) {
                        usage.export = "海报"
                    }
            } else if (allow)
                RoundButton(
                    if (hide) RI.VisibilityOff else RI.Visibility,
                    if (hide) "显示脱敏账号" else "隐藏账号",
                    paint.blue,
                    39,
                ) {
                    prefs.set("hideAccount", !hide)
                }
        },
        trailing = {
            if (showingHistory && usage.data.shareable) {
                RoundButton(RI.IosShare, "预览 Token 报告", paint.blue, 39) { usage.export = "报告" }
            } else RoundButton(RI.Refresh, "刷新", paint.blue, 39, enabled = !loading) { attempt++ }
        },
    ) {
        if (history)
            Segment(
                listOf("实时配额", "Token 历史"),
                tab,
                Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            ) {
                tab = it
            }
        if (showingHistory && usage.export.isNotBlank()) ExportSheet(usage) { usage.export = "" }
        PullToRefreshBox(loading, { attempt++ }, Modifier.fillMaxSize()) {
            key(tab) {
                ScrollBody {
                    if (error.isNotEmpty()) Foot(error)
                    if (tab == "Token 历史") {
                        if (report.isNotEmpty())
                            key(usage) { Usage(usage) { prefs.set(chartKey, it.name) } }
                        else if (!loading && error.isBlank()) EmptyView("暂无用量记录")
                        return@ScrollBody
                    }
                    Row(
                        Modifier.fillMaxWidth().padding(end = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Heading("当前使用账号")
                        Spacer(Modifier.weight(1f))
                        if (s.limits.isNotEmpty()) Pill("● 使用中", color = paint.blue)
                    }
                    if (s.limits.isNotEmpty()) {
                        val name =
                            if (hide) "Codex"
                            else "Codex · " + backups.str("currentLabel").ifBlank { s.host }
                        QuotaAccount(s.limits, name, true)
                    } else if (s.quotaProblem == null) Busy()
                    s.quotaProblem?.let { Foot(it) }
                    val accounts = backups["backups"].rows()
                    Row(
                        Modifier.fillMaxWidth().padding(end = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Heading(
                            "备用账号" +
                                if (allow && backups.str("status") == "available")
                                    "（${accounts.size}）"
                                else ""
                        )
                        Spacer(Modifier.weight(1f))
                        Label("Cockpit Tools", 12, paint.sub)
                    }
                    when {
                        !allow -> Foot("在电脑的 Modex 网关为本设备开启「Cockpit Tools 备用账号配额」，即可查看脱敏标识和缓存配额。")
                        backups.str("status") == "available" -> {
                            accounts.forEach { a ->
                                val name =
                                    a.str("label").takeUnless { hide || it.isEmpty() } ?: "备用账号"
                                QuotaAccount(a, "$name · ${a.int("number") ?: ""}", false)
                            }
                            if (accounts.isEmpty()) Foot("暂未找到其他 Codex 账号。")
                            if (backups.flag("partial")) Foot("部分账号或配额未能读取。")
                            Foot("备用配额来自 Cockpit Tools 的本地缓存。请在电脑上管理账号和刷新配额。")
                        }
                        backups.str("status") == "missing" -> Foot("电脑上未找到 Cockpit Tools 自带的命令行工具。")
                        !loading -> Foot("无法连接 Cockpit Tools，请在电脑上打开它，再下拉刷新。")
                    }
                    if (!history) Foot("查看 Token 历史需在网关单独授权。")
                    if (s.limits.int("updated") != null)
                        Foot("当前配额更新于 " + clock(s.limits.int("updated"), "MM/dd HH:mm"))
                }
            }
        }
    }
}
