package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Chat
import androidx.compose.material.icons.automirrored.rounded.FactCheck
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.unit.*
import kotlinx.serialization.json.JsonPrimitive

// Keep question state tied to the exact request revision. The gateway may resolve
// an approval from the desktop while the sheet is open.
@Composable
fun ReviewArea(room: Room) {
    val reviews = room.timeline.reviews
    var selected by remember { mutableStateOf("") }
    val prompt = reviews.firstOrNull { it.id == selected } ?: reviews.firstOrNull() ?: return
    val kind = prompt.str("kind")
    val questions = prompt["questions"].rows()
    val maxHeight = (LocalConfiguration.current.screenHeightDp * .44f).dp
    var expanded by remember(prompt.id, prompt.str("version")) { mutableStateOf(true) }
    var detail by remember(prompt.id, prompt.str("version")) { mutableStateOf(false) }
    val values = remember { mutableStateMapOf<Pair<String, String>, String>() }
    val custom = remember { mutableStateMapOf<Pair<String, String>, Boolean>() }
    val typed = remember { mutableStateMapOf<Pair<String, String>, String>() }
    val version = prompt.str("version")
    val answers =
        questions.associate { q ->
            val key = version to q.id
            val useText = q["options"].rows().isEmpty() || custom[key] == true
            q.id to (if (useText) typed[key] else values[key]).orEmpty().trim()
        }
    val valid =
        questions.isNotEmpty() &&
            answers.size == questions.size &&
            answers.values.all { it.isNotBlank() && it.toByteArray().size <= 4000 }
    Column(
        Modifier.fillMaxWidth()
            .padding(horizontal = 11.dp, vertical = 6.dp)
            .heightIn(max = maxHeight)
            .clip(RoundedCornerShape(18.dp))
            .background(paint.card)
            .border(.9.dp, paint.orange.copy(.52f), RoundedCornerShape(18.dp))
            .padding(11.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().clickable { expanded = !expanded },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Glyph(if (kind == "questions") RI.QuestionAnswer else RI.Security, paint.orange)
            Label(
                when (kind) {
                    "questions" -> "需要确认 ${questions.size} 个问题"
                    "command" -> "电脑请求执行命令"
                    "patch" -> "电脑请求应用文件改动"
                    else ->
                        if (prompt.str("missingGrant").isNotBlank()) "手机缺少审批权限"
                        else "请在电脑上处理此请求"
                },
                15,
                bold = true,
                modifier = Modifier.weight(1f),
            )
            Glyph(if (expanded) RI.ExpandLess else RI.ExpandMore, paint.sub, 22)
        }
        if (reviews.size > 1)
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                reviews.forEachIndexed { i, r ->
                    Pill("请求 ${i+1}", r == prompt) { selected = r.id }
                }
            }
        if (expanded && kind == "desktop") {
            Label(
                when (prompt.str("missingGrant")) {
                    "review" -> "这部手机未获一次性命令审批及回答问题权限。可在电脑的 Modex 网关「已配对设备」中开启。"
                    "patch" -> "这部手机需要改动预览和一次性文件审批权限。请在电脑的 Modex 网关核对。"
                    else -> "此请求需要桌面确认，请在电脑上查看待处理内容。"
                },
                13,
                paint.sub,
            )
        } else if (expanded && kind == "questions") {
            Column(
                Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                questions.forEachIndexed { index, q ->
                    val key = version to q.id
                    val options = q["options"].rows()
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Label(
                            "Q${index+1}",
                            11,
                            Color.White,
                            true,
                            Modifier.background(paint.orange, RoundedCornerShape(5.dp))
                                .padding(horizontal = 5.dp, vertical = 2.dp),
                        )
                        Label(q.str("question").ifEmpty { q.str("header") }, 14, bold = true)
                    }
                    options.forEach { option ->
                        val value = option.str("label")
                        AnswerOption(
                            value,
                            option.str("description"),
                            custom[key] != true && values[key] == value,
                        ) {
                            values[key] = value
                            custom[key] = false
                        }
                    }
                    if (options.isNotEmpty() && q.flag("isOther"))
                        AnswerOption("自定义输入", "", custom[key] == true) { custom[key] = true }
                    if (options.isEmpty() || custom[key] == true)
                        Input(
                            typed[key].orEmpty(),
                            { if (it.toByteArray().size <= 4000) typed[key] = it },
                            "输入你的答案",
                            Modifier.fillMaxWidth(),
                            maxLines = 4,
                        )
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Solid("稍后回答", Modifier.weight(1f), color = paint.sub, filled = false) {
                    expanded = false
                }
                Solid("提交", Modifier.weight(1f), enabled = valid && room.ready) {
                    val result = Obj(answers.mapValues { JsonPrimitive(it.value) })
                    room.respond(prompt, "answer", result)
                }
            }
        } else if (expanded && kind in listOf("command", "patch")) {
            if (prompt.str("reason").isNotBlank())
                Label(prompt.str("reason"), 13, paint.sub, lines = 3)
            if (kind == "command") Label(prompt.str("command"), 12, mono = true, lines = 2)
            Solid(
                if (kind == "command") "检查命令" else "查看文件改动",
                Modifier.fillMaxWidth(),
                Icons.AutoMirrored.Rounded.FactCheck,
            ) {
                detail = true
            }
        }
    }
    if (detail && room.timeline.online && prompt in room.timeline.reviews) {
        val patch = kind == "patch"
        Sheet(if (patch) "文件改动审批" else "命令审批", { detail = false }) {
            Column(Modifier.fillMaxWidth().weight(1f)) {
                if (patch)
                    Fetch(
                        prompt,
                        {
                            room.s.read(
                                "changes",
                                "thread" to room.id,
                                "turn" to prompt.str("turn"),
                                "review" to prompt.id,
                                "version" to version,
                            )
                        },
                    ) { value ->
                        val data = value.obj()
                        val revision = data.str("version")
                        val files = data["files"].rows()
                        if (
                            revision.length != 64 ||
                                files.isEmpty() ||
                                data.int("omitted")?.let { it > 0 } == true ||
                                files.any { it.flag("truncated") }
                        ) {
                            EmptyView("改动无法完整展示，请在电脑上确认。")
                        } else {
                            Column(Modifier.weight(1f)) { DiffBody(files) }
                            Decisions(room, prompt, revision)
                        }
                    }
                else {
                    Column(Modifier.weight(1f)) {
                        ScrollBody {
                            Heading("完整命令")
                            MonoBox(prompt.str("command"), "命令")
                            for ((key, title) in
                                listOf("directory" to "工作目录", "reason" to "申请原因")) {
                                val value = prompt.str(key)
                                if (value.isNotBlank()) {
                                    Heading(title)
                                    SelectionContainer { Label(value, 14) }
                                }
                            }
                            Foot("命令可能在沙箱外运行。请核对命令及工作目录。本次选择不影响以后请求。")
                        }
                    }
                    Decisions(room, prompt, null)
                }
            }
        }
    }
}

