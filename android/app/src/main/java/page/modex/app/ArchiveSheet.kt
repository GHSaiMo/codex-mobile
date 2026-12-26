package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal fun formatArchiveSheetTitle(
    query: String,
    serverArchivedCount: Int?,
    loadedCount: Int,
    hasMoreCursor: Boolean,
): String {
    val more = if (hasMoreCursor) "+" else ""
    if (query.isBlank() && serverArchivedCount != null) {
        val displayTotal = maxOf(serverArchivedCount, loadedCount)
        return if (displayTotal > 0) {
            "已归档会话 (%d%s)".loc(displayTotal, more)
        } else {
            "已归档会话".loc
        }
    }
    return if (loadedCount > 0) {
        "已归档会话 (%d%s)".loc(loadedCount, more)
    } else {
        "已归档会话".loc
    }
}

/**
 * Dedicated Archive Sheet matching Modex iOS `ArchiveSheet.swift`:
 * - Title with live count badge (`已归档会话 (N)`)
 * - Top debounced search bar (300ms)
 * - Automatic next-page loading on scroll end
 * - Quiet neutral trailing `"取消归档"` pill + swipe unarchive executing IMMEDIATELY (zero confirm)
 * - Confirmation dialog strictly for permanent deletion ONLY
 * - Tapping a row opens read-only archived preview via `s.openArchived(chat)`
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun ArchiveSheet(
    s: Session,
    close: () -> Unit,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val listState = rememberLazyListState()

    var search by remember { mutableStateOf("") }
    var rows by remember { mutableStateOf<List<Obj>>(emptyList()) }
    var cursor by remember { mutableStateOf("") }
    var loadedOnce by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(false) }
    var refreshing by remember { mutableStateOf(false) }
    var refreshTriggerToken by remember { mutableIntStateOf(0) }
    val pullRefreshState = rememberPullToRefreshState()
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var pendingDelete by remember { mutableStateOf<Obj?>(null) }
    var reloadSerial by remember { mutableIntStateOf(0) }
    val openSwipeId = remember { mutableStateOf<String?>(null) }

    LaunchedEffect(listState.isScrollInProgress) {
        if (listState.isScrollInProgress) openSwipeId.value = null
    }

    val trimmedQuery = search.trim()

    suspend fun fetchPage(reset: Boolean) {
        if (!s.access.full) return
        if (loading) return
        val fromCursor = if (reset) "" else cursor
        if (!reset && fromCursor.isBlank()) return
        loading = true
        error = null
        try {
            val value =
                s.read(
                        "threads",
                        mapOf(
                            "archived" to "1",
                            "search" to trimmedQuery,
                            "cursor" to fromCursor,
                        ),
                    )
                    .obj()
            val fetched = value["chats"].rows()
            rows = if (reset) fetched.distinctBy { it.id } else (rows + fetched).distinctBy { it.id }
            val nextCursor = value.str("cursor")
            cursor = if (nextCursor == fromCursor) "" else nextCursor
            loadedOnce = true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice().loc
        } finally {
            loading = false
        }
    }

    // Initial load & 300ms debounced search reload
    LaunchedEffect(trimmedQuery, reloadSerial) {
        if (trimmedQuery.isNotEmpty()) delay(300L)
        rows = emptyList()
        cursor = ""
        loadedOnce = false
        fetchPage(reset = true)
    }

    fun lightHaptic() {
        if (s.prefs.bool("haptic", true)) {
            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        }
    }

    fun unarchiveImmediately(chat: Obj) {
        if (busy || !s.access.full) return
        lightHaptic()
        busy = true
        val snapshotBefore = rows
        rows = rows.filterNot { it.id == chat.id }
        scope.launch {
            try {
                s.postDirect(action("unarchive", "thread" to chat.id))
                s.mobile.refresh(true)
            } catch (e: CancellationException) {
                rows = snapshotBefore
                throw e
            } catch (e: Exception) {
                rows = snapshotBefore
                error = e.notice().loc
            } finally {
                busy = false
            }
        }
    }

    fun deletePermanently(chat: Obj) {
        if (busy || !s.access.full) return
        busy = true
        val snapshotBefore = rows
        rows = rows.filterNot { it.id == chat.id }
        scope.launch {
            try {
                s.postDirect(action("delete", "thread" to chat.id))
                ModexCache.clearThread(s.device.id, chat.id)
                if (s.chat?.id == chat.id) s.chat = null
                s.mobile.refresh(true)
            } catch (e: CancellationException) {
                rows = snapshotBefore
                throw e
            } catch (e: Exception) {
                rows = snapshotBefore
                error = e.notice().loc
            } finally {
                busy = false
            }
        }
    }

    val titleText =
        formatArchiveSheetTitle(
            query = trimmedQuery,
            serverArchivedCount = s.snapshot.archivedCount,
            loadedCount = rows.size,
            hasMoreCursor = cursor.isNotBlank(),
        )

    Sheet(
        title = titleText,
        dismiss = { if (!busy) close() },
        trailing = {
            TextButton(onClick = close, enabled = !busy) {
                Label("完成".loc, 15, paint.accent, bold = true)
            }
        },
    ) {
        Column(Modifier.fillMaxSize()) {
            // Top debounced search bar
            Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
                Input(
                    value = search,
                    onChange = { search = it },
                    placeholder = "搜索归档会话…".loc,
                    modifier = Modifier.fillMaxWidth(),
                    search = true,
                    background = paint.card,
                )
            }

            PullToRefreshBox(
                isRefreshing = refreshing,
                onRefresh = {
                    refreshTriggerToken++
                    scope.launch {
                        refreshing = true
                        try {
                            fetchPage(reset = true)
                        } finally {
                            refreshing = false
                        }
                    }
                },
                state = pullRefreshState,
                indicator = {
                    ModexPullToRefreshIndicator(
                        state = pullRefreshState,
                        isRefreshing = refreshing,
                        refreshTriggerToken = refreshTriggerToken,
                        modifier = Modifier.align(Alignment.TopCenter),
                        containerColor = paint.card,
                        color = paint.accent,
                    )
                },
                modifier = Modifier.fillMaxSize(),
            ) {
                when {
                    loading && rows.isEmpty() && !loadedOnce -> {
                        Column(
                            Modifier.fillMaxSize(),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Center,
                        ) {
                            Busy()
                            Label("正在加载归档会话…".loc, 13, paint.sub)
                        }
                    }
                    error != null && rows.isEmpty() -> {
                        EmptyView(
                            text = "加载归档会话失败".loc,
                            detail = error.orEmpty(),
                            icon = RI.WarningAmber,
                            retry = { reloadSerial++ },
                        )
                    }
                    rows.isEmpty() && !loading -> {
                        EmptyView(
                            text =
                                if (trimmedQuery.isEmpty()) "暂无归档会话".loc
                                else "未找到匹配的归档会话".loc,
                            detail =
                                if (trimmedQuery.isEmpty()) {
                                    "归档后的会话会收纳在这里，随时可一键恢复到主列表。".loc
                                } else {
                                    "尝试更换关键词，或清空搜索查看全部已归档会话。".loc
                                },
                            icon = if (trimmedQuery.isEmpty()) RI.Archive else RI.Search,
                        )
                    }
                    else -> {
                        LazyColumn(
                            state = listState,
                            modifier = Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(16.dp, 6.dp, 16.dp, 28.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (error != null) {
                                item("archive_error") {
                                    Row(
                                        Modifier.fillMaxWidth()
                                            .clip(RoundedCornerShape(12.dp))
                                            .background(paint.orange.copy(alpha = 0.11f))
                                            .border(
                                                0.75.dp,
                                                paint.orange.copy(alpha = 0.30f),
                                                RoundedCornerShape(12.dp),
                                            )
                                            .padding(horizontal = 12.dp, vertical = 9.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Glyph(RI.WarningAmber, paint.orange, 16)
                                        Label(
                                            error.orEmpty(),
                                            12,
                                            paint.ink,
                                            lines = 2,
                                            modifier = Modifier.weight(1f),
                                        )
                                        TextButton(
                                            onClick = { reloadSerial++ },
                                            enabled = !loading && !busy,
                                        ) {
                                            Label("重试".loc, 12, paint.accent, bold = true)
                                        }
                                    }
                                }
                            }

                            itemsIndexed(rows, key = { _, item -> item.id }) { index, chat ->
                                // Auto-paginate when nearing the bottom
                                if (index >= rows.lastIndex - 2 && cursor.isNotBlank() && !loading) {
                                    LaunchedEffect(cursor, rows.size) { fetchPage(reset = false) }
                                }
                                var rowMenu by remember(chat.id) { mutableStateOf(false) }
                                val projectId = chat.str("project")
                                val projectLabel =
                                    if (projectId.isEmpty()) {
                                        if (s.snapshot.projectsPartial) "未确认项目".loc
                                        else "独立会话".loc
                                    } else {
                                        s.snapshot.projects.firstOrNull { it.id == projectId }?.label
                                            ?: "未归属项目".loc
                                    }
                                val timeText = compactTime(chat.updated)

                                CardSwipe(
                                    id = chat.id,
                                    archived = true,
                                    canManage = s.access.full && !busy,
                                    pinned = false,
                                    open = openSwipeId,
                                    hapticEnabled = s.prefs.bool("haptic", true),
                                    pin = {},
                                    archive = { unarchiveImmediately(chat) },
                                    delete = { pendingDelete = chat },
                                ) { closeTray ->
                                    Box {
                                        Row(
                                            Modifier.fillMaxWidth()
                                                .clip(RoundedCornerShape(14.dp))
                                                .background(paint.card)
                                                .border(
                                                    0.6.dp,
                                                    paint.line.copy(alpha = 0.7f),
                                                    RoundedCornerShape(14.dp),
                                                )
                                                .combinedClickable(
                                                    enabled = !busy,
                                                    onClick = {
                                                        if (!closeTray()) {
                                                            lightHaptic()
                                                            close()
                                                            s.openArchived(chat)
                                                        }
                                                    },
                                                    onLongClick = {
                                                        closeTray()
                                                        rowMenu = true
                                                    },
                                                )
                                                .padding(horizontal = 13.dp, vertical = 11.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        ) {
                                            Column(
                                                Modifier.weight(1f),
                                                verticalArrangement = Arrangement.spacedBy(4.dp),
                                            ) {
                                                Label(chat.title, 15, paint.ink, bold = true, lines = 1)
                                                Row(
                                                    verticalAlignment = Alignment.CenterVertically,
                                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                                ) {
                                                    Label(
                                                        projectLabel,
                                                        12,
                                                        paint.sub,
                                                        mono = projectId.isNotEmpty(),
                                                        lines = 1,
                                                        modifier = Modifier.weight(1f, fill = false),
                                                    )
                                                    if (timeText.isNotEmpty()) {
                                                        Label("·", 12, paint.muted)
                                                        Label(timeText, 12, paint.sub, lines = 1)
                                                    }
                                                }
                                            }

                                            // Quiet neutral immediate unarchive pill (ZERO confirm dialog)
                                            Box(
                                                Modifier.clip(CircleShape)
                                                    .background(paint.soft)
                                                    .border(
                                                        0.6.dp,
                                                        paint.line,
                                                        CircleShape,
                                                    )
                                                    .clickable(enabled = !busy && s.access.full) {
                                                        closeTray()
                                                        unarchiveImmediately(chat)
                                                    }
                                                    .padding(horizontal = 10.dp, vertical = 5.dp),
                                                contentAlignment = Alignment.Center,
                                            ) {
                                                Label(
                                                    "取消归档".loc,
                                                    12,
                                                    paint.ink.copy(alpha = 0.84f),
                                                    bold = true,
                                                    lines = 1,
                                                )
                                            }
                                        }

                                        DropdownMenu(
                                            expanded = rowMenu,
                                            onDismissRequest = { rowMenu = false },
                                            containerColor = paint.card,
                                        ) {
                                            if (s.access.full) {
                                                MenuEntry("取消归档".loc, RI.Unarchive) {
                                                    rowMenu = false
                                                    unarchiveImmediately(chat)
                                                }
                                            }
                                            MenuEntry("复制会话 ID".loc, RI.ContentCopy) {
                                                rowMenu = false
                                                context.copyText(chat.id)
                                            }
                                            if (s.access.full) {
                                                MenuEntry("删除".loc, RI.Delete, danger = true) {
                                                    rowMenu = false
                                                    pendingDelete = chat
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            if (loading || busy || cursor.isNotBlank()) {
                                item("archive_more") {
                                    Box(
                                        Modifier.fillMaxWidth().padding(vertical = 8.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        if (loading || busy) {
                                            CircularProgressIndicator(
                                                Modifier.size(20.dp),
                                                strokeWidth = 2.dp,
                                            )
                                        } else if (cursor.isNotBlank()) {
                                            TextButton(
                                                onClick = { scope.launch { fetchPage(reset = false) } }
                                            ) {
                                                Label("加载更多已归档会话".loc, 13, paint.sub)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    pendingDelete?.let { target ->
        Confirm(
            title = "确定永久删除此归档会话吗？".loc,
            body = "此操作将永久删除会话记录且无法撤销。".loc,
            accept = "删除".loc,
            cancel = { pendingDelete = null },
            danger = true,
        ) {
            pendingDelete = null
            deletePermanently(target)
        }
    }
}
