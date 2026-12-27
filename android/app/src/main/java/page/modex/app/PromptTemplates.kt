package page.modex.app

import android.content.Context
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import androidx.core.content.edit
import java.util.UUID
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonArray

data class LocalPromptTemplate(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val prompt: String,
    val iconKey: String = "star",
) {
    fun toObj(): Obj =
        fields("id" to id, "title" to title, "prompt" to prompt, "iconKey" to iconKey)

    companion object {
        fun fromObj(o: Obj): LocalPromptTemplate? {
            val title = o.str("title").trim()
            val prompt = o.str("prompt").trim()
            if (title.isEmpty() || prompt.isEmpty()) return null
            return LocalPromptTemplate(
                id = o.id.ifBlank { UUID.randomUUID().toString() },
                title = title,
                prompt = prompt,
                iconKey = o.str("iconKey").ifBlank { "star" },
            )
        }

        fun defaults(): List<LocalPromptTemplate> =
            listOf(
                LocalPromptTemplate(
                    id = "default_review",
                    title = "代码审查".loc,
                    prompt = "请审查本次改动，重点检查边界条件、并发安全、性能隐患与潜在回归，按严重程度列出。".loc,
                    iconKey = "shield",
                ),
                LocalPromptTemplate(
                    id = "default_explain",
                    title = "解释原理".loc,
                    prompt = "请从第一性原理拆解这段实现的核心逻辑、数据流与关键取舍，并举例说明。".loc,
                    iconKey = "bulb",
                ),
                LocalPromptTemplate(
                    id = "default_test",
                    title = "编写单测".loc,
                    prompt = "请为相关逻辑补充高覆盖率单元测试，覆盖正常路径、边界输入与异常分支。".loc,
                    iconKey = "science",
                ),
                LocalPromptTemplate(
                    id = "default_summary",
                    title = "总结改动".loc,
                    prompt = "请用简洁条目总结目前为止的关键改动、验证结果与遗留风险。".loc,
                    iconKey = "list",
                ),
            )
    }
}

object PromptTemplateStore {
    private const val PREF_NAME = "modex_prompt_templates_v1"
    private const val KEY_LIST = "templates_json"

    fun load(context: Context): List<LocalPromptTemplate> {
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_LIST, null) ?: return LocalPromptTemplate.defaults()
        return runCatching {
                Json.parseToJsonElement(raw).jsonArray.rows().mapNotNull(LocalPromptTemplate::fromObj)
            }
            .getOrNull()
            ?: LocalPromptTemplate.defaults()
    }

    fun save(context: Context, list: List<LocalPromptTemplate>) {
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        val encoded = JsonArray(list.map { it.toObj() }).toString()
        prefs.edit { putString(KEY_LIST, encoded) }
    }

    fun iconFor(key: String): ImageVector =
        when (key) {
            "shield" -> RI.VerifiedUser
            "bulb" -> RI.Lightbulb
            "science" -> RI.Science
            "list" -> RI.Checklist
            "code" -> RI.Code
            "bolt" -> RI.Bolt
            else -> RI.AutoAwesome
        }
}

@Composable
fun PromptTemplatesSheet(
    onPick: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val ctx = LocalContext.current
    var templates by remember { mutableStateOf(PromptTemplateStore.load(ctx)) }
    var editing by remember { mutableStateOf<LocalPromptTemplate?>(null) }
    var creating by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<LocalPromptTemplate?>(null) }

    fun persist(next: List<LocalPromptTemplate>) {
        templates = next
        PromptTemplateStore.save(ctx, next)
    }

    Sheet(
        "提示词模板".loc,
        onDismiss,
        trailing = {
            RoundButton(RI.Add, "新建模板".loc, paint.accent, 36) { creating = true }
        },
    ) {
        if (templates.isEmpty()) {
            EmptyView(
                "暂无提示词模板".loc,
                "点击右上角新建常用提示词，一键插入输入框。".loc,
                RI.AutoAwesome,
            )
            Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                Solid("恢复默认模板".loc, Modifier.fillMaxWidth(), filled = false) {
                    persist(LocalPromptTemplate.defaults())
                }
            }
        } else {
            LazyColumn(
                Modifier.fillMaxSize().padding(horizontal = 16.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
                contentPadding = PaddingValues(bottom = 24.dp),
            ) {
                items(templates, key = { it.id }) { tpl ->
                    Panel {
                        Column(
                            Modifier.fillMaxWidth()
                                .clickable {
                                    onPick(tpl.prompt)
                                    onDismiss()
                                }
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Box(
                                    Modifier.size(28.dp)
                                        .clip(CircleShape)
                                        .background(paint.accent.copy(0.12f)),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Glyph(PromptTemplateStore.iconFor(tpl.iconKey), paint.accent, 16)
                                }
                                Label(tpl.title, 15, bold = true, modifier = Modifier.weight(1f), lines = 1)
                                IconButton(
                                    onClick = { editing = tpl },
                                    modifier = Modifier.size(30.dp),
                                ) {
                                    Glyph(RI.Edit, paint.sub, 16, "编辑".loc)
                                }
                                IconButton(
                                    onClick = { deleting = tpl },
                                    modifier = Modifier.size(30.dp),
                                ) {
                                    Glyph(RI.DeleteOutline, paint.red.copy(0.85f), 16, "删除".loc)
                                }
                            }
                            Label(tpl.prompt, 13, paint.sub, lines = 3)
                        }
                    }
                }
            }
        }
    }

    if (creating) {
        PromptTemplateEditorDialog(
            title = "新建提示词模板".loc,
            initialTitle = "",
            initialPrompt = "",
            onDismiss = { creating = false },
            onSave = { t, p ->
                persist(listOf(LocalPromptTemplate(title = t, prompt = p)) + templates)
                creating = false
            },
        )
    }

    editing?.let { target ->
        PromptTemplateEditorDialog(
            title = "编辑提示词模板".loc,
            initialTitle = target.title,
            initialPrompt = target.prompt,
            onDismiss = { editing = null },
            onSave = { t, p ->
                persist(templates.map { if (it.id == target.id) it.copy(title = t, prompt = p) else it })
                editing = null
            },
        )
    }

    deleting?.let { target ->
        Confirm(
            "删除此模板？".loc,
            target.title,
            "删除".loc,
            { deleting = null },
            danger = true,
        ) {
            persist(templates.filterNot { it.id == target.id })
            deleting = null
        }
    }
}

@Composable
private fun PromptTemplateEditorDialog(
    title: String,
    initialTitle: String,
    initialPrompt: String,
    onDismiss: () -> Unit,
    onSave: (String, String) -> Unit,
) {
    var name by remember { mutableStateOf(initialTitle) }
    var prompt by remember { mutableStateOf(initialPrompt) }
    val valid = name.trim().isNotEmpty() && prompt.trim().isNotEmpty()
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Label(title, 18, bold = true) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Input(
                    name,
                    { if (it.length <= 40) name = it },
                    "模板标题（如：代码审查）".loc,
                    Modifier.fillMaxWidth(),
                )
                Input(
                    prompt,
                    { if (it.length <= 4000) prompt = it },
                    "提示词内容…".loc,
                    Modifier.fillMaxWidth(),
                    maxLines = 6,
                )
            }
        },
        confirmButton = {
            TextButton(enabled = valid, onClick = { onSave(name.trim(), prompt.trim()) }) {
                Text("保存".loc)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消".loc) } },
    )
}
