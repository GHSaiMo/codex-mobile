package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.*

fun speedName(tier: String) =
    when (tier) {
        "priority" -> "快速"
        "ultrafast" -> "超快速"
        "default" -> "标准"
        else -> "默认"
    }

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
        s.models.filter {
            it.label.contains(q, true) ||
                it.id.contains(q, true) ||
                it.str("detail").contains(q, true)
        }
    Sheet(title, dismiss) {
        Heading("桌面模型列表 · ${s.models.size}")
        if (s.models.isEmpty()) {
            val error = s.modelProblem
            if (error == null) Busy()
            else EmptyView("暂时没有可用模型", error, RI.CloudOff) { s.updateLibrary(true) }
        }
        LazyColumn(
            Modifier.weight(1f).padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            items(filtered, key = { it.id }) { model ->
                val open = model.id in opened
                Panel {
                    Line(
                        model.label,
                        if (model.flag("enabled")) "默认" else "",
                        sub = model.str("detail"),
                        end = { Glyph(if (open) RI.ExpandLess else RI.ExpandMore, paint.sub) },
                    ) {
                        opened = if (open) opened - model.id else opened + model.id
                    }
                    if (open) {
                        DividerLine(16)
                        if (pick == null) {
                            SelectionContainer {
                                Label(model.id, 13, mono = true, modifier = Modifier.padding(16.dp))
                            }
                            DividerLine(16)
                            Line(
                                "输入",
                                when (model.str("images")) {
                                    "true" -> "文本、图片"
                                    "false" -> "文本"
                                    else -> "未报告"
                                },
                            )
                        }
                        Heading("推理强度")
                        model.variants().forEach { choice ->
                            Line(
                                effortName(choice.effort),
                                if (choice == model.preferred()) "模型默认" else "",
                                end = { if (current == choice) Glyph(RI.Check) },
                                click = pick?.let { { it(choice) } },
                            )
                        }
                        if (model.strings("speeds").isNotEmpty()) {
                            DividerLine(16)
                            val speeds =
                                (listOf("default") + model.strings("speeds"))
                                    .filter { it in listOf("default", "priority", "ultrafast") }
                                    .distinct()
                            Line("单轮速度", speeds.joinToString("、") { speedName(it) })
                        }
                    }
                }
            }
            if (filtered.isEmpty() && q.isNotEmpty()) item { EmptyView("没有匹配的模型") }
        }
        Input(
            q,
            { q = it },
            "搜索模型名称或描述",
            Modifier.fillMaxWidth().padding(15.dp),
            search = true,
            background = paint.card,
        )
    }
}
