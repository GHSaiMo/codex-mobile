package page.modex.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.*
import java.text.NumberFormat
import java.util.Locale
import kotlin.math.ceil
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal fun compact(n: Long?): String {
    if (n == null) return "—"
    for ((divisor, unit) in listOf(1e12 to "T", 1e9 to "B", 1e6 to "M", 1e3 to "K")) {
        if (n >= divisor) return String.format(Locale.ROOT, "%.2f%s", n / divisor, unit)
    }
    return n.toString()
}

internal fun formatted(n: Long?) = n?.let { NumberFormat.getIntegerInstance().format(it) } ?: "—"

internal enum class QuotaSeverity {
    UNKNOWN,
    CRITICAL,
    WARNING,
    HEALTHY,
}

/** MGY / Modex iOS unified quota color thresholds: `<20%` red, `<50%` orange, `>=50%` green. */
internal fun quotaSeverity(remainingPercent: Int?): QuotaSeverity =
    when {
        remainingPercent == null -> QuotaSeverity.UNKNOWN
        remainingPercent < 20 -> QuotaSeverity.CRITICAL
        remainingPercent < 50 -> QuotaSeverity.WARNING
        else -> QuotaSeverity.HEALTHY
    }

@Composable
private fun quotaColor(amount: Int?): Color =
    when (quotaSeverity(amount)) {
        QuotaSeverity.UNKNOWN -> paint.muted
        QuotaSeverity.CRITICAL -> paint.red
        QuotaSeverity.WARNING -> paint.orange
        QuotaSeverity.HEALTHY -> paint.green
    }

enum class QuotaWindowPreference(val key: String, val icon: ImageVector) {
    AUTO("auto", RI.AutoAwesome),
    FIVE_HOUR("5h", RI.Schedule),
    WEEKLY("weekly", RI.CalendarToday);

    val title: String
        get() =
            when (this) {
                AUTO -> "自动最紧".loc
                FIVE_HOUR -> "5小时".loc
                WEEKLY -> "每周".loc
            }

    val shortLabel: String
        get() =
            when (this) {
                AUTO -> "顶栏：自动最紧".loc
                FIVE_HOUR -> "顶栏：5小时".loc
                WEEKLY -> "顶栏：每周".loc
            }

    companion object {
        fun fromKey(raw: String?): QuotaWindowPreference =
            entries.firstOrNull { it.key.equals(raw?.trim(), ignoreCase = true) } ?: AUTO
    }
}

data class QuotaPaceInfo(
    val expectedRemainingPercent: Double,
    val isOverPacing: Boolean,
)

internal data class ResetCreditItem(
    val index: Int,
    val expiresAtSec: Long?,
    val resetType: String?,
) {
    fun isExpiringSoon(nowSec: Long = System.currentTimeMillis() / 1000L): Boolean {
        val exp = expiresAtSec ?: return false
        val delta = exp - nowSec
        return delta in 1L..(7L * 86400L)
    }

    fun formattedExpireLabel(nowSec: Long = System.currentTimeMillis() / 1000L): String? {
        val exp = expiresAtSec ?: return null
        val delta = exp - nowSec
        if (delta <= 0L) return "即将过期".loc
        val days = ceil(delta / 86400.0).toInt()
        if (days <= 1) return "24小时内过期".loc
        if (days <= 7) return "%d天后过期".loc(days)
        val dateText = clock(exp, "MM/dd")
        return if (dateText.isNotEmpty()) "%s 过期".loc(dateText) else null
    }

    val resolvedTitle: String
        get() =
            when (resetType) {
                "codexRateLimits" -> "Codex 额度重置券".loc
                else -> "额度重置券".loc
            }
}

internal data class NativeSessionEntry(
    val number: Int,
    val label: String?,
    val workspace: String?,
    val kind: String?,
    val current: Boolean,
    val switchHandle: String?,
) {
    val id: String
        get() = "native-$number-${label.orEmpty()}-${workspace.orEmpty()}"

    val displayKindLabel: String?
        get() =
            when (kind) {
                "personal" -> "个人".loc
                "workspace" -> "工作区".loc
                else -> null
            }
}

internal data class ResolvedCockpitBackup(
    val row: Obj,
    val number: Int,
    val label: String?,
    val status: String,
    val effectiveHandle: String?,
    val isNativeSilent: Boolean,
)

internal data class DeduplicatedAccounts(
    val standaloneNative: List<NativeSessionEntry>,
    val cockpitBackups: List<ResolvedCockpitBackup>,
)

private fun normalizeAccountLabel(raw: String?): String? =
    raw?.trim()?.lowercase(Locale.ROOT)?.takeIf { it.isNotEmpty() }

internal fun parseNativeSessions(report: Obj): List<NativeSessionEntry> =
    report["sessions"].rows().mapIndexed { idx, row ->
        NativeSessionEntry(
            number = row.int("number")?.toInt() ?: (idx + 1),
            label = row.str("label").ifBlank { null },
            workspace = row.str("workspace").ifBlank { null },
            kind = row.str("kind").ifBlank { null },
            current = row.flag("current"),
            switchHandle = row.str("switchHandle").ifBlank { null },
        )
    }

/**
 * Merges uniquely-labeled native silent sessions onto matching Cockpit backup cards while keeping
 * multi-workspace sessions sharing one email individually selectable (1:1 parity w/ iOS QuotaSheet).
 */
internal fun deduplicateQuotaAccounts(
    nativeSessions: List<NativeSessionEntry>,
    cockpitReport: Obj,
    showBackups: Boolean,
): DeduplicatedAccounts {
    val nonCurrentNative = nativeSessions.filterNot { it.current }
    val currentCockpitNorm = normalizeAccountLabel(cockpitReport.str("currentLabel"))
    val rawCockpit =
        if (showBackups && cockpitReport.str("status") == "available") {
            cockpitReport["backups"].rows()
        } else {
            emptyList()
        }

    val nativeLabelCounts = HashMap<String, Int>()
    for (sess in nonCurrentNative) {
        normalizeAccountLabel(sess.label)?.let { norm ->
            nativeLabelCounts[norm] = (nativeLabelCounts[norm] ?: 0) + 1
        }
    }

    val mergedNativeIds = HashSet<String>()
    val resolvedCockpit = ArrayList<ResolvedCockpitBackup>(rawCockpit.size)
    for ((idx, backup) in rawCockpit.withIndex()) {
        val backupLabel = backup.str("label").ifBlank { null }
        val norm = normalizeAccountLabel(backupLabel)
        if (norm != null && currentCockpitNorm != null && norm == currentCockpitNorm) {
            continue
        }
        val num = backup.int("number")?.toInt() ?: (idx + 1)
        val status = backup.str("status").ifBlank { "available" }
        val cockpitHandle = backup.str("switchHandle").ifBlank { null }
        val matchedNative =
            if (norm != null && nativeLabelCounts[norm] == 1) {
                nonCurrentNative.firstOrNull { normalizeAccountLabel(it.label) == norm }
            } else null

        if (matchedNative != null) {
            mergedNativeIds.add(matchedNative.id)
            if (!matchedNative.switchHandle.isNullOrBlank()) {
                resolvedCockpit.add(
                    ResolvedCockpitBackup(
                        row = backup,
                        number = num,
                        label = backupLabel,
                        status = status,
                        effectiveHandle = matchedNative.switchHandle,
                        isNativeSilent = true,
                    )
                )
            } else {
                resolvedCockpit.add(
                    ResolvedCockpitBackup(
                        row = backup,
                        number = num,
                        label = backupLabel,
                        status = status,
                        effectiveHandle = cockpitHandle,
                        isNativeSilent = false,
                    )
                )
            }
        } else {
            resolvedCockpit.add(
                ResolvedCockpitBackup(
                    row = backup,
                    number = num,
                    label = backupLabel,
                    status = status,
                    effectiveHandle = cockpitHandle,
                    isNativeSilent = false,
                )
            )
        }
    }
    val standalone = nonCurrentNative.filterNot { it.id in mergedNativeIds }
    return DeduplicatedAccounts(standaloneNative = standalone, cockpitBackups = resolvedCockpit)
}