@Composable
private fun AnswerOption(title: String, note: String, selected: Boolean, choose: () -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(if (selected) paint.accent.copy(.11f) else paint.soft)
            .clickable(onClick = choose)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Glyph(Icons.AutoMirrored.Rounded.Chat, if (selected) paint.accent else paint.muted, 15)
        Column(Modifier.weight(1f)) {
            Label(title, 14, if (selected) paint.accent else paint.ink)
            if (note.isNotBlank() && note != title) Label(note, 12, paint.sub)
        }
        Glyph(
            if (selected) RI.CheckCircle else RI.RadioButtonUnchecked,
            if (selected) paint.accent else paint.muted,
            17,
        )
    }
}

@Composable
private fun Decisions(room: Room, prompt: Obj, version: String?) {
    var decision by remember(prompt, version) { mutableStateOf("") }
    val labels = mapOf("accept" to "仅本次允许", "decline" to "拒绝", "cancel" to "取消本轮")
    val offered = prompt.strings("choices").filter { it in labels }
    Row(
        Modifier.fillMaxWidth().padding(13.dp),
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        offered.forEach { choice ->
            Solid(
                labels.getValue(choice),
                Modifier.weight(1f),
                enabled = room.ready,
                filled = choice == "accept",
                color = if (choice == "accept") paint.brand else paint.red,
            ) {
                decision = choice
            }
        }
    }
    if (decision.isNotBlank()) {
        val effect =
            when {
                decision == "cancel" -> "将中断当前轮次。"
                decision != "accept" -> "电脑不会执行此操作。"
                version != null -> "将写入所示改动，可能覆盖或删除电脑上的文件。"
                else -> prompt.str("command")
            }
        Confirm("确认${labels[decision]}？", effect, "确认", { decision = "" }, decision != "accept") {
            room.respond(prompt, decision, patchVersion = version)
            decision = ""
        }
    }
}
