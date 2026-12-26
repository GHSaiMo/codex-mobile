package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.*
import java.util.Locale
import kotlin.math.abs

private val periodKeys = listOf("minutes", "hourly", "daily", "weekdays", "weekly")

private fun periodLabel(key: String): String =
    when (key) {
        "minutes" -> "每隔几分钟".loc
        "hourly" -> "每隔几小时".loc
        "daily" -> "每天".loc
        "weekdays" -> "工作日".loc
        "weekly" -> "每周".loc
        else -> key
    }

private fun weekdayLabel(indexZeroBased: Int): String =
    when (indexZeroBased) {
        0 -> "周一".loc
        1 -> "周二".loc
        2 -> "周三".loc
        3 -> "周四".loc
        4 -> "周五".loc
        5 -> "周六".loc
        6 -> "周日".loc
        else -> ""
    }

private val controlKeys =
    setOf(
        "pauseSchedule",
        "resumeSchedule",
        "muteSchedule",
        "unmuteSchedule",
        "createSchedule",
        "schedule",
        "editSchedule",
    )

private fun controlText(op: String): Pair<String, String> =
    when (op) {
        "pauseSchedule" -> "暂停任务".loc to "暂停不会中断已经开始的轮次。".loc
        "resumeSchedule" ->
            "启用任务".loc to "Codex 将在这条对话中自动执行，可能使用工具、修改文件并消耗用量。".loc
        "muteSchedule" -> "仅失败时通知".loc to "只修改此任务的通知偏好。".loc
        "unmuteSchedule" -> "恢复默认通知".loc to "只修改此任务的通知偏好。".loc
        "createSchedule" ->
            "保存为暂停".loc to "保存后不会自动执行，可在任务列表中单独启用。".loc
        "schedule" ->
            "提交草稿".loc to "电脑上的对话会收到一份暂停状态的任务草稿，需在电脑确认。".loc
        "editSchedule" ->
            "保存更改".loc to "执行状态保持不变。已启用的任务会按新设置自动运行，可能消耗用量。".loc
        else -> op to ""
    }

internal fun zoneName(offsetSeconds: Long?): String {
    if (offsetSeconds == null || offsetSeconds !in -64800..64800) return "电脑本地时间"
    return String.format(
        Locale.ROOT,
        "电脑时间 UTC%s%02d:%02d",
        if (offsetSeconds < 0) "−" else "+",
        abs(offsetSeconds) / 3600,
        abs(offsetSeconds) / 60 % 60,
    )
}

internal fun localizedZoneName(offsetSeconds: Long?): String {
    if (offsetSeconds == null || offsetSeconds !in -64800..64800) return "电脑本地时间".loc
    return "电脑时间 UTC%1\$s%2\$02d:%3\$02d".loc(
        if (offsetSeconds < 0) "−" else "+",
        abs(offsetSeconds) / 3600,
        abs(offsetSeconds) / 60 % 60,
    )
}

internal data class Timing(
    val frequency: String = "weekdays",
    val hour: Int = 9,
    val minute: Int = 0,
    val weekday: Int = 1,
    val interval: Int = 1,
) {
    val valid
        get() =
            frequency in periodKeys &&
                hour in 0..23 &&
                minute in 0..59 &&
                weekday in 1..7 &&
                interval in
                    1..(when (frequency) {
                            "minutes" -> 1440
                            "hourly" -> 24
                            else -> 1
                        })

    val clock
        get() = String.format(Locale.ROOT, "%02d:%02d", hour, minute)

    val summary
        get() =
            if (!valid) "自定义时间 · 在电脑查看".loc
            else
                when (frequency) {
                    "minutes" -> "每 %d 分钟".loc(interval)
                    "hourly" -> "每 %d 小时 · 第 %d 分".loc(interval, minute)
                    "weekly" -> "每%s %s".loc(weekdayLabel(weekday - 1), clock)
                    else -> "${periodLabel(frequency)} $clock"
                }

    fun fieldsFor(name: String) =
        fields(
            "name" to name.trim(),
            "frequency" to frequency,
            "hour" to hour,
            "minute" to minute,
            "weekday" to weekday,
            "interval" to interval,
        )

    companion object {
        fun from(row: Obj): Timing {
            val data = row["timing"].obj()
            fun get(k: String) = data.str(k).toIntOrNull() ?: -1
            return Timing(
                data.str("frequency"),
                get("hour"),
                get("minute"),
                get("weekday"),
                get("interval"),
            )
        }
    }
}