internal fun parseResetCredits(row: Obj): List<ResetCreditItem> =
    row["resetCredits"].rows().mapIndexed { idx, item ->
        val rawExp = item.int("expiresAt")?.takeIf { it > 0L }
        val expSec = rawExp?.let { if (it > 10_000_000_000L) it / 1000L else it }
        ResetCreditItem(
            index = item.int("index")?.toInt() ?: idx,
            expiresAtSec = expSec,
            resetType = item.str("resetType").ifBlank { null },
        )
    }

internal fun earliestResetCredit(row: Obj): ResetCreditItem? {
    val credits = parseResetCredits(row)
    if (credits.isEmpty()) return null
    return credits.minWithOrNull(
        compareBy<ResetCreditItem> { it.expiresAtSec ?: Long.MAX_VALUE }.thenBy { it.index }
    )
}

internal fun hasQuotaToSpare(row: Obj): Boolean {
    val windows = listOf("primary", "secondary").map { row[it].obj() }.filter { it.remaining() != null }
    if (windows.isEmpty()) return false
    return windows.all { (it.remaining() ?: 0) >= 20 }
}

private fun Obj.tier(): String =
    when (val plan = str("plan")) {
        "prolite" -> "Pro Lite"
        "promax" -> "Pro Max"
        "hc_consumption" -> "HC"
        else -> plan.replace("_", " ").replaceFirstChar { it.uppercase() }
    }

internal fun Obj.remaining(): Int? =
    int("usedPercent")?.takeIf { it in 0L..100L }?.let { 100 - it.toInt() }

internal fun Obj.resetPassed(now: Long): Boolean = int("resetsAt")?.let { it in 1..now } == true

internal fun Obj.quotaPace(nowSec: Long): QuotaPaceInfo? {
    val mins = int("windowDurationMins") ?: return null
    if (mins < 60L) return null
    val resetsAt = int("resetsAt")?.takeIf { it > 0L } ?: return null
    val rem = remaining() ?: return null
    val totalSecs = mins * 60.0
    val remainingSecs = (resetsAt - nowSec).toDouble()
    if (remainingSecs <= 0.0 || remainingSecs > totalSecs) return null
    val expectedRemaining = ((remainingSecs / totalSecs) * 100.0).coerceIn(0.0, 100.0)
    return QuotaPaceInfo(
        expectedRemainingPercent = expectedRemaining,
        isOverPacing = rem.toDouble() + 5.0 < expectedRemaining,
    )
}

internal fun Obj.selectQuotaWindow(preferenceKey: String): Obj? {
    val primary = this["primary"].obj().takeIf { it.remaining() != null }
    val secondary = this["secondary"].obj().takeIf { it.remaining() != null }
    val available = listOfNotNull(primary, secondary)
    if (available.isEmpty()) return null
    return when (QuotaWindowPreference.fromKey(preferenceKey)) {
        QuotaWindowPreference.AUTO ->
            available.minWithOrNull(
                compareBy<Obj> { it.remaining() ?: Int.MAX_VALUE }
                    .thenBy { it.int("windowDurationMins") ?: Long.MAX_VALUE }
            )
        QuotaWindowPreference.FIVE_HOUR ->
            available.firstOrNull {
                val mins = it.int("windowDurationMins") ?: 0L
                mins in 1L until 1440L
            } ?: primary ?: secondary
        QuotaWindowPreference.WEEKLY ->
            available.firstOrNull { (it.int("windowDurationMins") ?: 0L) >= 1440L }
                ?: secondary
                ?: primary
    }
}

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
    val t = int("windowDurationMins") ?: 0L
    return when {
        t <= 0L -> "当前周期".loc
        t % 1440L == 0L -> "%d天".loc(t / 1440L)
        t % 60L == 0L -> "%d小时".loc(t / 60L)
        else -> "%d分钟".loc(t)
    }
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

/**
 * MGY / Modex iOS aligned 6.dp capsule progress bar with Canvas vertical linear pace needle.
 * Orange needle when consuming faster than uniform pace (`remaining + 5 < expectedRemaining`),
 * crisp white needle otherwise.
 */
