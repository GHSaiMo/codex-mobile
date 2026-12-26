package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.dp

/**
 * Starter tile specification for the 2×2 Draft Launchpad grid.
 * Uses strictly approved accent colors (Indigo, Orange, Blue, Teal — zero magenta/purple/pink).
 */
internal data class LaunchpadPromptTile(
    val id: String,
    val titleKey: String,
    val subtitleKey: String,
    val icon: ImageVector,
    val starterKey: String,
    val tintSelector: (Palette) -> Color,
) {
    companion object {
        val defaults: List<LaunchpadPromptTile> =
            listOf(
                LaunchpadPromptTile(
                    id = "review",
                    titleKey = "代码审查",
                    subtitleKey = "检查改动与潜在缺陷",
                    icon = RI.Checklist,
                    starterKey = "请帮我审查当前改动，重点关注边界条件、并发安全与潜在回归风险：\n",
                    tintSelector = { it.accent },
                ),
                LaunchpadPromptTile(
                    id = "debug",
                    titleKey = "定位修复",
                    subtitleKey = "排查报错并给最小修复",
                    icon = RI.Build,
                    starterKey = "请帮我排查以下问题，定位根因并给出最小可验证的修复方案：\n",
                    tintSelector = { it.orange },
                ),
                LaunchpadPromptTile(
                    id = "architecture",
                    titleKey = "架构拆解",
                    subtitleKey = "梳理模块边界与调用链",
                    icon = RI.Layers,
                    starterKey = "请帮我梳理这部分代码的模块边界、核心数据流与关键调用链：\n",
                    tintSelector = { it.blue },
                ),
                LaunchpadPromptTile(
                    id = "qa",
                    titleKey = "快速问答",
                    subtitleKey = "方案对比与底层权衡",
                    icon = RI.AutoAwesome,
                    starterKey = "请对比以下方案的底层权衡、适用前提与主要风险：\n",
                    tintSelector = { it.teal },
                ),
            )
    }
}

/**
 * Prepends [starter] to [currentDraft] idempotently so tapping the same launchpad tile twice
 * never duplicates the prompt prefix.
 */
internal fun applyLaunchpadStarter(currentDraft: String, starter: String): String {
    if (currentDraft.trim().isEmpty()) return starter
    if (currentDraft.startsWith(starter)) return currentDraft
    return starter + currentDraft
}

/**
 * Draft Conversation Launchpad matching Modex iOS `NewConversationSheet.swift`:
 * 1. Top in-place workspace switcher pill calling `s.switchDraftProject(projectId)` while
 *    preserving unsent draft text, quotes, photos, skills, model, speed, and mode.
 * 2. Optional 2×2 quick-start prompt grid honoring `s.prefs.launchpad`.
 */
