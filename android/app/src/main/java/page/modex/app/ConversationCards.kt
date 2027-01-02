package page.modex.app

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.keyframes
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.Label
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.unit.*
import java.security.MessageDigest
import java.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * Local bounded SHA-256 cache of forked/branch conversation fingerprints learned on open,
 * avoiding plaintext title or ID exposure in preferences (matches iOS `BranchHints`).
 */
object BranchHints {
    fun digest(text: String): String {
        val hash = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
        return Base64.getEncoder().encodeToString(hash)
    }

    private fun key(deviceId: String): String = "branches-" + digest(deviceId)

    fun list(prefs: Preferences, deviceId: String): Set<String> =
        prefs.list(key(deviceId)).toSet()

    fun contains(prefs: Preferences, deviceId: String, threadId: String): Boolean {
        if (threadId.isBlank()) return false
        return digest(threadId) in list(prefs, deviceId)
    }

    fun record(prefs: Preferences, deviceId: String, threadId: String) {
        if (deviceId.isBlank() || threadId.isBlank()) return
        val storageKey = key(deviceId)
        val fp = digest(threadId)
        val previous = prefs.list(storageKey)
        if (previous.firstOrNull() == fp) return
        val next = (listOf(fp) + previous.filter { it != fp }).take(256)
        prefs.save(storageKey, next)
    }
}

/**
 * Local-only workspace remark aliases stored under SHA-256 hashed project keys
 * (zero host path exposure, matches iOS `WorkspaceAliasStore`).
 */
object WorkspaceAliasStore {
    private fun storageKey(projectId: String): String =
        "home.workspaceAlias." + BranchHints.digest(projectId)

    fun alias(prefs: Preferences, projectId: String): String? {
        if (projectId.isBlank()) return null
        return prefs.text(storageKey(projectId)).trim().takeIf { it.isNotEmpty() }
    }

    fun setAlias(prefs: Preferences, projectId: String, value: String?) {
        if (projectId.isBlank()) return
        val clean = sanitizeSingleLineTitle(value.orEmpty()).take(40)
        prefs.set(storageKey(projectId), clean)
    }
}

/** Formats raw Codex model IDs into concise human labels (e.g. `gpt-5.3-codex` -> `GPT-5.3-Codex`). */
internal fun formatModelLabel(raw: String?): String? {
    val clean = raw?.trim().orEmpty()
    if (clean.isEmpty()) return null
    val prefixFixed = clean.replaceFirst(Regex("^gpt-", RegexOption.IGNORE_CASE), "GPT-")
    val tokens = prefixFixed.split('-')
    return tokens
        .mapIndexed { idx, part ->
            when (part.lowercase()) {
                "gpt" -> "GPT"
                "codex" -> "Codex"
                "mini" -> "Mini"
                "pro" -> "Pro"
                "max" -> "Max"
                "nano" -> "Nano"
                "spark" -> "Spark"
                "turbo" -> "Turbo"
                "latest" -> if (idx == tokens.lastIndex && tokens.size > 1) "" else part
                else -> part
            }
        }
        .filter { it.isNotEmpty() }
        .joinToString("-")
}

/**
 * Holds lightweight optimistic pin & custom-section overrides for the current Home view so
 * native Codex `pinThread` / `unpinThread` / `moveSection` feel instantaneous with rollback.
 */
internal class HomeOptimisticState {
    var pins by mutableStateOf<Map<String, Boolean>>(emptyMap())
    var sections by mutableStateOf<Map<String, String>>(emptyMap())

    fun isPinned(row: Obj, s: Session): Boolean {
        if (s.snapshot.hasSections && s.access.full) {
            pins[row.id]?.let { return it }
            return row.pinned
        }
        return row.id in s.prefs.list(s.key("pin"))
    }

    fun effectiveSectionId(row: Obj): String? {
        sections[row.id]?.let { return it.ifBlank { null } }
        return row.sectionId
    }

    fun clearFor(threadId: String) {
        pins = pins - threadId
        sections = sections - threadId
    }

    fun clearAll() {
        pins = emptyMap()
        sections = emptyMap()
    }
}

@Composable
fun MenuEntry(text: String, icon: ImageVector, danger: Boolean = false, action: () -> Unit) {
    DropdownMenuItem(
        text = { Label(text, 15, if (danger) paint.red else paint.ink) },
        leadingIcon = { Glyph(icon, if (danger) paint.red else paint.blue) },
        onClick = action,
    )
}

internal fun projectKey(id: String) = id.ifEmpty { "_independent" }

fun projectRows(s: Session): List<Obj> {
    val top = s.prefs.list(s.key("pinnedProjects"))
    val order = s.prefs.list(s.key("projectOrder"))
    val entries =
        listOf(fields("id" to "", "name" to "独立会话".loc)) +
            s.snapshot.projects.filter { it.id.isNotEmpty() }
    return entries
        .distinctBy { it.id }
        .sortedWith(
            compareByDescending<Obj> { projectKey(it.id) in top }
                .thenBy { order.indexOf(projectKey(it.id)).takeIf { i -> i >= 0 } ?: Int.MAX_VALUE }
        )
}