internal fun scheduleRequest(
    a: Access,
    info: Obj,
    op: String,
    thread: String,
    row: Obj?,
    name: String,
    prompt: String,
    timing: Timing,
): Obj {
    if (!a.full || thread.isBlank() || op !in controlKeys) fail(Fault.DENIED)
    val admin = a.allows("schedules") && a.allows("scheduleAdmin")
    when (op) {
        "schedule" -> if (row != null || !info.flag("available")) fail(Fault.DENIED)
        "createSchedule" -> if (row != null || !admin || !info.flag("create")) fail(Fault.DENIED)
        else -> {
            if (
                !admin ||
                    row == null ||
                    row["chat"].obj().id != thread ||
                    row.str("version").length != 64 ||
                    row.id.length != 64 ||
                    row !in info["items"].rows()
            )
                fail(Fault.CHANGED)
            if (
                (op == "pauseSchedule" && !row.flag("active")) ||
                    (op == "resumeSchedule" && row.flag("active")) ||
                    (op == "muteSchedule" && row.flag("muted")) ||
                    (op == "unmuteSchedule" && !row.flag("muted"))
            )
                fail(Fault.CHANGED)
        }
    }
    val input = op in setOf("schedule", "createSchedule", "editSchedule")
    if (
        input &&
            (!timing.valid ||
                name.isBlank() ||
                prompt.isBlank() ||
                name.toByteArray().size > 160 ||
                prompt.toByteArray().size > 16000)
    )
        fail(Fault.REJECTED)
    return action(
        op,
        "thread" to thread,
        "entry" to row?.id,
        "version" to row?.str("version"),
        "text" to prompt.takeIf { input },
        "schedule" to timing.fieldsFor(name).takeIf { input },
    )
}