@Composable
fun QuotaProgressBar(
    remainingPercent: Int,
    color: Color,
    pace: QuotaPaceInfo?,
    modifier: Modifier = Modifier,
    height: Dp = 6.dp,
) {
    val fraction = (remainingPercent / 100f).coerceIn(0f, 1f)
    val hasNeedle = pace != null
    val needleHeight = height + 3.dp
    val trackBg = paint.muted.copy(alpha = 0.22f)
    val overPaceColor = paint.orange
    val normalPaceColor = Color.White.copy(alpha = 0.94f)

    Box(
        modifier = modifier.height(if (hasNeedle) needleHeight else height),
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(
            Modifier.fillMaxWidth().height(height).clip(CircleShape).background(trackBg)
        ) {
            Box(
                Modifier.fillMaxHeight()
                    .fillMaxWidth(fraction)
                    .clip(CircleShape)
                    .background(color)
            )
        }
        if (pace != null) {
            val expectedFrac = (pace.expectedRemainingPercent / 100.0).toFloat().coerceIn(0f, 1f)
            val needleColor = if (pace.isOverPacing) overPaceColor else normalPaceColor
            Canvas(Modifier.fillMaxWidth().height(needleHeight)) {
                val needleW = 1.5.dp.toPx()
                val radius = 0.75.dp.toPx()
                val x = (size.width * expectedFrac - needleW / 2f)
                    .coerceIn(0f, (size.width - needleW).coerceAtLeast(0f))
                drawRoundRect(
                    color = Color.Black.copy(alpha = 0.30f),
                    topLeft = Offset(x + 0.5.dp.toPx(), 0.5.dp.toPx()),
                    size = Size(needleW, size.height),
                    cornerRadius = CornerRadius(radius, radius),
                )
                drawRoundRect(
                    color = needleColor,
                    topLeft = Offset(x, 0f),
                    size = Size(needleW, size.height),
                    cornerRadius = CornerRadius(radius, radius),
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun QuotaStrip(s: Session, open: () -> Unit) {
    val data = s.limits
    val prefs = s.prefs
    val now = quotaClock()
    val online = s.snapshot.connected && s.mobile.issue == null && !s.access.changed
    val selectedWindow = if (online) data.selectQuotaWindow(prefs.quotaWindow) else null
    val amount = selectedWindow?.remaining()
    val expired = selectedWindow?.resetPassed(now) == true
    val spendLimited = data.flag("spendLimited") || data.str("ordinaryAllowed") == "false"
    val pace =
        if (selectedWindow != null && prefs.paceCursor && !expired && !spendLimited) {
            selectedWindow.quotaPace(now)
        } else null
    val boltColor =
        when {
            !online || spendLimited -> paint.orange
            expired -> paint.muted
            amount != null -> quotaColor(amount)
            else -> paint.green
        }
    val statusDotColor = if (online && s.quotaProblem == null) paint.green else paint.orange
    var stripMenuOpen by remember { mutableStateOf(false) }

    Box {
        Row(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(13.dp))
                .background(paint.card)
                .border(0.65.dp, paint.line.copy(alpha = 0.75f), RoundedCornerShape(13.dp))
                .combinedClickable(
                    onClick = open,
                    onLongClick = { stripMenuOpen = true },
                )
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Glyph(RI.Bolt, boltColor, 16)
            if (selectedWindow != null && amount != null) {
                val tier = data.tier().ifBlank { "Codex" }
                Label("$tier · ${selectedWindow.interval()}", 12, paint.ink, bold = true, lines = 1)
                when {
                    spendLimited -> {
                        Spacer(Modifier.weight(1f))
                        Label("用量受限".loc, 12, paint.orange, bold = true, lines = 1)
                    }
                    expired -> {
                        Spacer(Modifier.weight(1f))
                        Label("待更新".loc, 12, paint.sub, lines = 1)
                    }
                    else -> {
                        val barColor = quotaColor(amount)
                        QuotaProgressBar(
                            remainingPercent = amount,
                            color = barColor,
                            pace = pace,
                            modifier = Modifier.weight(1f),
                            height = 6.dp,
                        )
                        Label("$amount%", 12, barColor, bold = true, mono = true, lines = 1)
                        if (LocalDensity.current.fontScale <= 1.25f) {
                            val wait = remainingTime(selectedWindow.int("resetsAt"), now)
                            if (wait.isNotEmpty()) {
                                Label(wait, 11, paint.sub, lines = 1)
                            }
                        }
                    }
                }
            } else {
                Label(s.host, 12, paint.ink, bold = true, lines = 1)
                Spacer(Modifier.weight(1f))
                val stateHint =
                    when {
                        s.access.changed -> "授权已暂停".loc
                        online -> "已连接共享服务".loc
                        s.mobile.issue != null -> "网关离线".loc
                        else -> "等待共享桌面".loc
                    }
                Label(stateHint, 12, paint.sub, lines = 1)
            }
            Box(
                Modifier.size(13.dp)
                    .clip(CircleShape)
                    .background(statusDotColor.copy(alpha = 0.18f)),
                contentAlignment = Alignment.Center,
            ) {
                Box(Modifier.size(7.dp).clip(CircleShape).background(statusDotColor))
            }
        }

        DropdownMenu(
            expanded = stripMenuOpen,
            onDismissRequest = { stripMenuOpen = false },
            containerColor = paint.card,
        ) {
            MenuEntry(
                "首页大标题显示主机名".loc,
                if (prefs.hostTitle) RI.CheckBox else RI.CheckBoxOutlineBlank,
            ) {
                prefs.hostTitle = !prefs.hostTitle
                stripMenuOpen = false
            }
            MenuEntry(
                "配额条匀速刻度针".loc,
                if (prefs.paceCursor) RI.CheckBox else RI.CheckBoxOutlineBlank,
            ) {
                prefs.paceCursor = !prefs.paceCursor
                stripMenuOpen = false
            }
        }
    }
}

internal fun remainingTime(epoch: Long?, now: Long): String {
    if (epoch == null || epoch <= 0) return ""
    if (epoch <= now) return "待更新".loc
    val minutes = (epoch - now) / 60
    return when {
        minutes <= 0 -> "即将刷新".loc
        minutes >= 1440 -> "%d天%d小时".loc(minutes / 1440, minutes % 1440 / 60)
        minutes >= 60 -> "%d小时%d分钟".loc(minutes / 60, minutes % 60)
        else -> "%d 分钟".loc(minutes)
    }
}

@Composable
private fun Windows(
    row: Obj,
    caption: String = "Codex",
    stale: Boolean = false,
    showPace: Boolean = true,
) {
    val windows =
        listOf("primary", "secondary").map { row[it].obj() }.filter { it.remaining() != null }
    val now = quotaClock()

    @Composable
    fun window(w: Obj, modifier: Modifier) {
        val n = w.remaining() ?: return
        val expired = w.resetPassed(now)
        val tint = if (stale || expired) paint.muted else quotaColor(n)
        val pace = if (stale || expired || !showPace) null else w.quotaPace(now)
        Column(
            modifier
                .clip(RoundedCornerShape(11.dp))
                .background(paint.soft)
                .border(0.5.dp, paint.line.copy(alpha = 0.6f), RoundedCornerShape(11.dp))
                .padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Label("$caption · ${w.interval()}", 12, paint.sub, modifier = Modifier.weight(1f))
                Label("$n%", 13, tint, bold = true, mono = true)
            }
            QuotaProgressBar(
                remainingPercent = n,
                color = tint,
                pace = pace,
                modifier = Modifier.fillMaxWidth(),
                height = 6.dp,
            )
            val reset = clock(w.int("resetsAt"), "MM/dd HH:mm")
            if (reset.isNotEmpty()) {
                BoxWithConstraints(Modifier.fillMaxWidth()) {
                    val wait = remainingTime(w.int("resetsAt"), now)
                    val prefix =
                        when {
                            expired -> "重置时间已过".loc
                            stale -> "重置".loc
                            wait == "即将刷新".loc -> wait
                            else -> "%s后重置".loc(wait)
                        }
                    val longText = "$prefix  $reset"
                    val style =
                        LocalTextStyle.current.copy(fontSize = 11.sp, lineHeight = (11 * 1.39).sp)
                    val measured = rememberTextMeasurer().measure(longText, style, softWrap = false)
                    val shortText = if (expired) "${"已过".loc}  $reset" else reset
                    Label(
                        if (measured.size.width <= constraints.maxWidth * 0.94f) longText
                        else shortText,
                        11,
                        paint.sub,
                        lines = 1,
                    )
                }
            }
        }
    }

    if (windows.isNotEmpty()) {
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            if (maxWidth < 287.dp || LocalDensity.current.fontScale > 1.17f || windows.size == 1) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    windows.forEach { window(it, Modifier.fillMaxWidth()) }
                }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    windows.forEach { window(it, Modifier.weight(1f)) }
                }
            }
        }
    }
    if (row.flag("spendLimited")) Label("已达到费用上限".loc, 12, paint.orange)
}

