package page.modex.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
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
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.unit.*
import kotlinx.serialization.json.JsonPrimitive

/**
 * Decoupled docked Review & Question host:
 * - Indigo-bordered collapsible `ReviewCard` for `command` / `patch` / `desktop` approvals (with inline Decline / Cancel / Inspect + strict confirmation dialogs!)
 * - Orange-bordered `QuestionPanel` for `questions`
 * Both can stack cleanly above `QueueCard` and the composer.
 */
@Composable
fun ReviewArea(room: Room) {
    val reviews = room.timeline.reviews
    if (reviews.isEmpty()) return
    val approvals = reviews.filter { it.str("kind") != "questions" }
    val questionPrompts = reviews.filter { it.str("kind") == "questions" }

    Column(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (approvals.isNotEmpty()) {
            var selectedApproval by remember { mutableStateOf("") }
            val current = approvals.firstOrNull { it.id == selectedApproval } ?: approvals.first()
            DockedReviewCard(
                room = room,
                prompt = current,
                allApprovals = approvals,
                onSelectApproval = { selectedApproval = it },
            )
        }
        if (questionPrompts.isNotEmpty()) {
            var selectedQ by remember { mutableStateOf("") }
            val current = questionPrompts.firstOrNull { it.id == selectedQ } ?: questionPrompts.first()
            QuestionPanel(
                room = room,
                prompt = current,
                allQuestions = questionPrompts,
                onSelectQuestion = { selectedQ = it },
            )
        }
    }
}

@Composable
private fun DockedReviewCard(
    room: Room,
    prompt: Obj,
    allApprovals: List<Obj>,
    onSelectApproval: (String) -> Unit,
) {
    val kind = prompt.str("kind")
    val version = prompt.str("version")
    val isPatch = kind == "patch"
    val isCommand = kind == "command"
    val isDesktop = !isPatch && !isCommand
    var collapsed by remember(prompt.id, version) { mutableStateOf(false) }
    var showDetail by remember(prompt.id, version) { mutableStateOf(false) }
    var quickDecision by remember(prompt.id, version) { mutableStateOf("") }
    val choices = prompt.strings("choices")

    val shape = RoundedCornerShape(16.dp)
    Column(
        Modifier.fillMaxWidth()
            .shadow(6.dp, shape, ambientColor = Color.Black.copy(0.14f))
            .clip(shape)
            .background(paint.card)
            .border(1.dp, paint.accent.copy(alpha = 0.42f), shape)
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(if (collapsed) 0.dp else 9.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().clickable { collapsed = !collapsed },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Glyph(
                when {
                    isDesktop -> RI.DesktopWindows
                    isPatch -> RI.Difference
                    else -> RI.Shield
                },
                paint.accent,
                19,
            )
            Label(
                when {
                    isDesktop && prompt.str("missingGrant").isNotBlank() -> "手机缺少审批权限".loc
                    isDesktop -> "请在电脑上处理".loc
                    isPatch -> "文件改动审批".loc
                    else -> "命令执行审批".loc
                },
                14,
                paint.ink,
                bold = true,
                modifier = Modifier.weight(1f),
            )
            Box(
                Modifier.clip(CircleShape)
                    .background(paint.accent.copy(0.12f))
                    .padding(horizontal = 8.dp, vertical = 2.dp)
            ) {
                Label(if (isDesktop) "等待中".loc else "安全确认".loc, 11, paint.accent, bold = true)
            }
            Box(
                Modifier.size(26.dp)
                    .clip(CircleShape)
                    .background(paint.soft),
                contentAlignment = Alignment.Center,
            ) {
                Glyph(
                    if (collapsed) RI.ExpandLess else RI.ExpandMore,
                    paint.sub,
                    16,
                    if (collapsed) "展开审批卡片".loc else "收起审批卡片".loc,
                )
            }
        }

        if (allApprovals.size > 1 && !collapsed) {
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                allApprovals.forEachIndexed { idx, r ->
                    Pill("审批 %d".loc(idx + 1), r.id == prompt.id) { onSelectApproval(r.id) }
                }
            }
        }

        AnimatedVisibility(visible = !collapsed) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                when {
                    isDesktop -> {
                        Label(
                            when (prompt.str("missingGrant")) {
                                "review" -> "这部手机未获一次性命令审批及回答问题权限，请在电脑上处理。".loc
                                "patch" -> "这部手机缺少改动预览或文件审批权限，请在电脑上处理。".loc
                                else -> "此请求需要桌面确认，请在电脑端 Codex 中处理。".loc
                            },
                            12, paint.sub,
                        )
                    }
                    isPatch -> {
                        Label("查看本次改动的完整路径和差异后，再决定是否允许写入。".loc, 12, paint.sub)
                        Solid(
                            "预览改动".loc,
                            Modifier.fillMaxWidth(),
                            Icons.AutoMirrored.Rounded.FactCheck,
                            enabled = room.ready,
                        ) {
                            showDetail = true
                        }
                    }
                    isCommand -> {
                        if (prompt.str("reason").isNotBlank()) {
                            Label(prompt.str("reason"), 12, paint.sub, lines = 2)
                        }
                        Box(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(paint.soft)
                                .padding(horizontal = 10.dp, vertical = 8.dp)
                        ) {
                            Label(prompt.str("command"), 12, paint.ink, mono = true, lines = 3)
                        }
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            if ("decline" in choices) {
                                Pill("拒绝".loc, color = paint.red) {
                                    if (room.ready) quickDecision = "decline"
                                }
                            }
                            if ("cancel" in choices) {
                                Pill("取消本轮".loc, color = paint.red) {
                                    if (room.ready) quickDecision = "cancel"
                                }
                            }
                            Spacer(Modifier.weight(1f))
                            Pill("查看详情".loc, selected = true, icon = RI.ChevronRight) {
                                showDetail = true
                            }
                        }
                    }
                }
            }
        }
    }

    if (quickDecision.isNotBlank()) {
        val isCancel = quickDecision == "cancel"
        Confirm(
            if (isCancel) "取消电脑上正在运行的这一轮？".loc else "拒绝此命令并让任务继续？".loc,
            if (isCancel) "将中断当前轮次。".loc else prompt.str("command"),
            if (isCancel) "确认取消本轮".loc else "确认拒绝".loc,
            { quickDecision = "" },
            danger = true,
        ) {
            val chosen = quickDecision
            quickDecision = ""
            room.respond(prompt, chosen)
        }
    }

    if (showDetail && room.timeline.online && prompt in room.timeline.reviews) {
        Sheet(if (isPatch) "文件改动审批".loc else "命令审批".loc, { showDetail = false }) {
            Column(Modifier.fillMaxWidth().weight(1f)) {
                if (isPatch) {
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
                            EmptyView("改动无法完整展示，请在电脑上确认。".loc)
                        } else {
                            Column(Modifier.weight(1f)) { DiffBody(files) }
                            Decisions(room, prompt, revision)
                        }
                    }
                } else {
                    Column(Modifier.weight(1f)) {
                        ScrollBody {
                            Heading("完整命令".loc)
                            MonoBox(prompt.str("command"), "命令".loc)
                            for ((key, title) in
                                listOf("directory" to "工作目录".loc, "reason" to "申请原因".loc)) {
                                val value = prompt.str(key)
                                if (value.isNotBlank()) {
                                    Heading(title)
                                    SelectionContainer { Label(value, 14) }
                                }
                            }
                            Foot("命令可能在沙箱外运行。请核对命令及工作目录。本次选择不影响以后请求。".loc)
                        }
                    }
                    Decisions(room, prompt, null)
                }
            }
        }
    }
}