@Composable
fun Schedules(
    s: Session,
    chat: Obj?,
    q: String,
    prepareSchedule: (() -> Unit)? = null,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    if (!s.access.full || (chat == null && !s.access.allows("schedules"))) {
        EmptyView(
            "暂无法读取定时任务".loc,
            "请更新电脑上的 Modex 网关后重试，也可以在对话内拟定任务。".loc,
            RI.Schedule,
        )
        return
    }
    val resolvedPrepare: (() -> Unit)? =
        prepareSchedule
            ?: chat?.let { c ->
                s.room?.takeIf { it.current && it.id == c.id }?.let { activeRoom ->
                    {
                        val prefix = "请先拟定本对话的定时任务，等我确认后再创建或启用。".loc
                        if (!activeRoom.draft.startsWith(prefix)) {
                            activeRoom.draft =
                                if (activeRoom.draft.isBlank()) prefix
                                else "$prefix\n${activeRoom.draft}"
                        }
                        activeRoom.page = ""
                    }
                }
            }

    Fetch(s.revision to chat?.id, { s.library("scheduling", chat?.id.orEmpty()) }) { data ->
        val info = data.obj()
        val rows =
            info["items"].rows().filter { item ->
                item.label.contains(q, true) ||
                    item.str("prompt").contains(q, true) ||
                    item["chat"].obj().title.contains(q, true)
            }
        var showing by remember { mutableStateOf<Pair<Obj, Obj?>?>(null) }
        var toggleTarget by remember { mutableStateOf<Pair<Obj, Obj>?>(null) }
        val canManage = s.access.allows("schedules") && s.access.allows("scheduleAdmin")
        val create =
            chat != null && (info.flag("available") || (info.flag("create") && canManage))

        if (create) {
            Panel {
                Row(
                    Modifier.fillMaxWidth().padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (resolvedPrepare != null) {
                        Solid(
                            text = "通过提示词创建".loc,
                            modifier = Modifier.weight(1.25f),
                            icon = RI.AutoAwesome,
                            enabled = !s.busy,
                            color = paint.accent,
                            filled = false,
                        ) {
                            resolvedPrepare()
                        }
                    }
                    Solid(
                        text = "手动新建".loc,
                        modifier = Modifier.weight(1f),
                        icon = RI.Add,
                        enabled = !s.busy,
                        color = paint.ink,
                        filled = false,
                    ) {
                        showing = chat to null
                    }
                }
            }
        }
        Foot(localizedZoneName(info.int("offset")))
        if (info.flag("partial")) Foot("只显示部分任务，请在电脑核对完整列表。".loc)
        when {
            !info.flag("read") || !s.access.allows("schedules") ->
                EmptyView(
                    if (create) "暂无法读取定时任务".loc else "此时无法查看定时任务".loc,
                    "请更新电脑上的 Modex 网关后重试。".loc,
                    RI.Lock,
                )
            rows.isEmpty() ->
                EmptyView(
                    if (q.isBlank()) "没有定时任务".loc else "没有匹配结果".loc,
                    icon = RI.Schedule,
                )
            else ->
                for (active in listOf(true, false)) {
                    val group = rows.filter { it.flag("active") == active }
                    if (group.isNotEmpty()) {
                        Heading(
                            "%s · %d".loc(
                                if (active) "计划运行".loc else "已暂停".loc,
                                group.size,
                            )
                        )
                    }
                    for (row in group) {
                        val bound = row["chat"].obj()
                        val canToggleRow = canManage && row.str("version").length == 64
                        Panel {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clickable { showing = bound to row }
                                    .padding(horizontal = 16.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Glyph(
                                    if (active) RI.Schedule else RI.PauseCircle,
                                    if (active) paint.green else paint.sub,
                                    20,
                                )
                                Column(
                                    Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    ) {
                                        Label(
                                            row.label,
                                            15,
                                            if (active) paint.ink else paint.sub,
                                            bold = true,
                                            lines = 2,
                                            modifier = Modifier.weight(1f, fill = false),
                                        )
                                        if (row.flag("muted")) {
                                            Glyph(RI.NotificationsOff, paint.muted, 14)
                                        }
                                    }
                                    Label(
                                        Timing.from(row).summary + " · " + bound.title,
                                        12,
                                        paint.sub,
                                        lines = 1,
                                    )
                                    val promptPreview = row.str("prompt").trim()
                                    if (promptPreview.isNotEmpty()) {
                                        Label(promptPreview, 12, paint.muted, lines = 2)
                                    }
                                }
                                if (canToggleRow) {
                                    Switch(
                                        checked = active,
                                        onCheckedChange = { next ->
                                            if (next != active && !s.busy) {
                                                toggleTarget = bound to row
                                            }
                                        },
                                        enabled = !s.busy,
                                        colors = SwitchDefaults.colors(checkedTrackColor = paint.brand),
                                    )
                                } else {
                                    Glyph(RI.ChevronRight, paint.muted, 18)
                                }
                            }
                        }
                    }
                }
        }

        toggleTarget?.let { (bound, row) ->
            val currentlyActive = row.flag("active")
            val op = if (currentlyActive) "pauseSchedule" else "resumeSchedule"
            val note =
                if (currentlyActive) "暂停不会中断已经开始的轮次。".loc
                else "启用后会自动执行，可能修改文件并消耗用量。".loc
            Confirm(
                title = if (currentlyActive) "暂停此定时任务？".loc else "启用此定时任务？".loc,
                body = "${row.label}\n${bound.title} · ${Timing.from(row).summary}\n${row.str("prompt")}\n\n$note",
                accept = if (currentlyActive) "确认暂停".loc else "确认启用".loc,
                cancel = { toggleTarget = null },
            ) {
                toggleTarget = null
                try {
                    val change =
                        scheduleRequest(
                            s.access,
                            info,
                            op,
                            bound.id,
                            row,
                            row.label,
                            row.str("prompt"),
                            Timing.from(row),
                        )
                    s.post(change)
                } catch (e: GatewayException) {
                    s.notify(e.notice().loc)
                }
            }
        }

        showing?.let { (bound, row) -> ScheduleEditor(s, info, bound, row) { showing = null } }
    }
}