@Composable
private fun SwitchPillButton(
    isSwitching: Boolean,
    disabled: Boolean,
    tint: Color,
    onClick: () -> Unit,
) {
    Box(
        modifier =
            Modifier.clip(CircleShape)
                .background(tint.copy(alpha = if (isSwitching) 0.75f else if (disabled) 0.36f else 1f))
                .clickable(enabled = !disabled && !isSwitching, onClick = onClick)
                .padding(horizontal = 11.dp, vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (isSwitching) {
            CircularProgressIndicator(Modifier.size(14.dp), color = Color.White, strokeWidth = 1.8.dp)
        } else {
            Label("切换".loc, 11, Color.White, bold = true, lines = 1)
        }
    }
}

@Composable
private fun QuotaAccount(
    row: Obj,
    name: String,
    current: Boolean,
    showPace: Boolean,
    canRedeemReset: Boolean = false,
    claimingReset: Boolean = false,
    onTapRedeemReset: (() -> Unit)? = null,
    isNativeSilentSwitch: Boolean = false,
    canSwitch: Boolean = false,
    isSwitching: Boolean = false,
    switchDisabled: Boolean = false,
    onTapSwitch: (() -> Unit)? = null,
) {
    val tier = row.tier()
    val status = row.str("status")
    val old = status == "stale"
    val now = quotaClock()

    Column(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(paint.card)
            .border(
                width = if (current) 1.dp else 0.6.dp,
                color = if (current) paint.blue.copy(alpha = 0.43f) else paint.line.copy(alpha = 0.65f),
                shape = RoundedCornerShape(16.dp),
            )
            .padding(13.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Label(name, 15, paint.ink, bold = true, lines = 1, modifier = Modifier.weight(1f, fill = false))
            if (tier.isNotBlank()) {
                val tint =
                    when (tier) {
                        "Free" -> paint.sub
                        "Pro",
                        "Pro Max",
                        "Pro Lite" -> paint.blue
                        "Team",
                        "Business",
                        "Enterprise" -> paint.orange
                        else -> paint.accent
                    }
                Label(
                    tier.uppercase(Locale.ROOT),
                    10,
                    tint,
                    bold = true,
                    modifier =
                        Modifier.clip(RoundedCornerShape(5.dp))
                            .background(tint.copy(alpha = 0.12f))
                            .border(0.5.dp, tint.copy(alpha = 0.30f), RoundedCornerShape(5.dp))
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    lines = 1,
                )
            }
            if (!current && isNativeSilentSwitch && canSwitch) {
                Label(
                    "静默".loc,
                    10,
                    paint.teal,
                    bold = true,
                    lines = 1,
                    modifier =
                        Modifier.clip(CircleShape)
                            .background(paint.teal.copy(alpha = 0.13f))
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            Spacer(Modifier.weight(0.1f))
            if (!current && canSwitch && onTapSwitch != null) {
                SwitchPillButton(
                    isSwitching = isSwitching,
                    disabled = switchDisabled,
                    tint = if (isNativeSilentSwitch) paint.teal else paint.blue,
                    onClick = onTapSwitch,
                )
            }
        }

        if (row.str("ordinaryAllowed") == "false") {
            Label("当前无法使用套餐内额度".loc, 12, paint.orange)
        }

        Windows(row, stale = old, showPace = showPace)
        row["additional"].rows().forEach {
            Windows(it, "额外配额 %s".loc(it.int("number")?.toString().orEmpty()), old, showPace)
        }
        if (row.flag("partial")) Label("部分额度未能读取".loc, 12, paint.orange)

        val resetsCount = row.int("resets")?.toInt() ?: 0
        if (resetsCount > 0) {
            val earliest = earliestResetCredit(row)
            val expiringSoon = earliest?.isExpiringSoon(now) == true
            val accent = if (expiringSoon) paint.orange else paint.teal
            val expireLabel = earliest?.formattedExpireLabel(now)
            if (current && canRedeemReset && onTapRedeemReset != null) {
                Row(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(paint.group)
                        .border(0.8.dp, accent.copy(alpha = 0.34f), RoundedCornerShape(12.dp))
                        .padding(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box(
                        Modifier.size(34.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .background(accent.copy(alpha = 0.15f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Glyph(RI.RestartAlt, accent, 18)
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Label(
                                earliest?.resolvedTitle ?: "额度重置券".loc,
                                13,
                                paint.ink,
                                bold = true,
                                lines = 1,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                            Label(
                                "×$resetsCount",
                                11,
                                accent,
                                bold = true,
                                modifier =
                                    Modifier.clip(CircleShape)
                                        .background(accent.copy(alpha = 0.14f))
                                        .padding(horizontal = 6.dp, vertical = 1.dp),
                            )
                        }
                        Label(
                            expireLabel?.let { "优先消耗最早过期 · %s".loc(it) }
                                ?: "静默核销，立即重置限额窗口".loc,
                            11,
                            if (expiringSoon) accent else paint.sub,
                            lines = 1,
                        )
                    }
                    Box(
                        Modifier.clip(CircleShape)
                            .background(accent.copy(alpha = if (claimingReset) 0.65f else 1f))
                            .clickable(enabled = !claimingReset, onClick = onTapRedeemReset)
                            .padding(horizontal = 11.dp, vertical = 6.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Label(
                            if (claimingReset) "重置中".loc else "使用重置".loc,
                            12,
                            Color.White,
                            bold = true,
                            lines = 1,
                        )
                    }
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Glyph(RI.RestartAlt, accent, 14)
                        Label("可用重置次数 %d".loc(resetsCount), 12, accent, bold = true)
                        if (expireLabel != null) {
                            Label("· $expireLabel", 11, if (expiringSoon) accent else paint.sub)
                        }
                    }
                    if (current && !canRedeemReset) {
                        Label(
                            "在电脑端 Modex 网关开启「领取重置额度」授权后可一键静默核销。".loc,
                            11,
                            paint.sub,
                        )
                    }
                }
            }
        }

        val updated = clock(row.int("updated"), "MM-dd HH:mm")
        if (row["primary"].obj().isEmpty() && row["secondary"].obj().isEmpty()) {
            Label(
                when (status) {
                    "failed" -> "读取失败".loc
                    "unavailable" -> "暂无缓存".loc
                    else -> "暂无周期配额数据".loc
                },
                13,
                if (status in listOf("failed", "unavailable")) paint.orange else paint.sub,
            )
        }
        if (old || (!current && updated.isNotEmpty())) {
            val prefix = if (old) "缓存已过期".loc else "缓存".loc
            Label("$prefix  $updated", 11, if (old) paint.orange else paint.sub)
        }
    }
}

private data class PendingAccountSwitch(
    val id: String,
    val displayName: String,
    val workspace: String?,
    val switchHandle: String,
    val isNativeSilent: Boolean,
)

private data class QuotaStatusBanner(
    val message: String,
    val positive: Boolean,
)

internal fun resetCreditOutcomeMessage(outcome: String?): Pair<String, Boolean> =
    when (outcome) {
        "reset" -> "已成功核销 1 张重置券，当前限额已刷新。".loc to true
        "nothingToReset" -> "当前额度已满，无需重置（未消耗重置券）。".loc to false
        "alreadyRedeemed" -> "该重置请求已核销，配额已同步最新状态。".loc to false
        "noCredit" -> "当前没有可用的额度重置券。".loc to false
        else -> "已提交重置券核销，当前配额已更新。".loc to true
    }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuotaSheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val prefs = s.prefs
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current

    val permitted = s.snapshot.connected && s.access.full
    val allowBackups = permitted && s.access.allows("cockpitQuotas")
    val allowHistory = permitted && s.access.allows("usageHistory")
    val canSwitchAccount = permitted && s.access.allows("accountSwitch")
    val canRedeemReset = permitted && s.access.allows("resetCredit")
    val canReadSessions = permitted && (canSwitchAccount || allowBackups)

    var tab by remember { mutableStateOf("实时配额") }
    var backups by remember { mutableStateOf(Empty) }
    var sessionsReport by remember { mutableStateOf(Empty) }
    var report by remember { mutableStateOf(Empty) }
    var attempt by remember { mutableIntStateOf(0) }
    var refreshTriggerToken by remember { mutableIntStateOf(0) }
    val pullRefreshState = rememberPullToRefreshState()
    var loading by remember { mutableStateOf(false) }
    var liveRefreshingCockpit by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }

    var pendingSwitch by remember { mutableStateOf<PendingAccountSwitch?>(null) }
    var switchingHandle by remember { mutableStateOf<String?>(null) }
    var actionError by remember { mutableStateOf<Pair<String, String>?>(null) }

    var showResetConfirm by remember { mutableStateOf(false) }
    var claimingReset by remember { mutableStateOf(false) }
    var resetClaimError by remember { mutableStateOf<String?>(null) }
    var statusBanner by remember { mutableStateOf<QuotaStatusBanner?>(null) }
    var guideExpanded by remember { mutableStateOf(false) }
    var windowMenuOpen by remember { mutableStateOf(false) }

    val hide = prefs.bool("hideAccount")
    val showPace = prefs.paceCursor
    val windowPref = QuotaWindowPreference.fromKey(prefs.quotaWindow)
    val showingHistory = allowHistory && tab == "Token 历史"
    val chartKey = s.key("usageChart")
    val usage = remember(report) { UsageState(UsageSeries(report), prefs.text(chartKey)) }

    val activeRunningCount = s.snapshot.chats.count { it.flag("active") }
    val hasActiveThreads = activeRunningCount > 0

    suspend fun loadQuotaData() {
        loading = true
        error = ""
        try {
            if (showingHistory) {
                if (report.isEmpty() || attempt > 0) {
                    report = s.library("usage").obj()
                }
            } else if (permitted) {
                coroutineScope {
                    val limitsJob = async {
                        runCatching {
                            s.limits = s.library("limits").obj()
                            s.quotaProblem = null
                        }.onFailure {
                            if (it is CancellationException) throw it
                            s.quotaProblem = it.notice().loc
                        }
                    }
                    val sessionsJob = async {
                        if (canReadSessions) {
                            sessionsReport =
                                try {
                                    s.library("sessions").obj()
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (_: Exception) {
                                    fields("supported" to false, "sessions" to emptyList<Obj>())
                                }
                        }
                    }
                    val cockpitJob = async {
                        if (allowBackups) {
                            backups =
                                try {
                                    s.library("cockpit").obj()
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    error = e.notice().loc
                                    Empty
                                }
                        }
                    }
                    limitsJob.await()
                    sessionsJob.await()
                    cockpitJob.await()
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice().loc
        } finally {
            loading = false
        }
    }

    LaunchedEffect(attempt, tab, allowBackups, canReadSessions) { loadQuotaData() }

    fun performLiveCockpitRefresh() {
        if (!allowBackups || liveRefreshingCockpit || switchingHandle != null) return
        liveRefreshingCockpit = true
        scope.launch {
            try {
                val res =
                    s.library(
                            kind = "cockpit",
                            extra = mapOf("refresh" to "1"),
                            timeoutSec = 35L,
                        )
                        .obj()
                backups = res
                val wait = res.int("refreshAfter")?.toInt() ?: 0
                statusBanner =
                    if (wait > 0) {
                        QuotaStatusBanner(
                            "实时刷新冷却中，请 %d 秒后再试（已显示最近缓存）。".loc(wait),
                            positive = false,
                        )
                    } else {
                        QuotaStatusBanner(
                            "已从 Cockpit Tools 实时刷新备用账号配额。".loc,
                            positive = true,
                        )
                    }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                actionError =
                    "实时刷新失败".loc to
                        "无法实时刷新 Cockpit Tools 配额，请确认电脑端 Cockpit Tools 正在运行。".loc
            } finally {
                liveRefreshingCockpit = false
            }
        }
    }

    fun performConsumeResetCredit() {
        if (claimingReset || !canRedeemReset) return
        claimingReset = true
        resetClaimError = null
        scope.launch {
            try {
                val receipt = s.postDirect(action("consumeResetCredit"))
                val (msg, positive) = resetCreditOutcomeMessage(receipt.outcome)
                showResetConfirm = false
                statusBanner = QuotaStatusBanner(msg, positive = positive)
                runCatching {
                    s.limits = s.library("limits").obj()
                    s.quotaProblem = null
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                resetClaimError = e.notice().loc
            } finally {
                claimingReset = false
            }
        }
    }

    fun performSwitch(target: PendingAccountSwitch) {
        if (switchingHandle != null || !canSwitchAccount) return
        switchingHandle = target.switchHandle
        if (prefs.bool("haptic", true)) {
            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        }
        scope.launch {
            try {
                val receipt =
                    s.postDirect(
                        change = action("switchAccount", "entry" to target.switchHandle),
                        timeoutSec = if (target.isNativeSilent) null else 45L,
                    )
                receipt.grantVersion?.let { gv -> s.applyGrantVersion(gv) }
                statusBanner =
                    QuotaStatusBanner(
                        if (target.isNativeSilent) {
                            "已静默切换至 %s，正在同步配额…".loc(target.displayName)
                        } else {
                            "已切换至 %s，正在同步配额…".loc(target.displayName)
                        },
                        positive = true,
                    )
                // Reload limits, sessions, and cockpit seamlessly under the new grantVersion
                loadQuotaData()
                // Reconcile host snapshot in-place without closing QuotaSheet!
                s.mobile.refresh(true)
                statusBanner =
                    QuotaStatusBanner(
                        if (target.isNativeSilent) {
                            "已静默切换至 %s，配额已同步。".loc(target.displayName)
                        } else {
                            "已切换至 %s，配额已同步。".loc(target.displayName)
                        },
                        positive = true,
                    )
            } catch (e: CancellationException) {
                throw e
            } catch (e: GatewayException) {
                if (e.fault == Fault.CHANGED) {
                    actionError =
                        "无法切换账号".loc to
                            if (target.isNativeSilent) {
                                "电脑端当前有对话正在运行，或该工作区需要在电脑端重新验证登录，已取消切号。".loc
                            } else {
                                "电脑端当前有对话正在运行，已取消切号以保护进行中的任务。".loc
                            }
                    s.mobile.refresh(true)
                } else {
                    actionError = "切换账号失败".loc to e.notice().loc
                }
            } catch (e: Exception) {
                actionError = "切换账号失败".loc to e.notice().loc
            } finally {
                switchingHandle = null
            }
        }
    }

    val nativeSessions = remember(sessionsReport) { parseNativeSessions(sessionsReport) }
    val currentNative = nativeSessions.firstOrNull { it.current }
    val deduplicated =
        remember(nativeSessions, backups, allowBackups) {
            deduplicateQuotaAccounts(nativeSessions, backups, allowBackups)
        }
    val hasSwitchableEntry =
        deduplicated.standaloneNative.any { !it.switchHandle.isNullOrBlank() } ||
            deduplicated.cockpitBackups.any { !it.effectiveHandle.isNullOrBlank() }
    val hasOtherAccounts =
        deduplicated.standaloneNative.isNotEmpty() || deduplicated.cockpitBackups.isNotEmpty()
    val hasAnyLabels =
        (allowBackups &&
            (backups.str("currentLabel").isNotBlank() ||
                backups["backups"].rows().any { it.str("label").isNotBlank() })) ||
            (canReadSessions && nativeSessions.any { !it.label.isNullOrBlank() })

    val resolvedCurrentName =
        if (!hide) {
            val cockpitCur = if (allowBackups) backups.str("currentLabel") else ""
            when {
                cockpitCur.isNotBlank() -> cockpitCur
                !currentNative?.label.isNullOrBlank() -> {
                    val ws = currentNative?.workspace
                    if (!ws.isNullOrBlank()) "${currentNative.label} · $ws"
                    else currentNative!!.label!!
                }
                else -> "Codex · ${s.host}"
            }
        } else {
            "Codex · ${s.host}"
        }

    Sheet(
        "账户与配额".loc,
        close,
        leading = {
            if (showingHistory) {
                if (usage.data.shareable) {
                    RoundButton(RI.PhotoLibrary, "预览 Token 海报".loc, paint.blue, 39) {
                        usage.export = "海报"
                    }
                }
            } else if (hasAnyLabels) {
                RoundButton(
                    if (hide) RI.VisibilityOff else RI.Visibility,
                    if (hide) "显示脱敏账号".loc else "隐藏账号".loc,
                    paint.accent,
                    39,
                ) {
                    prefs.set("hideAccount", !hide)
                }
            }
        },
        trailing = {
            if (showingHistory && usage.data.shareable) {
                RoundButton(RI.IosShare, "预览 Token 报告".loc, paint.blue, 39) { usage.export = "报告" }
            } else {
                RoundButton(
                    RI.Refresh,
                    "刷新".loc,
                    paint.accent,
                    39,
                    enabled = !loading && switchingHandle == null && !claimingReset,
                ) {
                    attempt++
                }
            }
        },
    ) {
        if (allowHistory) {
            val tabLabels = listOf("实时配额".loc, "Token 历史".loc)
            Segment(
                tabLabels,
                if (tab == "Token 历史") tabLabels[1] else tabLabels[0],
                Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            ) { picked ->
                tab = if (picked == tabLabels[1]) "Token 历史" else "实时配额"
            }
        }
        if (showingHistory && usage.export.isNotBlank()) {
            ExportSheet(usage, prefs) { usage.export = "" }
        }
        Box(Modifier.fillMaxSize()) {
            PullToRefreshBox(
                isRefreshing = loading,
                onRefresh = {
                    refreshTriggerToken++
                    attempt++
                },
                state = pullRefreshState,
                indicator = {
                    ModexPullToRefreshIndicator(
                        state = pullRefreshState,
                        isRefreshing = loading,
                        refreshTriggerToken = refreshTriggerToken,
                        modifier = Modifier.align(Alignment.TopCenter),
                        containerColor = paint.card,
                        color = paint.accent,
                    )
                },
                modifier = Modifier.fillMaxSize(),
            ) {
                key(tab) {
                    ScrollBody {
                        if (error.isNotEmpty()) Foot(error)
                        if (showingHistory) {
                            if (report.isNotEmpty()) {
                                key(usage) { Usage(usage) { prefs.set(chartKey, it.name) } }
                            } else if (!loading && error.isBlank()) {
                                EmptyView("暂无用量记录".loc)
                            }
                            return@ScrollBody
                        }

                        // Status banner
                        AnimatedVisibility(
                            visible = statusBanner != null,
                            enter = fadeIn(),
                            exit = fadeOut(),
                        ) {
                            statusBanner?.let { banner ->
                                val tint = if (banner.positive) paint.green else paint.orange
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(tint.copy(alpha = 0.12f))
                                        .border(0.8.dp, tint.copy(alpha = 0.34f), RoundedCornerShape(12.dp))
                                        .padding(horizontal = 12.dp, vertical = 9.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Glyph(
                                        if (banner.positive) RI.CheckCircle else RI.Info,
                                        tint,
                                        16,
                                    )
                                    Label(
                                        banner.message,
                                        12,
                                        tint,
                                        bold = true,
                                        modifier = Modifier.weight(1f),
                                    )
                                    Glyph(
                                        RI.Close,
                                        tint,
                                        15,
                                        "关闭".loc,
                                        Modifier.clickable { statusBanner = null },
                                    )
                                }
                            }
                        }

                        // Current Account Header + Window Selector + In-Use Pill
                        Row(
                            Modifier.fillMaxWidth().padding(end = 4.dp, top = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Label(
                                "当前使用账号".loc,
                                13,
                                paint.sub,
                                bold = true,
                                modifier = Modifier.padding(start = 6.dp),
                            )
                            Spacer(Modifier.weight(1f))
                            Box {
                                val selectorTint =
                                    if (windowPref == QuotaWindowPreference.AUTO) paint.blue
                                    else paint.accent
                                Row(
                                    Modifier.clip(CircleShape)
                                        .background(selectorTint.copy(alpha = 0.13f))
                                        .clickable { windowMenuOpen = true }
                                        .padding(horizontal = 8.dp, vertical = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    Glyph(windowPref.icon, selectorTint, 12)
                                    Label(windowPref.shortLabel, 11, selectorTint, bold = true, lines = 1)
                                    Glyph(RI.KeyboardArrowDown, selectorTint, 13)
                                }
                                DropdownMenu(
                                    expanded = windowMenuOpen,
                                    onDismissRequest = { windowMenuOpen = false },
                                    containerColor = paint.card,
                                ) {
                                    QuotaWindowPreference.entries.forEach { option ->
                                        MenuEntry(
                                            option.title,
                                            if (option == windowPref) RI.Check else option.icon,
                                        ) {
                                            prefs.quotaWindow = option.key
                                            windowMenuOpen = false
                                        }
                                    }
                                }
                            }
                            if (s.limits.isNotEmpty()) {
                                Pill("● ${"使用中".loc}", color = paint.blue)
                            }
                        }

                        if (s.limits.isNotEmpty()) {
                            QuotaAccount(
                                row = s.limits,
                                name = resolvedCurrentName,
                                current = true,
                                showPace = showPace,
                                canRedeemReset = canRedeemReset,
                                claimingReset = claimingReset,
                                onTapRedeemReset = {
                                    resetClaimError = null
                                    showResetConfirm = true
                                },
                            )
                        } else if (s.quotaProblem == null) {
                            Busy()
                        }
                        s.quotaProblem?.let { Foot(it) }

                        // Standalone Native Silent-Switch Sessions
                        if (deduplicated.standaloneNative.isNotEmpty()) {
                            Row(
                                Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Label(
                                    "已登录会话 (%d)".loc(deduplicated.standaloneNative.size),
                                    13,
                                    paint.sub,
                                    bold = true,
                                    modifier = Modifier.weight(1f),
                                )
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    Glyph(RI.SwapHoriz, paint.teal, 14)
                                    Label("静默切换".loc, 12, paint.teal, bold = true)
                                }
                            }
                            deduplicated.standaloneNative.forEach { sess ->
                                val displayName =
                                    if (!hide && !sess.label.isNullOrBlank()) sess.label
                                    else "已登录账号 %d".loc(sess.number)
                                val handle = sess.switchHandle
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(RoundedCornerShape(15.dp))
                                        .background(paint.card)
                                        .border(
                                            0.6.dp,
                                            paint.line.copy(alpha = 0.65f),
                                            RoundedCornerShape(15.dp),
                                        )
                                        .padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Box(
                                        Modifier.size(34.dp)
                                            .clip(RoundedCornerShape(9.dp))
                                            .background(paint.teal.copy(alpha = 0.14f)),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Glyph(
                                            if (sess.kind == "workspace") RI.Business else RI.Person,
                                            paint.teal,
                                            17,
                                        )
                                    }
                                    Column(
                                        Modifier.weight(1f),
                                        verticalArrangement = Arrangement.spacedBy(2.dp),
                                    ) {
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        ) {
                                            Label(
                                                displayName,
                                                14,
                                                paint.ink,
                                                bold = true,
                                                lines = 1,
                                                modifier = Modifier.weight(1f, fill = false),
                                            )
                                            sess.displayKindLabel?.let { kindTag ->
                                                Label(
                                                    kindTag,
                                                    10,
                                                    paint.teal,
                                                    bold = true,
                                                    modifier =
                                                        Modifier.clip(CircleShape)
                                                            .background(paint.teal.copy(alpha = 0.12f))
                                                            .padding(horizontal = 6.dp, vertical = 1.5.dp),
                                                )
                                            }
                                        }
                                        val subLine =
                                            listOfNotNull(
                                                    sess.workspace?.takeIf { it.isNotBlank() },
                                                    "静默切换，不重启桌面 Codex".loc,
                                                )
                                                .joinToString(" · ")
                                        Label(subLine, 12, paint.sub, lines = 1)
                                    }
                                    if (canSwitchAccount && !handle.isNullOrBlank()) {
                                        SwitchPillButton(
                                            isSwitching = switchingHandle == handle,
                                            disabled =
                                                hasActiveThreads ||
                                                    switchingHandle != null ||
                                                    claimingReset,
                                            tint = paint.teal,
                                        ) {
                                            pendingSwitch =
                                                PendingAccountSwitch(
                                                    id = sess.id,
                                                    displayName = displayName,
                                                    workspace = sess.workspace,
                                                    switchHandle = handle,
                                                    isNativeSilent = true,
                                                )
                                        }
                                    }
                                }
                            }
                        }

                        // Cockpit Tools Backup Pool Section
                        val cockpitAvailable = allowBackups && backups.str("status") == "available"
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Label(
                                if (cockpitAvailable) {
                                    "备用账号 (%d)".loc(deduplicated.cockpitBackups.size)
                                } else {
                                    "备用账号".loc
                                },
                                13,
                                paint.sub,
                                bold = true,
                            )
                            Spacer(Modifier.weight(1f))
                            if (cockpitAvailable) {
                                Row(
                                    Modifier.clip(CircleShape)
                                        .background(paint.accent.copy(alpha = 0.12f))
                                        .clickable(
                                            enabled = !liveRefreshingCockpit && switchingHandle == null
                                        ) {
                                            performLiveCockpitRefresh()
                                        }
                                        .padding(horizontal = 9.dp, vertical = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    if (liveRefreshingCockpit) {
                                        CircularProgressIndicator(
                                            Modifier.size(11.dp),
                                            color = paint.accent,
                                            strokeWidth = 1.5.dp,
                                        )
                                    } else {
                                        Glyph(RI.Refresh, paint.accent, 13)
                                    }
                                    Label(
                                        if (liveRefreshingCockpit) "刷新中".loc else "实时刷新".loc,
                                        11,
                                        paint.accent,
                                        bold = true,
                                    )
                                }
                            }
                            Label("Cockpit Tools", 12, paint.sub)
                        }

                        when {
                            !allowBackups ->
                                Foot(
                                    "在电脑的 Modex 网关为本设备开启「Cockpit Tools 备用账号配额」，即可查看脱敏标识和缓存配额。".loc
                                )
                            backups.str("status") == "available" -> {
                                deduplicated.cockpitBackups.forEach { entry ->
                                    val prefix = entry.label.takeUnless { hide || it.isNullOrBlank() }
                                    val titleText =
                                        prefix?.let { "$it · ${entry.number}" }
                                            ?: "备用账号 %d".loc(entry.number)
                                    val handle = entry.effectiveHandle
                                    val canSwitchThis = canSwitchAccount && !handle.isNullOrBlank()
                                    QuotaAccount(
                                        row = entry.row,
                                        name = titleText,
                                        current = false,
                                        showPace = showPace,
                                        isNativeSilentSwitch = entry.isNativeSilent,
                                        canSwitch = canSwitchThis,
                                        isSwitching = handle != null && switchingHandle == handle,
                                        switchDisabled =
                                            hasActiveThreads ||
                                                switchingHandle != null ||
                                                claimingReset,
                                        onTapSwitch =
                                            if (canSwitchAccount && !handle.isNullOrBlank()) {
                                                {
                                                    pendingSwitch =
                                                        PendingAccountSwitch(
                                                            id = "cockpit-${entry.number}",
                                                            displayName =
                                                                prefix ?: "备用账号 %d".loc(entry.number),
                                                            workspace = null,
                                                            switchHandle = handle,
                                                            isNativeSilent = entry.isNativeSilent,
                                                        )
                                                }
                                            } else null,
                                    )
                                }
                                if (deduplicated.cockpitBackups.isEmpty() && !backups.flag("partial")) {
                                    Foot("Cockpit Tools 中暂无其他 Codex 账号。".loc)
                                }
                                if (backups.flag("partial")) {
                                    Foot("部分账号或配额未能读取，请在电脑上检查 Cockpit Tools。".loc)
                                }
                                if (deduplicated.cockpitBackups.isNotEmpty() && !canSwitchAccount) {
                                    Foot("备用配额来自 Cockpit Tools，点击上方「实时刷新」可拉取最新数据。".loc)
                                }
                            }
                            backups.str("status") == "missing" ->
                                Foot("电脑上未找到 Cockpit Tools 自带的命令行工具。".loc)
                            !loading -> Foot("无法连接 Cockpit Tools，请在电脑上打开它，再下拉刷新。".loc)
                        }

                        // Active-thread switch guard notice OR grant reminder
                        if (canSwitchAccount && hasActiveThreads && hasSwitchableEntry) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(paint.orange.copy(alpha = 0.10f))
                                    .border(
                                        0.75.dp,
                                        paint.orange.copy(alpha = 0.30f),
                                        RoundedCornerShape(12.dp),
                                    )
                                    .padding(12.dp),
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Glyph(RI.PauseCircle, paint.orange, 16)
                                Label(
                                    "当前有 %d 个对话正在运行，为避免中断桌面端任务已暂停切号；任务完成后即可一键切换。".loc(
                                        activeRunningCount
                                    ),
                                    12,
                                    paint.sub,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        } else if (!canSwitchAccount && hasOtherAccounts) {
                            Foot("如需在手机端一键切换账号，请在电脑的 Modex 网关中为这台设备开启「账号切换」授权。".loc)
                        }

                        // Collapsible Cockpit Tools Guide
                        if (!allowBackups || backups.str("status") != "available" || deduplicated.cockpitBackups.isEmpty()) {
                            Panel {
                                Line(
                                    text = "接入 Cockpit Tools".loc,
                                    icon = RI.People,
                                    end = {
                                        Glyph(
                                            if (guideExpanded) RI.ExpandLess else RI.ExpandMore,
                                            paint.sub,
                                        )
                                    },
                                ) {
                                    guideExpanded = !guideExpanded
                                }
                                if (guideExpanded) {
                                    DividerLine(16)
                                    Column(
                                        Modifier.padding(14.dp),
                                        verticalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Label(
                                            "在电脑上安装并打开 Cockpit Tools，在 Codex 分区添加备用账号。".loc,
                                            13,
                                            paint.sub,
                                        )
                                        if (!allowBackups) {
                                            Label(
                                                "在网关的「已配对设备」中，给这台设备单独开启 Cockpit Tools 备用账号配额。".loc,
                                                13,
                                                paint.sub,
                                            )
                                        }
                                        if (!canSwitchAccount) {
                                            Label(
                                                "如需在手机端直接切换备用账号，可在网关中额外开启「账号切换」授权。".loc,
                                                13,
                                                paint.sub,
                                            )
                                        }
                                        Row(
                                            Modifier.clickable {
                                                context.openSite(
                                                    "https://github.com/jlcodes99/cockpit-tools/releases"
                                                )
                                            },
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                                        ) {
                                            Glyph(Icons.AutoMirrored.Rounded.OpenInNew, paint.accent, 15)
                                            Label("查看 Cockpit Tools 发布页".loc, 13, paint.accent, bold = true)
                                        }
                                    }
                                }
                            }
                        }

                        if (!allowHistory) Foot("查看 Token 历史需在网关单独授权。".loc)
                        if (s.limits.int("updated") != null) {
                            Foot(
                                "当前配额更新于 %s".loc(
                                    clock(s.limits.int("updated"), "MM/dd HH:mm")
                                )
                            )
                        }
                    }
                }
            }

            // Reset Credit Confirmation Overlay
            if (showResetConfirm) {
                val resetsCount = s.limits.int("resets")?.toInt() ?: 0
                if (resetsCount > 0) {
                    val now = quotaClock()
                    val earliest = earliestResetCredit(s.limits)
                    val expiringSoon = earliest?.isExpiringSoon(now) == true
                    val accent = if (expiringSoon) paint.orange else paint.teal
                    val expireClause =
                        earliest?.formattedExpireLabel(now)?.let { "（最早 %s）".loc(it) }.orEmpty()
                    val remAfter = (resetsCount - 1).coerceAtLeast(0)
                    val remText =
                        if (remAfter > 0) "核销后剩余 %d 张。".loc(remAfter)
                        else "核销后无剩余重置券。".loc

                    Box(
                        Modifier.fillMaxSize()
                            .background(Color.Black.copy(alpha = 0.48f))
                            .clickable(
                                interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                                indication = null,
                            ) {
                                if (!claimingReset) {
                                    showResetConfirm = false
                                    resetClaimError = null
                                }
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Column(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = 24.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(paint.card)
                                .border(0.8.dp, paint.line, RoundedCornerShape(16.dp))
                                .clickable(
                                    interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                                    indication = null,
                                ) {}
                                .padding(18.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Glyph(RI.RestartAlt, accent, 20)
                                Label("使用 1 张额度重置券？".loc, 16, paint.ink, bold = true)
                            }
                            Label(
                                "将静默消耗 1 张额度重置券%s，立即刷新当前账号的限额窗口，不会弹窗也不会重启电脑端 Codex。%s".loc(
                                    expireClause,
                                    remText,
                                ),
                                13,
                                paint.sub,
                            )
                            if (hasQuotaToSpare(s.limits)) {
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(RoundedCornerShape(9.dp))
                                        .background(paint.orange.copy(alpha = 0.12f))
                                        .border(
                                            0.8.dp,
                                            paint.orange.copy(alpha = 0.36f),
                                            RoundedCornerShape(9.dp),
                                        )
                                        .padding(horizontal = 10.dp, vertical = 8.dp),
                                    verticalAlignment = Alignment.Top,
                                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                                ) {
                                    Glyph(RI.WarningAmber, paint.orange, 15)
                                    Label(
                                        "当前仍有 ≥20% 剩余额度，核销后未用完的额度不会结转。".loc,
                                        12,
                                        paint.orange,
                                        bold = true,
                                    )
                                }
                            }
                            resetClaimError?.let { err ->
                                Label(
                                    err,
                                    12,
                                    paint.red,
                                    modifier =
                                        Modifier.fillMaxWidth()
                                            .clip(RoundedCornerShape(9.dp))
                                            .background(paint.red.copy(alpha = 0.10f))
                                            .padding(horizontal = 10.dp, vertical = 8.dp),
                                )
                            }
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Solid(
                                    text = "取消".loc,
                                    modifier = Modifier.weight(1f),
                                    enabled = !claimingReset,
                                    color = paint.sub,
                                    filled = false,
                                ) {
                                    showResetConfirm = false
                                    resetClaimError = null
                                }
                                Solid(
                                    text = if (claimingReset) "重置中…".loc else "确认重置".loc,
                                    modifier = Modifier.weight(1f),
                                    enabled = !claimingReset,
                                    color = accent,
                                    filled = true,
                                ) {
                                    performConsumeResetCredit()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Account Switch Confirmation Dialog (clearly distinguishes Silent vs Cockpit Restart)
    pendingSwitch?.let { target ->
        val wsSuffix = target.workspace?.takeIf { it.isNotBlank() }?.let { "（$it）" }.orEmpty()
        Confirm(
            title =
                if (target.isNativeSilent) "确认静默切换账号".loc else "确认切换备用账号".loc,
            body =
                if (target.isNativeSilent) {
                    "将立即静默切换至 %s%s，不会关闭或重启电脑上的 Codex 桌面端。切换完成后会自动刷新配额与会话列表。".loc(
                        target.displayName,
                        wsSuffix,
                    )
                } else {
                    "将通过 Cockpit Tools 切换至 %s 并重启电脑上的 Codex 桌面端（预计 5–15 秒）。完成后将自动重新绑定授权并刷新配额。".loc(
                        target.displayName
                    )
                },
            accept =
                if (target.isNativeSilent) {
                    "静默切换（不重启桌面 Codex）".loc
                } else {
                    "切换并重启桌面 Codex（Cockpit）".loc
                },
            cancel = { pendingSwitch = null },
        ) {
            pendingSwitch = null
            performSwitch(target)
        }
    }

    actionError?.let { (errTitle, errMsg) ->
        AlertDialog(
            onDismissRequest = { actionError = null },
            containerColor = paint.card,
            title = { Label(errTitle, 18, bold = true) },
            text = { Label(errMsg, 14, paint.sub) },
            confirmButton = {
                TextButton(onClick = { actionError = null }) { Text("知道了".loc) }
            },
        )
    }
}