/** Animated blinking `>_` terminal indicator ported from MGY Android `StatusBadge.kt`. */
@Composable
internal fun TerminalRunningIndicator(
    color: Color,
    size: Dp = 11.5.dp,
    modifier: Modifier = Modifier,
) {
    val transition = rememberInfiniteTransition(label = "terminalCaretBlink")
    val caretAlpha by
        transition.animateFloat(
            initialValue = 1f,
            targetValue = 0f,
            animationSpec =
                infiniteRepeatable(
                    animation =
                        keyframes {
                            durationMillis = 1050
                            1f at 0
                            1f at 577
                            0f at 578
                            0f at 1050
                        },
                    repeatMode = RepeatMode.Restart,
                ),
            label = "caretAlpha",
        )
    val promptPath = remember { Path() }
    Canvas(modifier = modifier.size(size)) {
        val scale = this.size.width / 16f
        val stroke = Stroke(width = 1.4f * scale, cap = StrokeCap.Round, join = StrokeJoin.Round)
        promptPath.reset()
        promptPath.moveTo(3.7f * scale, 5.2f * scale)
        promptPath.lineTo(6.7f * scale, 8.0f * scale)
        promptPath.lineTo(3.7f * scale, 10.8f * scale)
        drawPath(promptPath, color = color, style = stroke)
        if (caretAlpha > 0.05f) {
            drawLine(
                color = color.copy(alpha = caretAlpha),
                start = Offset(8.3f * scale, 10.8f * scale),
                end = Offset(12.3f * scale, 10.8f * scale),
                strokeWidth = stroke.width,
                cap = StrokeCap.Round,
            )
        }
    }
}

/**
 * Trailing dual-ring blue unread halo dot (16.dp container, 14.dp 16% blue aura + breathing halo +
 * 6.dp solid blue core dot), independent of `pinned` state (matches MGY & Modex iOS).
 */
@Composable
internal fun UnreadHaloDot(modifier: Modifier = Modifier) {
    val blue = paint.blue
    val transition = rememberInfiniteTransition(label = "unreadHaloPulse")
    val pulseScale by
        transition.animateFloat(
            initialValue = 1.0f,
            targetValue = 1.45f,
            animationSpec =
                infiniteRepeatable(
                    animation = tween(1400, easing = FastOutSlowInEasing),
                    repeatMode = RepeatMode.Restart,
                ),
            label = "pulseScale",
        )
    val pulseAlpha by
        transition.animateFloat(
            initialValue = 0.28f,
            targetValue = 0.02f,
            animationSpec =
                infiniteRepeatable(
                    animation = tween(1400, easing = FastOutSlowInEasing),
                    repeatMode = RepeatMode.Restart,
                ),
            label = "pulseAlpha",
        )
    Canvas(modifier = modifier.size(16.dp)) {
        drawCircle(color = blue.copy(alpha = pulseAlpha), radius = 6.5.dp.toPx() * pulseScale)
        drawCircle(color = blue.copy(alpha = 0.16f), radius = 7.dp.toPx())
        drawCircle(color = blue, radius = 3.dp.toPx())
    }
}

/**
 * Aggregated status summary badge for collapsed groups & 5-row overflow drawers:
 * Priority: attention (`待确认`) -> error (`异常`) -> running (spinner + count) -> unread (blue dot + count).
 */