@Composable
private fun ScheduleEditor(s: Session, info: Obj, chat: Obj, row: Obj?, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val canManage = s.access.allows("scheduleAdmin") && s.access.allows("schedules")
    val editable = canManage && row != null && row.str("version").length == 64
    var edit by remember { mutableStateOf(row == null) }
    var name by remember { mutableStateOf(row?.str("name").orEmpty()) }
    var prompt by remember { mutableStateOf(row?.str("prompt").orEmpty()) }
    var timing by remember { mutableStateOf(if (row == null) Timing() else Timing.from(row)) }
    var interval by remember { mutableStateOf(timing.interval.toString()) }
    var period by remember { mutableStateOf(false) }
    var time by remember { mutableStateOf(false) }
    var op by remember { mutableStateOf("") }
    val valid =
        !s.busy &&
            timing.valid &&
            name.isNotBlank() &&
            name.toByteArray().size <= 160 &&
            prompt.isNotBlank() &&
            prompt.toByteArray().size <= 16000

    Sheet(
        if (edit) {
            if (row == null) "拟定定时任务".loc else "编辑定时任务".loc
        } else "定时任务详情".loc,
        close,
    ) {
        ScrollBody {
            Panel {
                if (!edit && row != null) {
                    Line(
                        row.label,
                        if (row.flag("active")) "计划运行".loc else "已暂停".loc,
                        RI.Schedule,
                    )
                    Line("执行频率".loc, timing.summary)
                    Line("通知".loc, if (row.flag("muted")) "仅失败时".loc else "默认".loc)
                }
                Line("绑定对话".loc, chat.title)
            }
            if (!edit && row != null) {
                Heading("提示词".loc)
                Panel {
                    SelectionContainer { Label(prompt, 15, modifier = Modifier.padding(14.dp)) }
                }
                if (editable)
                    Panel {
                        if (timing.valid)
                            Line("编辑任务".loc, icon = RI.Edit, tint = paint.accent) { edit = true }
                        for (kind in
                            listOf(
                                if (row.flag("active")) "pauseSchedule" else "resumeSchedule",
                                if (row.flag("muted")) "unmuteSchedule" else "muteSchedule",
                            )) {
                            Line(controlText(kind).first, tint = paint.accent) { op = kind }
                        }
                    }
            } else {
                Heading("任务内容".loc)
                Input(
                    name,
                    { name = it },
                    "任务名称".loc,
                    Modifier.fillMaxWidth(),
                    background = paint.card,
                )
                Input(
                    prompt,
                    { prompt = it },
                    "输入要重复执行的任务…".loc,
                    Modifier.fillMaxWidth(),
                    9,
                    background = paint.card,
                )
                if (name.toByteArray().size > 160 || prompt.toByteArray().size > 16000)
                    Foot("名称或提示词过长，请精简。".loc)
                Heading("执行频率".loc)
                Panel {
                    Box {
                        Line("重复".loc, periodLabel(timing.frequency), RI.DateRange) {
                            period = true
                        }
                        DropdownMenu(period, { period = false }, containerColor = paint.card) {
                            for (key in periodKeys) DropdownMenuItem(
                                text = { Label(periodLabel(key)) },
                                onClick = {
                                    val n = if (key == "minutes") 30 else 1
                                    timing = timing.copy(frequency = key, interval = n)
                                    interval = n.toString()
                                    period = false
                                },
                            )
                        }
                    }
                    if (timing.frequency in setOf("minutes", "hourly")) {
                        val minutes = timing.frequency == "minutes"
                        Row(
                            Modifier.padding(13.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Label("间隔".loc, modifier = Modifier.weight(1f))
                            Input(
                                interval,
                                {
                                    if (it.length <= 4 && it.all(Char::isDigit)) {
                                        interval = it
                                        timing = timing.copy(interval = it.toIntOrNull() ?: 0)
                                    }
                                },
                                "1",
                                Modifier.width(95.dp),
                                keyboard = KeyboardOptions(keyboardType = KeyboardType.Number),
                            )
                            Label(if (minutes) "分钟".loc else "小时".loc)
                        }
                        if (!timing.valid)
                            Foot(
                                if (minutes) "可选 1 至 1440 分钟".loc else "可选 1 至 24 小时".loc
                            )
                    }
                    if (timing.frequency == "weekly")
                        Row(
                            Modifier.padding(12.dp).horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            (0..6).forEach { i ->
                                Pill(weekdayLabel(i), timing.weekday == i + 1) {
                                    timing = timing.copy(weekday = i + 1)
                                }
                            }
                        }
                    if (timing.frequency != "minutes") {
                        if (timing.frequency == "hourly") {
                            Row(
                                Modifier.padding(13.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Label("开始分钟".loc, modifier = Modifier.weight(1f))
                                IconButton({
                                    timing = timing.copy(minute = (timing.minute + 59) % 60)
                                }) {
                                    Glyph(RI.Remove, desc = "减少一分钟".loc)
                                }
                                Label("%d 分".loc(timing.minute), 15, bold = true)
                                IconButton({
                                    timing = timing.copy(minute = (timing.minute + 1) % 60)
                                }) {
                                    Glyph(RI.Add, desc = "增加一分钟".loc)
                                }
                            }
                        } else Line("执行时间".loc, timing.clock, RI.Schedule) { time = true }
                    }
                }
                Foot(
                    localizedZoneName(info.int("offset")) +
                        if (timing.valid) " · ${timing.summary}" else ""
                )
                if (row != null)
                    Solid("保存更改".loc, Modifier.fillMaxWidth(), enabled = valid) {
                        op = "editSchedule"
                    }
                else {
                    if (canManage && info.flag("create"))
                        Solid("保存为暂停".loc, Modifier.fillMaxWidth(), RI.PauseCircle, valid) {
                            op = "createSchedule"
                        }
                    if (info.flag("available"))
                        Solid(
                            "在电脑上预览".loc,
                            Modifier.fillMaxWidth(),
                            RI.DesktopWindows,
                            valid,
                            filled = !canManage || !info.flag("create"),
                        ) {
                            op = "schedule"
                        }
                }
            }
        }
        if (time) {
            val ctx = LocalContext.current
            DisposableEffect(ctx) {
                val dialog =
                    android.app.TimePickerDialog(
                        ctx,
                        { _, hour, minute -> timing = timing.copy(hour = hour, minute = minute) },
                        timing.hour,
                        timing.minute,
                        true,
                    )
                dialog.setOnDismissListener { time = false }
                dialog.show()
                onDispose { dialog.dismiss() }
            }
        }
        if (op.isNotBlank()) {
            val (label, warning) = controlText(op)
            Confirm(
                "%s？".loc(label),
                "$name\n${chat.title} · ${timing.summary}\n$prompt\n\n$warning",
                label,
                { op = "" },
            ) {
                val operation = op
                op = ""
                try {
                    val change =
                        scheduleRequest(
                            s.access,
                            info,
                            operation,
                            chat.id,
                            row,
                            name,
                            prompt,
                            timing,
                        )
                    s.post(change) { close() }
                } catch (e: GatewayException) {
                    s.notify(e.notice().loc)
                }
            }
        }
    }
}
