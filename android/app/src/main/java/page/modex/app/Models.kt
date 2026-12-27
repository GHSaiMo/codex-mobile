package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.*

fun speedName(tier: String) =
    when (tier) {
        "priority" -> "快速".loc
        "ultrafast" -> "超快速".loc
        "default" -> "标准".loc
        else -> "默认".loc
    }

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ModelsSheet(
    s: Session,
    title: String,
    current: Choice?,
    dismiss: () -> Unit,
    pick: ((Choice) -> Unit)?,
) {
    var q by remember { mutableStateOf("") }
    var opened by remember { mutableStateOf(setOfNotNull(current?.model)) }
    val filtered =
        remember(s.models, q) {
            val clean = q.trim()
            if (clean.isEmpty()) s.models
            else
                s.models.filter {
                    it.label.contains(clean, true) ||
                        it.id.contains(clean, true) ||
                        it.str("detail").contains(clean, true)
                }
        }
    Sheet(title, dismiss) {
        Input(
            q,
            { q = it },
            "搜索模型名称或描述".loc,
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
            search = true,
            background = paint.card,
        )
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Label("桌面模型列表 · %d".loc(filtered.size), 13, paint.sub, bold = true, modifier = Modifier.weight(1f))
            if (current != null) {
                Pill(current.label, color = paint.accent)
            }
        }
        if (s.models.isEmpty()) {
            val error = s.modelProblem
            if (error == null) Busy()
            else EmptyView("暂时没有可用模型".loc, error, RI.CloudOff) { s.updateLibrary(true) }
        }
        LazyColumn(
            Modifier.weight(1f).padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            contentPadding = PaddingValues(top = 4.dp, bottom = 24.dp),
        ) {
            items(filtered, key = { it.id }) { model ->
                val open = model.id in opened || q.isNotBlank()
                val isCurrentModel = current?.model == model.id
                Panel {
                    Line(
                        model.label,
                        if (isCurrentModel) "当前".loc else if (model.flag("enabled")) "默认".loc else "",
                        sub = model.str("detail"),
                        detailTint = if (isCurrentModel) paint.accent else paint.sub,
                        end = { Glyph(if (open) RI.ExpandLess else RI.ExpandMore, paint.sub) },
                    ) {
                        opened = if (model.id in opened) opened - model.id else opened + model.id
                    }
                    if (open) {
                        DividerLine(16)
                        if (pick == null) {
                            SelectionContainer {
                                Label(model.id, 13, mono = true, modifier = Modifier.padding(16.dp))
                            }
                            DividerLine(16)
                            Line(
                                "输入".loc,
                                when (model.str("images")) {
                                    "true" -> "文本、图片".loc
                                    "false" -> "文本".loc
                                    else -> "未报告".loc
                                },
                            )
                        }
                        Heading("推理强度".loc)
                        if (pick != null) {
                            FlowRow(
                                Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                model.variants().forEach { choice ->
                                    val selected = current == choice
                                    val preferredTag = if (choice == model.preferred()) " · " + "默认".loc else ""
                                    Pill(
                                        effortName(choice.effort) + preferredTag,
                                        selected = selected,
                                        icon = if (selected) RI.Check else null,
                                    ) {
                                        pick(choice)
                                    }
                                }
                            }
                        } else {
                            model.variants().forEach { choice ->
                                Line(
                                    effortName(choice.effort),
                                    if (choice == model.preferred()) "模型默认".loc else "",
                                    end = { if (current == choice) Glyph(RI.Check) },
                                )
                            }
                        }
                        if (model.strings("speeds").isNotEmpty()) {
                            DividerLine(16)
                            val speeds =
                                (listOf("default") + model.strings("speeds"))
                                    .filter { it in listOf("default", "priority", "ultrafast") }
                                    .distinct()
                            Line("单轮速度".loc, speeds.joinToString("、") { speedName(it) })
                        }
                    }
                }
            }
            if (filtered.isEmpty() && q.isNotEmpty()) item { EmptyView("没有匹配的模型".loc) }
        }
    }
}