@Composable
fun DraftLaunchpad(
    s: Session,
    room: Room,
    modifier: Modifier = Modifier,
) {
    val p = s.prefs
    val haptic = LocalHapticFeedback.current
    val focus = LocalFocusManager.current
    val currentProjectId = room.row.str("project")
    val isIndependent = currentProjectId.isEmpty()
    val availableProjects =
        remember(s.snapshot.projects, s.revision) {
            projectRows(s).filter { it.id.isNotEmpty() && !it.flag("unavailable") }
        }
    val workspaceTitle =
        if (isIndependent) "独立会话".loc else s.snapshot.projectName(currentProjectId)
    val currentRemark =
        if (isIndependent) null else WorkspaceAliasStore.alias(p, currentProjectId)
    val showLaunchpad = p.launchpad
    var switcherOpen by remember { mutableStateOf(false) }

    fun selectWorkspace(projectId: String) {
        switcherOpen = false
        if (p.bool("haptic", true)) {
            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        }
        if (projectId.isNotEmpty()) {
            p.lastProjectId = projectId
        }
        s.switchDraftProject(projectId)
    }

    Column(
        modifier =
            modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .clickable(
                    interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                    indication = null,
                ) {
                    focus.clearFocus()
                }
                .padding(horizontal = 16.dp, vertical = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        // 1. In-place Workspace Switcher Pill
        Box {
            Row(
                modifier =
                    Modifier.clip(CircleShape)
                        .background(paint.card)
                        .border(0.9.dp, paint.accent.copy(alpha = 0.28f), CircleShape)
                        .clickable(enabled = !s.busy && !room.importing) { switcherOpen = true }
                        .padding(horizontal = 13.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                Glyph(
                    if (isIndependent) RI.Forum else RI.Folder,
                    paint.accent,
                    15,
                )
                Column(modifier = Modifier.widthIn(max = 220.dp)) {
                    Label(
                        workspaceTitle,
                        14,
                        paint.ink,
                        bold = true,
                        lines = 1,
                        mono = !isIndependent,
                    )
                    if (!currentRemark.isNullOrBlank()) {
                        Label(currentRemark, 11, paint.sub, lines = 1)
                    }
                }
                Glyph(RI.UnfoldMore, paint.muted, 15, "切换目标工作区".loc)
            }

            DropdownMenu(
                expanded = switcherOpen,
                onDismissRequest = { switcherOpen = false },
                modifier = Modifier.heightIn(max = 360.dp),
                containerColor = paint.card,
            ) {
                DropdownMenuItem(
                    text = { Label("独立会话".loc, 14, bold = isIndependent, lines = 1) },
                    leadingIcon = {
                        Glyph(
                            if (isIndependent) RI.Check else RI.Forum,
                            if (isIndependent) paint.accent else paint.sub,
                            18,
                        )
                    },
                    onClick = { selectWorkspace("") },
                )
                if (availableProjects.isNotEmpty()) {
                    DividerLine()
                    availableProjects.forEach { proj ->
                        val isCurrent = proj.id == currentProjectId
                        val remark = WorkspaceAliasStore.alias(p, proj.id)
                        val rowTitle =
                            if (remark != null) "${proj.label} · $remark" else proj.label
                        DropdownMenuItem(
                            text = { Label(rowTitle, 14, bold = isCurrent, lines = 1) },
                            leadingIcon = {
                                Glyph(
                                    if (isCurrent) RI.Check else RI.Folder,
                                    if (isCurrent) paint.accent else paint.sub,
                                    18,
                                )
                            },
                            onClick = { selectWorkspace(proj.id) },
                        )
                    }
                }
            }
        }

        // 2. 2×2 Quick-Start Launchpad Grid (or minimal workspace view when disabled)
        if (showLaunchpad) {
            Column(
                modifier = Modifier.widthIn(max = 460.dp).fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Label(
                        if (isIndependent) "开始一段新对话".loc
                        else "在「%s」开始新会话".loc(workspaceTitle),
                        18,
                        paint.ink,
                        bold = true,
                        lines = 2,
                        center = true,
                    )
                    Label(
                        "选择下方快捷起点，或直接在底部输入需求".loc,
                        13,
                        paint.sub,
                        center = true,
                    )
                }

                val tiles = LaunchpadPromptTile.defaults
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    tiles.chunked(2).forEach { rowTiles ->
                        Row(
                            modifier = Modifier.fillMaxWidth().height(IntrinsicSize.Min),
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            rowTiles.forEach { tile ->
                                val tint = tile.tintSelector(paint)
                                Column(
                                    modifier =
                                        Modifier.weight(1f)
                                            .fillMaxHeight()
                                            .heightIn(min = 98.dp)
                                            .clip(RoundedCornerShape(14.dp))
                                            .background(paint.card)
                                            .border(
                                                0.7.dp,
                                                paint.line,
                                                RoundedCornerShape(14.dp),
                                            )
                                            .clickable(enabled = !s.busy) {
                                                if (p.bool("haptic", true)) {
                                                    haptic.performHapticFeedback(
                                                        HapticFeedbackType.LongPress
                                                    )
                                                }
                                                room.draft =
                                                    applyLaunchpadStarter(
                                                        room.draft,
                                                        tile.starterKey.loc,
                                                    )
                                            }
                                            .padding(12.dp),
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Box(
                                        Modifier.size(32.dp)
                                            .clip(RoundedCornerShape(9.dp))
                                            .background(tint.copy(alpha = 0.14f)),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Glyph(tile.icon, tint, 16)
                                    }
                                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Label(tile.titleKey.loc, 14, paint.ink, bold = true, lines = 1)
                                        Label(tile.subtitleKey.loc, 12, paint.sub, lines = 2)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            Column(
                modifier = Modifier.padding(top = 36.dp, start = 16.dp, end = 16.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Glyph(if (isIndependent) RI.Forum else RI.Folder, paint.accent, 34)
                Label(workspaceTitle, 19, paint.ink, bold = true, lines = 2, center = true)
                Label(
                    if (isIndependent) "不关联任何工作区".loc
                    else currentRemark ?: "在此工作区开始新会话".loc,
                    14,
                    paint.sub,
                    center = true,
                )
            }
        }
    }
}