@Composable
internal fun ConversationGroupSummaryBadge(chats: List<Obj>) {
    val attentionCount = chats.count { it.category() == "待处理" }
    val errorCount = chats.count { it.category() == "异常" }
    val runningCount = chats.count { it.category() == "运行中" }
    val unreadCount = chats.count { it.flag("unread") }

    when {
        attentionCount > 0 -> {
            Label(
                "待确认".loc,
                10,
                paint.blue,
                bold = true,
                lines = 1,
                modifier =
                    Modifier.clip(CircleShape)
                        .background(paint.blue.copy(alpha = 0.15f))
                        .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
        errorCount > 0 -> {
            Label(
                "异常".loc,
                10,
                paint.red,
                bold = true,
                lines = 1,
                modifier =
                    Modifier.clip(CircleShape)
                        .background(paint.red.copy(alpha = 0.15f))
                        .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
        runningCount > 0 -> {
            Row(
                Modifier.clip(CircleShape)
                    .background(paint.green.copy(alpha = 0.15f))
                    .padding(horizontal = 6.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                CircularProgressIndicator(
                    Modifier.size(9.dp),
                    color = paint.green,
                    strokeWidth = 1.4.dp,
                )
                Label(
                    if (runningCount > 1) runningCount.toString() else "运行中".loc,
                    10,
                    paint.green,
                    bold = true,
                    lines = 1,
                )
            }
        }
        unreadCount > 0 -> {
            Row(
                Modifier.clip(CircleShape)
                    .background(if (unreadCount > 1) paint.blue.copy(alpha = 0.12f) else Color.Transparent)
                    .padding(horizontal = if (unreadCount > 1) 6.dp else 3.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Box(Modifier.size(6.dp).clip(CircleShape).background(paint.blue))
                if (unreadCount > 1) {
                    Label(unreadCount.toString(), 10, paint.blue, bold = true, lines = 1)
                }
            }
        }
    }
}

/**
 * Stacked 2-layer overflow drawer capping project groups to 5 rows by default
 * (matches iOS `ConversationOverflowRow` & MGY `workspaceOverflowRow`).
 */
@Composable
internal fun ConversationOverflowRow(
    hiddenChats: List<Obj>,
    isExpanded: Boolean,
    toggle: () -> Unit,
) {
    val topLayerShape =
        RoundedCornerShape(topStart = 4.dp, topEnd = 4.dp, bottomStart = 11.dp, bottomEnd = 11.dp)
    val secondLayerShape =
        RoundedCornerShape(topStart = 0.dp, topEnd = 0.dp, bottomStart = 9.dp, bottomEnd = 9.dp)
    val hairline = paint.line.copy(alpha = 0.85f)

    if (isExpanded) {
        Row(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .background(paint.soft.copy(alpha = 0.72f))
                .border(0.7.dp, hairline, RoundedCornerShape(10.dp))
                .clickable(onClick = toggle)
                .padding(horizontal = 13.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(RI.ExpandLess, paint.sub, 15)
            Label("收起较早会话（默认显示前 5 条）".loc, 12, paint.sub, lines = 1)
        }
    } else {
        Column(Modifier.fillMaxWidth().clickable(onClick = toggle)) {
            Row(
                Modifier.fillMaxWidth()
                    .clip(topLayerShape)
                    .background(paint.card)
                    .border(0.7.dp, hairline, topLayerShape)
                    .padding(horizontal = 13.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                Glyph(RI.Layers, paint.sub, 14)
                Label(
                    "展开其余 %d 个会话".loc(hiddenChats.size),
                    12,
                    paint.ink.copy(alpha = 0.82f),
                    bold = true,
                    lines = 1,
                )
                ConversationGroupSummaryBadge(hiddenChats)
                Spacer(Modifier.weight(1f))
                Glyph(RI.ExpandMore, paint.muted, 15)
            }
            if (hiddenChats.size >= 2) {
                Box(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 10.dp)
                        .height(5.dp)
                        .clip(secondLayerShape)
                        .background(paint.soft.copy(alpha = 0.78f))
                        .border(0.6.dp, hairline.copy(alpha = 0.75f), secondLayerShape)
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun GroupLine(
    s: Session,
    id: String,
    rows: List<Obj>,
    project: Boolean,
    collapsed: Boolean,
    allGroupIds: List<String> = emptyList(),
    allCollapsed: Boolean = false,
    isHighlighted: Boolean = false,
    toggle: () -> Unit,
    toggleAll: (() -> Unit)? = null,
    filter: () -> Unit,
    onMovedFolder: ((String) -> Unit)? = null,
    onReorderProject: ((projectId: String, beforeProjectId: String) -> Unit)? = null,
    onRenameProject: ((projectId: String, currentName: String) -> Unit)? = null,
) {
    val haptic = LocalHapticFeedback.current
    var menu by remember { mutableStateOf(false) }
    val pinKey = s.key("pinnedProjects")
    val orderKey = s.key("projectOrder")
    val key = projectKey(id)
    val pinnedList = s.prefs.list(pinKey)
    val pinned = project && key in pinnedList
    val orderList = s.prefs.list(orderKey)
    val customizedOrder = orderList.isNotEmpty() || pinnedList.isNotEmpty()
    val projects = projectRows(s)
    val entry = projects.firstOrNull { it.id == id }
    val available = s.access.full && project && entry != null && !entry.flag("unavailable")
    val ids = projects.map { projectKey(it.id) }
    val realIds = projects.map { it.id }.filter { it.isNotEmpty() }
    val index = ids.indexOf(key)

    fun move(offset: Int) {
        val next = ids.toMutableList()
        if (index !in next.indices || (index + offset) !in next.indices) return
        val serverBeforeId: String? =
            if (s.access.full && id.isNotEmpty()) {
                val realIdx = realIds.indexOf(id)
                if (realIdx < 0) null
                else if (offset < 0 && realIdx > 0) realIds[realIdx - 1]
                else if (offset > 0 && realIdx + 1 < realIds.size) {
                    if (realIdx + 2 < realIds.size) realIds[realIdx + 2] else ""
                } else null
            } else null
        next.add(index + offset, next.removeAt(index))
        s.prefs.save(orderKey, next)
        if (s.prefs.bool("haptic", true)) {
            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        }
        menu = false
        onMovedFolder?.invoke(id)
        if (serverBeforeId != null) {
            onReorderProject?.invoke(id, serverBeforeId)
        }
    }

    val highlightBorder by
        animateColorAsState(
            targetValue = if (isHighlighted) paint.accent.copy(alpha = 0.72f) else Color.Transparent,
            animationSpec = tween(280),
            label = "groupHighlightBorder",
        )

    val headerIcon: ImageVector =
        if (!project) {
            when (id) {
                "待处理" -> RI.ErrorOutline
                "运行中" -> RI.Bolt
                "异常" -> RI.WarningAmber
                "未读" -> RI.MarkEmailUnread
                else -> RI.Adjust
            }
        } else if (id.isBlank()) RI.Forum else RI.Folder

    val headerIconTint: Color =
        if (!project) {
            when (id) {
                "待处理", "未读" -> paint.blue
                "运行中" -> paint.green
                "异常" -> paint.red
                else -> paint.sub
            }
        } else if (pinned) paint.orange else paint.accent

    val displayTitle = if (project) s.snapshot.projectName(id) else id.loc

    Box {
        Row(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(if (collapsed) paint.soft else paint.soft.copy(alpha = 0.65f))
                .border(1.4.dp, highlightBorder, RoundedCornerShape(12.dp))
                .combinedClickable(
                    onClick = toggle,
                    onLongClick = if (project || allGroupIds.size > 1) ({ menu = true }) else null,
                )
                .padding(horizontal = 9.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(if (collapsed) RI.ChevronRight else RI.ExpandMore, paint.sub, 16)
            Glyph(headerIcon, headerIconTint, 15)
            if (pinned) Glyph(RI.PushPin, paint.orange, 13)
            Label(
                displayTitle,
                14,
                bold = true,
                lines = 1,
                modifier = Modifier.weight(1f, fill = false),
            )
            Label(
                rows.size.toString(),
                11,
                paint.sub,
                bold = true,
                modifier =
                    Modifier.clip(CircleShape)
                        .background(paint.line.copy(alpha = 0.55f))
                        .padding(horizontal = 6.dp, vertical = 1.dp),
            )
            Spacer(Modifier.weight(0.1f))
            if (collapsed) ConversationGroupSummaryBadge(rows)
            if (available) {
                Box(
                    Modifier.size(28.dp)
                        .clip(CircleShape)
                        .background(paint.accent.copy(alpha = 0.10f))
                        .clickable {
                            if (id.isNotEmpty()) s.prefs.lastProjectId = id
                            s.draft(id)
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Glyph(RI.Add, paint.accent, 16, "在当前项目新建会话".loc)
                }
            }
        }
        DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
            if (project) {
                if (available) {
                    MenuEntry("在此工作区新建会话".loc, RI.AddComment) {
                        menu = false
                        if (id.isNotEmpty()) s.prefs.lastProjectId = id
                        s.draft(id)
                    }
                }
                MenuEntry("仅看此工作区".loc, RI.FilterList) {
                    menu = false
                    filter()
                }
                if (s.access.full && id.isNotEmpty()) {
                    MenuEntry("重命名项目".loc, RI.DriveFileRenameOutline) {
                        menu = false
                        onRenameProject?.invoke(id, displayTitle)
                    }
                }
                DividerLine()
                MenuEntry(if (pinned) "取消置顶工作区".loc else "置顶工作区".loc, RI.PushPin) {
                    s.prefs.toggle(pinKey, key)
                    menu = false
                }
                fun canMove(i: Int) = i in ids.indices && (ids[i] in pinnedList) == pinned
                if (index >= 0 && canMove(index - 1)) {
                    MenuEntry("上移工作区".loc, RI.ArrowUpward) { move(-1) }
                }
                if (index >= 0 && canMove(index + 1)) {
                    MenuEntry("下移工作区".loc, RI.ArrowDownward) { move(1) }
                }
                if (customizedOrder) {
                    MenuEntry("恢复默认顺序".loc, RI.RestartAlt) {
                        s.prefs.save(orderKey, emptyList())
                        s.prefs.save(pinKey, emptyList())
                        menu = false
                    }
                }
            }
            if (allGroupIds.size > 1 && toggleAll != null) {
                if (project) DividerLine()
                MenuEntry(
                    if (allCollapsed) "展开全部分组".loc else "折叠全部分组".loc,
                    if (allCollapsed) RI.UnfoldMore else RI.UnfoldLess,
                ) {
                    menu = false
                    toggleAll()
                }
            }
        }
    }
}

internal fun Snapshot.newChatTarget(filter: String?): String? =
    when {
        filter == null -> null
        filter.isEmpty() -> filter.takeUnless { projectsPartial }
        else -> projects.find { it.id == filter && !it.flag("unavailable") }?.id
    }

@Composable
internal fun MoveProjectSheet(
    s: Session,
    chat: Obj,
    dismiss: () -> Unit,
    onSelect: (String) -> Unit,
) {
    val currentProject = chat.str("project")
    val selectable =
        remember(s.snapshot.projects, s.revision) {
            projectRows(s).filter { it.id.isNotEmpty() && !it.flag("unavailable") }
        }
    Sheet("移至项目".loc, dismiss, full = false) {
        ScrollBody {
            if (currentProject.isNotEmpty()) {
                Panel {
                    Line(
                        text = "移出项目".loc,
                        sub = "转为不关联项目的独立会话".loc,
                        icon = RI.Forum,
                    ) {
                        dismiss()
                        onSelect("")
                    }
                }
            }
            Heading("选择目标项目".loc)
            Panel {
                if (selectable.isEmpty()) {
                    EmptyView("暂无可移入的项目".loc, icon = RI.FolderOpen)
                } else {
                    selectable.forEachIndexed { idx, target ->
                        if (idx > 0) DividerLine(16)
                        val isCurrent = target.id == currentProject
                        val remark = WorkspaceAliasStore.alias(s.prefs, target.id)
                        Line(
                            text = target.label,
                            sub = remark.orEmpty(),
                            icon = RI.Folder,
                            tint = if (isCurrent) paint.accent else paint.ink,
                            end = { if (isCurrent) Glyph(RI.Check, paint.accent, 18) },
                        ) {
                            dismiss()
                            if (!isCurrent) onSelect(target.id)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun MoveSectionSheet(
    s: Session,
    currentSectionId: String?,
    customSections: List<ThreadSection>,
    dismiss: () -> Unit,
    onMoveToSection: (String) -> Unit,
    onCreateNewSection: () -> Unit,
) {
    Sheet("移至分区".loc, dismiss, full = false) {
        ScrollBody {
            if (!currentSectionId.isNullOrBlank() && currentSectionId != PINNED_SECTION_ID) {
                Panel {
                    Line(
                        text = "移出当前分区".loc,
                        icon = RI.RemoveCircleOutline,
                        tint = paint.sub,
                    ) {
                        dismiss()
                        onMoveToSection("")
                    }
                }
            }
            if (customSections.isNotEmpty()) {
                Heading("自定义分区".loc)
                Panel {
                    customSections.forEachIndexed { idx, sec ->
                        if (idx > 0) DividerLine(16)
                        val isHere = sec.id == currentSectionId
                        val tint = paint.sectionTint(sec.color)
                        Line(
                            text = sec.name,
                            icon = Icons.AutoMirrored.Rounded.Label,
                            tint = if (isHere) tint else paint.ink,
                            end = { if (isHere) Glyph(RI.Check, tint, 18) },
                        ) {
                            dismiss()
                            if (!isHere) onMoveToSection(sec.id)
                        }
                    }
                }
            }
            Panel {
                Line(
                    text = "新建分区…".loc,
                    icon = RI.AddCircle,
                    tint = paint.accent,
                ) {
                    dismiss()
                    onCreateNewSection()
                }
            }
        }
    }
}

@Composable
private fun ProjectFilterIcon(icon: ImageVector, selected: Boolean, onClick: () -> Unit) {
    // Limit touch expansion to the 4 dp gap before the project name.
    val config = LocalViewConfiguration.current
    val iconConfig = remember(config) {
        object : ViewConfiguration by config {
            override val minimumTouchTargetSize = DpSize(22.dp, 26.dp)
        }
    }
    CompositionLocalProvider(LocalViewConfiguration provides iconConfig) {
        Glyph(
            icon,
            paint.muted,
            14,
            if (selected) "退出项目筛选".loc else "仅看此工作区".loc,
            Modifier.clickable(onClick = onClick),
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ConversationCard(
    s: Session,
    row: Obj,
    archived: Boolean,
    pinned: Boolean,
    tray: MutableState<String?>,
    projectFilter: String?,
    hideProjectTag: Boolean = false,
    sortOrder: String = "updated",
    section: ThreadSection? = null,
    effectiveSectionId: String? = row.sectionId,
    customSections: List<ThreadSection> = emptyList(),
    isBranch: Boolean = row.flag("fork"),
    isRecentlyReturned: Boolean = s.recentlyReturnedId == row.id,
    onTogglePin: (() -> Unit)? = null,
    onOptimisticRename: ((newTitle: String) -> Unit)? = null,
    onMoveSection: ((sectionId: String) -> Unit)? = null,
    onQuickCreateSectionAndMove: ((chat: Obj) -> Unit)? = null,
    onMutated: (() -> Unit)? = null,
    filter: (String?) -> Unit,
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    var menu by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf("") }

    val project = row.str("project")
    val title = s.optimisticTitleFor(row.id) ?: row.title
    val category = row.category()
    val badge = row.badge()
    val unread = row.flag("unread")
    val locked = !s.access.permits(row.id)
    val isSelected = !archived && s.chat?.id == row.id
    val hasServerSections = s.snapshot.hasSections

    val cardBg by
        animateColorAsState(
            targetValue =
                when {
                    isSelected -> paint.accent.copy(alpha = 0.13f)
                    isRecentlyReturned ->
                        if (paint.dark) Color(0xff27282e) else Color(0xfff1f3f9)
                    else -> paint.card
                },
            animationSpec = tween(320),
            label = "cardBgColor",
        )
    val cardBorder by
        animateColorAsState(
            targetValue =
                when {
                    isRecentlyReturned -> paint.accent.copy(alpha = 0.42f)
                    isSelected -> paint.accent.copy(alpha = 0.35f)
                    else -> paint.line.copy(alpha = 0.72f)
                },
            animationSpec = tween(320),
            label = "cardBorderColor",
        )

    fun triggerPinAction() {
        if (onTogglePin != null) {
            onTogglePin()
        } else {
            s.prefs.toggle(s.key("pin"), row.id)
        }
    }

    CardSwipe(
        id = row.id,
        archived = archived,
        canManage = s.access.full && !row.flag("active") && !s.busy,
        pinned = pinned,
        open = tray,
        hapticEnabled = s.prefs.bool("haptic", true),
        pin = { confirm = "pin" },
        archive = { confirm = if (archived) "unarchive" else "archive" },
        delete = { confirm = "delete" },
    ) { closeTray ->
        Box {
            Column(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(cardBg)
                    .border(
                        width = if (isRecentlyReturned) 1.dp else 0.65.dp,
                        color = cardBorder,
                        shape = RoundedCornerShape(14.dp),
                    )
                    .combinedClickable(
                        onClick = {
                            if (!closeTray()) {
                                if (archived) {
                                    s.openArchived(row)
                                } else {
                                    if (row.flag("fork") || row.str("forkParentId").isNotBlank()) {
                                        BranchHints.record(s.prefs, s.device.id, row.id)
                                    }
                                    if (unread && s.access.full) {
                                        s.markThreadRead(row.id, force = true)
                                    }
                                    s.open(row)
                                }
                            }
                        },
                        onLongClick = {
                            closeTray()
                            if (s.prefs.bool("haptic", true)) {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            }
                            menu = true
                        },
                    )
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                // Row 1: Leading icons + Title + Trailing statusAccessory / UnreadHaloDot + Locked
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (pinned && !archived) {
                        Glyph(RI.PushPin, paint.orange, 13, "已置顶".loc)
                    }
                    if (isBranch) {
                        Glyph(RI.AccountTree, paint.accent, 13, "分叉会话".loc)
                    }
                    if (!archived && s.drafts.contains(row)) {
                        Label(
                            "草稿".loc,
                            10,
                            paint.amber,
                            bold = true,
                            lines = 1,
                            modifier =
                                Modifier.clip(RoundedCornerShape(5.dp))
                                    .background(paint.amber.copy(alpha = 0.14f))
                                    .padding(horizontal = 5.dp, vertical = 1.5.dp),
                        )
                    }
                    Label(title, 15, paint.ink, bold = true, modifier = Modifier.weight(1f), lines = 1)

                    // Trailing status accessory (independent of pinned!)
                    when {
                        category == "待处理" && badge.isNotBlank() -> {
                            Label(
                                badge,
                                11,
                                paint.blue,
                                bold = true,
                                lines = 1,
                                modifier =
                                    Modifier.clip(RoundedCornerShape(6.dp))
                                        .background(paint.blue.copy(alpha = 0.15f))
                                        .padding(horizontal = 7.dp, vertical = 2.5.dp),
                            )
                        }
                        category == "异常" && badge.isNotBlank() -> {
                            Label(
                                badge,
                                11,
                                paint.red,
                                bold = true,
                                lines = 1,
                                modifier =
                                    Modifier.clip(RoundedCornerShape(6.dp))
                                        .background(paint.red.copy(alpha = 0.15f))
                                        .padding(horizontal = 7.dp, vertical = 2.5.dp),
                            )
                        }
                        category == "运行中" && badge.isNotBlank() -> {
                            Row(
                                Modifier.clip(RoundedCornerShape(6.dp))
                                    .background(paint.green.copy(alpha = 0.15f))
                                    .padding(horizontal = 7.dp, vertical = 2.5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                if (row.runningCommand) {
                                    TerminalRunningIndicator(color = paint.green, size = 11.dp)
                                } else {
                                    CircularProgressIndicator(
                                        Modifier.size(10.dp),
                                        color = paint.green,
                                        strokeWidth = 1.5.dp,
                                    )
                                }
                                Label(badge, 11, paint.green, bold = true, lines = 1)
                            }
                        }
                        unread -> {
                            UnreadHaloDot()
                        }
                    }

                    if (locked) {
                        Glyph(RI.Lock, paint.muted, 14, "不可用".loc)
                    }
                }

                // Row 2: Project / Branch / Section + QueuedCount + Model · Time
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    val showBranches = s.prefs.bool("branches", true)
                    val branchRef = row.str("branch").takeIf { showBranches && it.isNotBlank() }

                    Row(
                        Modifier.weight(1f),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        if (hideProjectTag) {
                            if (branchRef != null) {
                                BranchPill(branchRef)
                            } else if (sortOrder == "created" && (row.created ?: 0L) > 0L) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    Glyph(RI.CalendarToday, paint.muted, 11)
                                    Label(
                                        "创建 %s".loc(compactTime(row.created)),
                                        11,
                                        paint.muted,
                                        lines = 1,
                                    )
                                }
                            }
                        } else {
                            Row(
                                Modifier.weight(1f, fill = false),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                val icon = if (project.isBlank()) RI.Forum else RI.FolderOpen
                                if (!archived && s.prefs.bool("projectTap")) {
                                    val selected = projectFilter == project
                                    ProjectFilterIcon(icon, selected) {
                                        if (!closeTray()) filter(if (selected) null else project)
                                    }
                                } else {
                                    Glyph(icon, paint.muted, 14)
                                }
                                Label(
                                    s.snapshot.projectName(project),
                                    12,
                                    paint.muted,
                                    mono = project.isNotBlank(),
                                    lines = 1,
                                )
                            }
                            if (branchRef != null) {
                                BranchPill(branchRef)
                            }
                        }
                        if (section != null) {
                            val secTint = paint.sectionTint(section.color)
                            Row(
                                Modifier.clip(CircleShape)
                                    .background(secTint.copy(alpha = 0.12f))
                                    .padding(horizontal = 5.5.dp, vertical = 1.5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(2.5.dp),
                            ) {
                                Glyph(Icons.AutoMirrored.Rounded.Label, secTint, 10)
                                Label(section.name, 10, secTint, bold = true, lines = 1)
                            }
                        }
                    }

                    if (row.queuedCount > 0) {
                        Row(
                            Modifier.clip(CircleShape)
                                .background(paint.ink.copy(alpha = 0.06f))
                                .padding(horizontal = 6.dp, vertical = 1.5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Glyph(RI.Queue, paint.sub, 10)
                            Label("队列 %d".loc(row.queuedCount), 10, paint.sub, bold = true, lines = 1)
                        }
                    }

                    val modelLabel =
                        if (s.prefs.bool("showModel", true)) formatModelLabel(row.str("model"))
                        else null
                    val displayTs =
                        if (sortOrder == "created") row.created ?: row.updated else row.updated
                    val timeLabel = compactTime(displayTs)
                    val meta =
                        listOfNotNull(modelLabel, timeLabel.takeIf { it.isNotEmpty() })
                            .joinToString(" · ")
                    if (meta.isNotEmpty()) {
                        Label(
                            meta,
                            12,
                            paint.muted,
                            modifier = Modifier.widthIn(max = 180.dp),
                            lines = 1,
                        )
                    }
                }
            }

            DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
                if (!archived) {
                    MenuEntry(if (pinned) "取消置顶".loc else "置顶".loc, RI.PushPin) {
                        menu = false
                        triggerPinAction()
                    }
                    if (s.access.full) {
                        if (hasServerSections) {
                            MenuEntry("移至分区".loc, Icons.AutoMirrored.Rounded.Label) {
                                menu = false
                                confirm = "moveSection"
                            }
                        }
                        MenuEntry("重命名".loc, RI.DriveFileRenameOutline) {
                            menu = false
                            confirm = "rename"
                        }
                        if (!s.snapshot.projectsPartial) {
                            MenuEntry("移至项目".loc, Icons.AutoMirrored.Rounded.DriveFileMove) {
                                menu = false
                                confirm = "moveProject"
                            }
                        }
                        if (!row.flag("active")) {
                            MenuEntry("归档".loc, RI.Archive) {
                                menu = false
                                confirm = "archive"
                            }
                        }
                        // Unread || !active rule: allow marking active unread chats as read!
                        if (unread || !row.flag("active")) {
                            MenuEntry(
                                if (unread) "标为已读".loc else "标为未读".loc,
                                if (unread) RI.MarkEmailRead else RI.MarkEmailUnread,
                            ) {
                                menu = false
                                if (unread) {
                                    s.markThreadRead(row.id, force = true)
                                    onMutated?.invoke()
                                } else {
                                    s.post(action("markUnread", "thread" to row.id)) {
                                        onMutated?.invoke()
                                    }
                                }
                            }
                        }
                    }
                    MenuEntry("仅看此工作区".loc, RI.FilterList) {
                        menu = false
                        filter(project)
                    }
                } else if (s.access.full && !row.flag("active")) {
                    MenuEntry("取消归档".loc, RI.Unarchive) {
                        menu = false
                        s.post(action("unarchive", "thread" to row.id)) { onMutated?.invoke() }
                    }
                }
                MenuEntry("复制会话 ID".loc, RI.ContentCopy) {
                    menu = false
                    context.copyText(row.id)
                }
                MenuEntry("复制标题".loc, RI.ContentCopy) {
                    menu = false
                    context.copyText(title)
                }
                if (s.access.full && !row.flag("active")) {
                    MenuEntry("删除".loc, RI.Delete, danger = true) {
                        menu = false
                        confirm = "delete"
                    }
                }
            }
        }

        when (confirm) {
            "rename" -> {
                EditDialog(
                    title = "重命名会话".loc,
                    old = title,
                    prompt = "输入新标题".loc,
                    dismiss = { confirm = "" },
                ) { rawNew ->
                    confirm = ""
                    val clean = sanitizeSingleLineTitle(rawNew)
                    if (clean.isNotEmpty() && clean != title) {
                        if (onOptimisticRename != null) {
                            onOptimisticRename(clean)
                        } else {
                            val prevTitle = title
                            s.beginOptimisticRename(row.id, clean)
                            scope.launch {
                                try {
                                    s.postDirect(action("rename", "thread" to row.id, "text" to clean))
                                    s.commitOptimisticRename(row.id)
                                    s.mobile.refreshNow()
                                    onMutated?.invoke()
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    s.revertOptimisticRename(row.id, prevTitle)
                                    s.notify(e.notice().loc)
                                }
                            }
                        }
                    }
                }
            }
            "moveProject" -> {
                MoveProjectSheet(
                    s = s,
                    chat = row,
                    dismiss = { confirm = "" },
                    onSelect = { targetProjectId ->
                        s.post(
                            action(
                                "moveProject",
                                "thread" to row.id,
                                "project" to targetProjectId,
                            )
                        ) {
                            onMutated?.invoke()
                        }
                    },
                )
            }
            "moveSection" -> {
                MoveSectionSheet(
                    s = s,
                    currentSectionId = effectiveSectionId,
                    customSections = customSections,
                    dismiss = { confirm = "" },
                    onMoveToSection = { targetSectionId ->
                        onMoveSection?.invoke(targetSectionId)
                    },
                    onCreateNewSection = {
                        onQuickCreateSectionAndMove?.invoke(row)
                    },
                )
            }
            "pin" -> {
                Confirm(
                    title = if (pinned) "确定取消置顶此会话吗？".loc else "确定置顶此会话吗？".loc,
                    body =
                        if (pinned) title
                        else "置顶后该会话将固定显示在会话列表顶部。".loc,
                    accept = if (pinned) "取消置顶".loc else "置顶会话".loc,
                    cancel = { confirm = "" },
                ) {
                    confirm = ""
                    triggerPinAction()
                }
            }
            "delete" -> {
                Confirm(
                    title =
                        if (archived) "确定永久删除此归档会话吗？".loc else "确定删除此会话吗？".loc,
                    body = "此操作将永久删除会话记录且无法撤销。".loc,
                    accept = "删除".loc,
                    cancel = { confirm = "" },
                    danger = true,
                ) {
                    confirm = ""
                    s.post(action("delete", "thread" to row.id)) {
                        ModexCache.clearThread(s.device.id, row.id)
                        if (s.chat?.id == row.id) s.chat = null
                        onMutated?.invoke()
                    }
                }
            }
            "archive", "unarchive" -> {
                val actionKind = confirm
                Confirm(
                    title =
                        if (archived) "确定取消归档此会话吗？".loc else "确定归档此会话吗？".loc,
                    body =
                        if (archived) title
                        else "归档后该会话将移入「已归档」，随时可查看或恢复。".loc,
                    accept = if (archived) "取消归档".loc else "归档会话".loc,
                    cancel = { confirm = "" },
                ) {
                    confirm = ""
                    s.post(action(actionKind, "thread" to row.id)) {
                        if (!archived && s.chat?.id == row.id) s.chat = null
                        onMutated?.invoke()
                    }
                }
            }
        }
    }
}

@Composable
private fun BranchPill(branchRef: String) {
    Row(
        Modifier.clip(CircleShape)
            .background(paint.ink.copy(alpha = 0.06f))
            .padding(horizontal = 5.5.dp, vertical = 1.5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(2.5.dp),
    ) {
        Glyph(RI.AccountTree, paint.muted, 10)
        Label(branchRef, 10, paint.sub, mono = true, lines = 1, modifier = Modifier.widthIn(max = 96.dp))
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun NewChat(s: Session, dismiss: () -> Unit) {
    val projects = projectRows(s)
    val counts = s.snapshot.chats.groupingBy { it.str("project") }.eachCount()
    val hasMore = s.snapshot.cursor.isNotBlank()
    val haptic = LocalHapticFeedback.current
    var aliasTarget by remember { mutableStateOf<Obj?>(null) }

    Sheet("新建会话".loc, dismiss) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 19.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Label("选择模式、项目或工作区发起新会话".loc, 13, paint.sub, modifier = Modifier.weight(1f))
            val realCount = (projects.size - 1).coerceAtLeast(0)
            Label(
                if (s.snapshot.projectsPartial) "已载入 %d 个项目".loc(realCount)
                else "%d 个项目".loc(realCount),
                12,
                paint.sub,
            )
        }
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(horizontal = 15.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(projects, key = { projectKey(it.id) }) { project ->
                val solo = project.id.isBlank()
                val disabled = project.flag("unavailable")
                val tint = if (solo) paint.accent else paint.blue
                val count =
                    if (solo && s.snapshot.projectsPartial) 0 else counts[project.id] ?: 0
                val remark = if (solo) null else WorkspaceAliasStore.alias(s.prefs, project.id)
                var rowMenu by remember(project.id) { mutableStateOf(false) }

                Box {
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(15.dp))
                            .background(paint.card)
                            .border(
                                width = if (solo) 1.dp else 0.6.dp,
                                color = if (solo) paint.accent.copy(alpha = 0.25f) else paint.line.copy(alpha = 0.7f),
                                shape = RoundedCornerShape(15.dp),
                            )
                            .combinedClickable(
                                enabled = !disabled,
                                onClick = {
                                    if (s.prefs.bool("haptic", true)) {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    }
                                    if (!solo) s.prefs.lastProjectId = project.id
                                    s.draft(project.id)
                                },
                                onLongClick =
                                    if (!solo) {
                                        {
                                            if (s.prefs.bool("haptic", true)) {
                                                haptic.performHapticFeedback(
                                                    HapticFeedbackType.LongPress
                                                )
                                            }
                                            rowMenu = true
                                        }
                                    } else null,
                            )
                            .padding(13.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(13.dp),
                    ) {
                        Box(
                            Modifier.size(41.dp)
                                .clip(CircleShape)
                                .background(tint.copy(alpha = if (solo) 0.14f else 0.11f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Glyph(if (solo) RI.Forum else RI.Folder, tint, 20)
                        }
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Label(
                                    project.label,
                                    15,
                                    paint.ink,
                                    bold = true,
                                    lines = 1,
                                    modifier = Modifier.weight(1f, fill = false),
                                )
                                if (count > 0 || solo) {
                                    val badgeText =
                                        if (count > 0) {
                                            "%d%s 会话".loc(count, if (hasMore) "+" else "")
                                        } else {
                                            "新对话".loc
                                        }
                                    val badgeTint = if (solo) paint.accent else paint.sub
                                    Label(
                                        badgeText,
                                        10,
                                        badgeTint,
                                        bold = true,
                                        lines = 1,
                                        modifier =
                                            Modifier.clip(CircleShape)
                                                .background(badgeTint.copy(alpha = 0.12f))
                                                .padding(horizontal = 6.dp, vertical = 2.dp),
                                    )
                                }
                            }
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                if (remark != null && !disabled) {
                                    Glyph(Icons.AutoMirrored.Rounded.Label, paint.accent.copy(alpha = 0.8f), 11)
                                }
                                Label(
                                    when {
                                        disabled -> "暂时无法在此项目新建会话".loc
                                        s.drafts.newIn(project.id) -> "有未发送的草稿".loc
                                        solo -> "不关联任何工作区".loc
                                        remark != null -> remark
                                        else -> "本机工作区".loc
                                    },
                                    12,
                                    if (remark != null && !disabled) paint.accent else paint.sub,
                                    lines = 1,
                                )
                            }
                        }
                        Glyph(
                            if (disabled) RI.Lock else RI.ChevronRight,
                            if (disabled) paint.muted else paint.sub,
                            18,
                        )
                    }

                    DropdownMenu(
                        expanded = rowMenu,
                        onDismissRequest = { rowMenu = false },
                        containerColor = paint.card,
                    ) {
                        MenuEntry(
                            if (remark == null) "设置工作区备注".loc else "编辑工作区备注".loc,
                            RI.DriveFileRenameOutline,
                        ) {
                            rowMenu = false
                            aliasTarget = project
                        }
                        if (remark != null) {
                            MenuEntry("清除工作区备注".loc, RI.Cancel, danger = true) {
                                rowMenu = false
                                WorkspaceAliasStore.setAlias(s.prefs, project.id, null)
                            }
                        }
                    }
                }
            }
            if (s.snapshot.projectsPartial) {
                item("projects_partial_notice") {
                    Foot("项目列表未完整载入。可先发起独立会话，或回到列表下拉刷新。".loc)
                }
            }
        }
    }

    aliasTarget?.let { target ->
        val currentAlias = WorkspaceAliasStore.alias(s.prefs, target.id).orEmpty()
        var draft by remember(target.id) { mutableStateOf(currentAlias) }
        AlertDialog(
            onDismissRequest = { aliasTarget = null },
            containerColor = paint.card,
            title = { Label("设置工作区备注".loc, 18, bold = true) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Label(
                        "为「%s」添加仅保存在本机的备注说明，留空可清除。".loc(target.label),
                        13,
                        paint.sub,
                    )
                    Input(
                        value = draft,
                        onChange = { if (it.length <= 40) draft = it },
                        placeholder = "输入备注（仅本机可见）".loc,
                    )
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        WorkspaceAliasStore.setAlias(s.prefs, target.id, draft)
                        aliasTarget = null
                    }
                ) {
                    Text("保存".loc)
                }
            },
            dismissButton = {
                TextButton(onClick = { aliasTarget = null }) { Text("取消".loc) }
            },
        )
    }
}