@Composable
private fun QuestionPanel(
    room: Room,
    prompt: Obj,
    allQuestions: List<Obj>,
    onSelectQuestion: (String) -> Unit,
) {
    val questions = prompt["questions"].rows()
    val version = prompt.str("version")
    val maxHeight = (LocalConfiguration.current.screenHeightDp * .42f).dp
    var expanded by remember(prompt.id, version) { mutableStateOf(true) }
    val values = remember(prompt.id, version) { mutableStateMapOf<Pair<String, String>, String>() }
    val custom = remember(prompt.id, version) { mutableStateMapOf<Pair<String, String>, Boolean>() }
    val typed = remember(prompt.id, version) { mutableStateMapOf<Pair<String, String>, String>() }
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
            .heightIn(max = maxHeight)
            .clip(RoundedCornerShape(16.dp))
            .background(paint.card)
            .border(.9.dp, paint.orange.copy(.52f), RoundedCornerShape(16.dp))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().clickable { expanded = !expanded },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Glyph(RI.QuestionAnswer, paint.orange, 19)
            Label(
                "需要确认 %d 个问题".loc(questions.size),
                14,
                bold = true,
                modifier = Modifier.weight(1f),
            )
            Glyph(if (expanded) RI.ExpandLess else RI.ExpandMore, paint.sub, 20)
        }
        if (allQuestions.size > 1 && expanded) {
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                allQuestions.forEachIndexed { idx, r ->
                    Pill("问题组 %d".loc(idx + 1), r.id == prompt.id, paint.orange) {
                        onSelectQuestion(r.id)
                    }
                }
            }
        }
        if (expanded) {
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
                            "Q${index + 1}",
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
                        AnswerOption("自定义输入".loc, "", custom[key] == true) { custom[key] = true }
                    if (options.isEmpty() || custom[key] == true)
                        Input(
                            typed[key].orEmpty(),
                            { if (it.toByteArray().size <= 4000) typed[key] = it },
                            "输入你的答案".loc,
                            Modifier.fillMaxWidth(),
                            maxLines = 4,
                        )
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Solid("稍后回答".loc, Modifier.weight(1f), color = paint.sub, filled = false) {
                    expanded = false
                }
                Solid("提交".loc, Modifier.weight(1f), enabled = valid && room.ready) {
                    val result = Obj(answers.mapValues { JsonPrimitive(it.value) })
                    room.respond(prompt, "answer", result)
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
    val labels = mapOf("accept" to "仅本次允许".loc, "decline" to "拒绝".loc, "cancel" to "取消本轮".loc)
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
                decision == "cancel" -> "将中断当前轮次。".loc
                decision != "accept" -> "电脑不会执行此操作。".loc
                version != null -> "将写入所示改动，可能覆盖或删除电脑上的文件。".loc
                else -> prompt.str("command")
            }
        Confirm(
            "确认%s？".loc(labels[decision].orEmpty()),
            effect,
            "确认".loc,
            { decision = "" },
            decision != "accept",
        ) {
            room.respond(prompt, decision, patchVersion = version)
            decision = ""
        }
    }
}
