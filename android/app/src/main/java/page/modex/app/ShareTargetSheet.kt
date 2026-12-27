// Adapted from Multigravity's ShareTargetSheet. See assets/Multigravity-LICENSE.txt.
package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Chat
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * "投递到…" destination sheet shown when files (including WeChat `.zip` chat history exports),
 * links, or text are shared into Modex from outside.
 * Content is never auto-sent: picking a destination opens or focuses that conversation and drops
 * the attachments/text into its composer for user review.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShareTargetSheet(
    session: Session,
    files: List<SharedFile>,
    sharedText: String?,
    onRemoveFile: (String) -> Unit,
    onRemoveText: () -> Unit,
    onSelectProject: (String) -> Unit,
    onSelectConversation: (Obj) -> Unit,
    onSelectCurrent: () -> Unit,
    onDiscard: () -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val canCreateNew = session.access.full
    val currentRoom = session.room?.takeIf { !it.archived && !it.local }
    val currentConversationId = currentRoom?.id
    var tab by remember(canCreateNew, currentConversationId) {
        mutableIntStateOf(if (!canCreateNew || currentConversationId != null) 1 else 0)
    }
    var query by remember { mutableStateOf("") }

    val deliverable = files.count { it.isDeliverable }
    val hasSharedText = !sharedText.isNullOrBlank()
    val hasDeliverable = deliverable > 0 || hasSharedText

    val snapshot = session.snapshot
    val projects =
        remember(snapshot.projects) {
            snapshot.projects.filterNot { it.flag("unavailable") }
        }
    val permittedChats =
        remember(snapshot.chats, session.access) {
            snapshot.chats.filter { !it.isArchived && session.access.permits(it.id) }
        }
    val sortedChats =
        remember(permittedChats, query, currentConversationId) {
            val q = query.trim().lowercase()
            permittedChats
                .filter { it.id != currentConversationId }
                .filter { chat ->
                    q.isEmpty() ||
                        chat.title.lowercase().contains(q) ||
                        snapshot.projectName(chat.str("project")).lowercase().contains(q)
                }
                .sortedWith(
                    compareByDescending<Obj> { it.flag("active") }
                        .thenByDescending { it.updated ?: 0L }
                )
                .take(50)
        }

    val headerLabel =
        when {
            deliverable > 0 && hasSharedText -> "投递文本与 %d 个文件到…".loc(deliverable)
            hasSharedText -> "投递分享文本到…".loc
            else -> "投递 %d 个文件到…".loc(deliverable)
        }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        sheetMaxWidth = Dp.Unspecified,
        containerColor = paint.canvas,
        shape = RoundedCornerShape(topStart = 18.dp, topEnd = 18.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier =
                Modifier.fillMaxWidth()
                    .fillMaxHeight(0.88f)
                    .navigationBarsPadding()
                    .imePadding()
        ) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = headerLabel,
                    fontSize = 18.sp,
                    fontWeight = FontWeight.Bold,
                    color = paint.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).padding(end = 8.dp),
                )
                TextButton(onClick = onDiscard) {
                    Text(
                        "全部丢弃".loc,
                        color = paint.red,
                        fontSize = 13.sp,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
            }

            if (hasSharedText) {
                Row(
                    modifier =
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp)
                            .padding(bottom = 6.dp)
                            .clip(RoundedCornerShape(11.dp))
                            .background(paint.soft)
                            .padding(horizontal = 12.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Glyph(Icons.AutoMirrored.Rounded.Chat, paint.accent, 18)
                    Text(
                        text = sharedText.orEmpty(),
                        fontSize = 12.5.sp,
                        color = paint.ink,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(onClick = onRemoveText, modifier = Modifier.size(28.dp)) {
                        Glyph(RI.Close, paint.muted, 16, "移除文本".loc)
                    }
                }
            }

            if (files.isNotEmpty()) {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth().heightIn(max = 168.dp),
                    contentPadding = PaddingValues(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    items(files, key = { it.id }) { f ->
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(11.dp))
                                    .background(paint.soft)
                                    .padding(horizontal = 10.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            FileTypeBadge(f.name, 34.dp)
                            Column(Modifier.weight(1f)) {
                                Text(
                                    text = f.name,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = paint.ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                val detail =
                                    f.rejectReason
                                        ?: if (
                                            f.isWeChatArchive ||
                                                AttachmentRules.isWeChatChatArchive(f.name)
                                        ) {
                                            if (f.archiveEntryCount > 0) {
                                                "微信聊天记录 · %1\$d 项 · %2\$s".loc(
                                                    f.archiveEntryCount,
                                                    AttachmentRules.formatFileSize(f.size),
                                                )
                                            } else {
                                                "微信聊天记录 · %s".loc(
                                                    AttachmentRules.formatFileSize(f.size)
                                                )
                                            }
                                        } else {
                                            AttachmentRules.formatFileSize(f.size)
                                        }
                                Text(
                                    text = detail,
                                    fontSize = 11.5.sp,
                                    color = if (f.rejectReason != null) paint.red else paint.sub,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            IconButton(
                                onClick = { onRemoveFile(f.id) },
                                modifier = Modifier.size(28.dp),
                            ) {
                                Glyph(RI.Close, paint.muted, 16, "移除".loc)
                            }
                        }
                    }
                }
            }

            Spacer(Modifier.height(8.dp))

            if (canCreateNew) {
                SecondaryTabRow(
                    selectedTabIndex = tab,
                    containerColor = Color.Transparent,
                    contentColor = paint.accent,
                ) {
                    Tab(
                        selected = tab == 0,
                        selectedContentColor = paint.accent,
                        unselectedContentColor = paint.sub,
                        onClick = { tab = 0 },
                        text = { Text("新对话".loc) },
                    )
                    Tab(
                        selected = tab == 1,
                        selectedContentColor = paint.accent,
                        unselectedContentColor = paint.sub,
                        onClick = { tab = 1 },
                        text = { Text("现有对话".loc) },
                    )
                }
            } else {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Glyph(RI.Lock, paint.sub, 14)
                    Label("请更新电脑上的 Modex 网关以支持新建对话，或直接投递至现有会话".loc, 12, paint.sub)
                }
            }

            if (!hasDeliverable) {
                Text(
                    text = "没有可投递的内容".loc,
                    color = paint.sub,
                    fontSize = 13.sp,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(28.dp),
                )
            } else if (canCreateNew && tab == 0) {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth().weight(1f),
                    contentPadding = PaddingValues(16.dp, 12.dp, 16.dp, 24.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    item(key = "independent") {
                        ShareTargetRow(
                            icon = Icons.AutoMirrored.Rounded.Chat,
                            title = "独立会话".loc,
                            subtitle = "不关联任何工作区".loc,
                            tint = paint.accent,
                            onClick = { onSelectProject("") },
                        )
                    }
                    items(projects, key = { it.id }) { p ->
                        val aliasKey = session.key("projectAlias/" + p.id)
                        val remark = session.prefs.text(aliasKey).trim()
                        val subtitle = remark.ifBlank { p.str("path").ifBlank { "本机工作区".loc } }
                        ShareTargetRow(
                            icon = RI.Folder,
                            title = p.label,
                            subtitle = subtitle,
                            tint = paint.blue,
                            onClick = { onSelectProject(p.id) },
                        )
                    }
                }
            } else {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp)
                        .clip(RoundedCornerShape(11.dp))
                        .background(paint.soft)
                        .border(0.6.dp, paint.line, RoundedCornerShape(11.dp))
                        .padding(horizontal = 11.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Glyph(RI.Search, paint.muted, 18)
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it },
                        singleLine = true,
                        textStyle = TextStyle(color = paint.ink, fontSize = 14.sp),
                        cursorBrush = SolidColor(paint.accent),
                        modifier = Modifier.weight(1f),
                        decorationBox = { inner ->
                            if (query.isEmpty()) Label("搜索会话或工作区".loc, 13, paint.muted)
                            inner()
                        },
                    )
                    if (query.isNotEmpty()) {
                        Glyph(
                            RI.Close,
                            paint.muted,
                            16,
                            "清除".loc,
                            Modifier.clickable { query = "" },
                        )
                    }
                }

                LazyColumn(
                    modifier = Modifier.fillMaxWidth().weight(1f),
                    contentPadding = PaddingValues(16.dp, 2.dp, 16.dp, 24.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (currentRoom != null && query.isBlank()) {
                        item(key = "current") {
                            ShareTargetRow(
                                icon = Icons.AutoMirrored.Rounded.Chat,
                                title = "当前对话".loc,
                                subtitle = currentRoom.displayTitle,
                                tint = paint.green,
                                onClick = onSelectCurrent,
                            )
                        }
                    }
                    items(sortedChats, key = { it.id }) { chat ->
                        val proj = snapshot.projectName(chat.str("project"))
                        val statusOrTime =
                            if (chat.flag("active")) "运行中".loc else compactTime(chat.updated)
                        val sub =
                            listOf(proj, statusOrTime).filter { it.isNotBlank() }.joinToString(" · ")
                        ShareTargetRow(
                            icon = Icons.AutoMirrored.Rounded.Chat,
                            title = chat.title,
                            subtitle = sub,
                            tint = if (chat.flag("active")) paint.green else paint.accent,
                            onClick = { onSelectConversation(chat) },
                        )
                    }
                    if (currentRoom == null && sortedChats.isEmpty()) {
                        item(key = "empty") {
                            Text(
                                text =
                                    if (query.isBlank()) "暂无可投递的现有会话".loc
                                    else "未找到匹配的会话".loc,
                                color = paint.sub,
                                fontSize = 13.sp,
                                textAlign = TextAlign.Center,
                                modifier = Modifier.fillMaxWidth().padding(vertical = 28.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ShareTargetRow(
    icon: ImageVector,
    title: String,
    subtitle: String,
    tint: Color,
    onClick: () -> Unit,
) {
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(paint.soft)
                .clickable(onClick = onClick)
                .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(
            modifier =
                Modifier.size(38.dp)
                    .clip(CircleShape)
                    .background(tint.copy(alpha = 0.14f)),
            contentAlignment = Alignment.Center,
        ) {
            Glyph(icon, tint, 19)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = title,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                color = paint.ink,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (subtitle.isNotBlank()) {
                Text(
                    text = subtitle,
                    fontSize = 12.sp,
                    color = paint.sub,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Glyph(RI.ChevronRight, paint.muted, 17)
    }
}

/**
 * Floating pill shown at the bottom when the user dismisses [ShareTargetSheet] without discarding
 * staged external files or text.
 */
@Composable
fun SharePendingDeliveryPill(
    fileCount: Int,
    hasSharedText: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val label =
        when {
            fileCount > 0 && hasSharedText -> "文本与 %d 个文件待投递 · 选择去向".loc(fileCount)
            hasSharedText -> "分享文本待投递 · 选择去向".loc
            else -> "%d 个文件待投递 · 选择去向".loc(fileCount)
        }
    Row(
        modifier =
            modifier
                .shadow(10.dp, CircleShape, ambientColor = paint.accent.copy(alpha = 0.35f))
                .clip(CircleShape)
                .background(paint.brand)
                .clickable(onClick = onClick)
                .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Glyph(RI.AttachFile, Color.White, 16)
        Text(
            text = label,
            color = Color.White,
            fontSize = 13.5.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
