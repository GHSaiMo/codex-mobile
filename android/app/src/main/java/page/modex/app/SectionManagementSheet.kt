package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Label
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** Strips CR/LF and outer whitespace for Codex section / thread / project names. */
internal fun sanitizeSingleLineTitle(raw: String): String =
    raw.replace(Regex("[\\r\\n]+"), " ").trim()

/**
 * Custom Codex Section Manager aligned with Modex iOS `SectionManagementSheet`:
 * supports `createSection`, `updateSection`, and `deleteSection` synchronized with desktop Codex.
 */
@Composable
fun SectionManagementSheet(
    s: Session,
    counts: Map<String, Int>,
    onRefresh: suspend () -> Unit,
    dismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val customSections =
        remember(s.snapshot.sections) {
            s.snapshot.sections.filter { it.id != PINNED_SECTION_ID }
        }

    var busy by remember { mutableStateOf(false) }
    var showCreate by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<ThreadSection?>(null) }
    var deleting by remember { mutableStateOf<ThreadSection?>(null) }

    fun runSectionOp(block: suspend () -> Unit) {
        if (busy || !s.access.full) return
        busy = true
        scope.launch {
            try {
                block()
                s.mobile.refresh(true)
                onRefresh()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                s.notify(e.notice().loc)
            } finally {
                busy = false
            }
        }
    }

    Sheet(
        title = "管理分区".loc,
        dismiss = { if (!busy) dismiss() },
        trailing = {
            TextButton(onClick = dismiss, enabled = !busy) {
                Label("完成".loc, 15, paint.accent, bold = true)
            }
        },
    ) {
        ScrollBody {
            Heading("自定义分区（与 Codex 桌面端同步）".loc)
            Panel {
                if (customSections.isEmpty()) {
                    EmptyView(
                        text = "暂无自定义分区".loc,
                        detail = "在 Codex 桌面端或此处创建分区后，可将对话归类并双向同步。".loc,
                        icon = RI.ViewAgenda,
                    )
                } else {
                    customSections.forEachIndexed { idx, sec ->
                        if (idx > 0) DividerLine(16)
                        val tint = paint.sectionTint(sec.color)
                        val count = counts[sec.id] ?: 0
                        var rowMenu by remember(sec.id) { mutableStateOf(false) }
                        Row(
                            Modifier.fillMaxWidth()
                                .heightIn(min = 50.dp)
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Glyph(Icons.AutoMirrored.Rounded.Label, tint, 18)
                            Label(
                                sec.name,
                                15,
                                paint.ink,
                                bold = true,
                                lines = 1,
                                modifier = Modifier.weight(1f),
                            )
                            if (count > 0) {
                                Label(
                                    count.toString(),
                                    12,
                                    paint.sub,
                                    bold = true,
                                    modifier =
                                        Modifier.clip(CircleShape)
                                            .background(paint.soft)
                                            .padding(horizontal = 7.dp, vertical = 2.dp),
                                )
                            }
                            Box {
                                Box(
                                    Modifier.size(32.dp)
                                        .clip(CircleShape)
                                        .clickable(enabled = !busy && s.access.full) {
                                            rowMenu = true
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Glyph(RI.MoreHoriz, paint.muted, 18, "分区操作".loc)
                                }
                                DropdownMenu(
                                    expanded = rowMenu,
                                    onDismissRequest = { rowMenu = false },
                                    containerColor = paint.card,
                                ) {
                                    MenuEntry("重命名分区".loc, RI.DriveFileRenameOutline) {
                                        rowMenu = false
                                        renaming = sec
                                    }
                                    MenuEntry("删除分区".loc, RI.Delete, danger = true) {
                                        rowMenu = false
                                        deleting = sec
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Foot("内置「置顶」分区不可删除；删除自定义分区不会删除其中的会话。".loc)

            if (s.access.full) {
                Panel {
                    Line(
                        text = "新建分区".loc,
                        icon = RI.AddCircle,
                        tint = paint.accent,
                        end = { if (busy) Busy() },
                    ) {
                        if (!busy) showCreate = true
                    }
                }
            }
        }
    }

    if (showCreate) {
        EditDialog(
            title = "新建分区".loc,
            old = "",
            prompt = "输入分区名称".loc,
            dismiss = { showCreate = false },
            max = 64,
        ) { rawName ->
            showCreate = false
            val clean = sanitizeSingleLineTitle(rawName)
            if (clean.isNotEmpty()) {
                runSectionOp {
                    s.postDirect(action("createSection", "text" to clean))
                }
            }
        }
    }

    renaming?.let { target ->
        EditDialog(
            title = "重命名分区".loc,
            old = target.name,
            prompt = "输入新名称".loc,
            dismiss = { renaming = null },
            max = 64,
        ) { rawName ->
            renaming = null
            val clean = sanitizeSingleLineTitle(rawName)
            if (clean.isNotEmpty() && clean != target.name) {
                runSectionOp {
                    s.postDirect(
                        action("updateSection", "text" to clean, "entry" to target.id)
                    )
                }
            }
        }
    }

    deleting?.let { target ->
        Confirm(
            title = "确定删除分区「%s」吗？".loc(target.name),
            body = "分区内的会话不会被删除，只会变为未分区状态。".loc,
            accept = "删除分区".loc,
            cancel = { deleting = null },
            danger = true,
        ) {
            deleting = null
            runSectionOp {
                s.postDirect(action("deleteSection", "entry" to target.id))
            }
        }
    }
}
