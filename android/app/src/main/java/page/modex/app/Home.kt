package page.modex.app

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Label
import androidx.compose.material.icons.automirrored.rounded.List
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal const val DEFAULT_PROJECT_ROW_LIMIT = 5

fun compactTime(timestamp: Long?): String {
    if (timestamp == null || timestamp <= 0) return ""
    val delta = (System.currentTimeMillis() / 1000 - timestamp).coerceAtLeast(0)
    return when {
        delta < 60 -> "刚刚".loc
        delta < 3600 -> "%d 分钟前".loc(delta / 60)
        delta < 86400 -> "%d 小时前".loc(delta / 3600)
        delta < 86400 * 30 -> "%d 天前".loc(delta / 86400)
        else -> clock(timestamp, "MM-dd")
    }
}

private val clockFormatters = ConcurrentHashMap<String, DateTimeFormatter>()

internal fun cachedDateTimeFormatter(pattern: String): DateTimeFormatter =
    clockFormatters.computeIfAbsent(pattern) { DateTimeFormatter.ofPattern(it) }

fun clock(time: Long?, pattern: String = "HH:mm"): String {
    if (time == null || time <= 0) return ""
    return runCatching {
            Instant.ofEpochSecond(time)
                .atZone(ZoneId.systemDefault())
                .format(cachedDateTimeFormatter(pattern))
        }
        .getOrDefault("")
}

fun Obj.badge(): String =
    when (str("state")) {
        "question" -> "待回答".loc
        "approval" -> "待审批".loc
        "error" -> "异常".loc
        else ->
            if (flag("active")) {
                if (runningCommand) "执行命令".loc else "运行中".loc
            } else ""
    }

fun Obj.category(): String =
    when (str("state")) {
        "question",
        "approval" -> "待处理"
        "error" -> "异常"
        else -> if (flag("active")) "运行中" else "空闲"
    }

fun Obj.matches(filter: String): Boolean =
    when (filter) {
        "全部" -> true
        "未读" -> flag("unread")
        else -> category() == filter
    }

internal fun computeCrossProjectAttentionCount(
    loaded: List<Obj>,
    activeProject: String,
    serverPendingAttention: Int,
): Int {
    val loadedOther = loaded.count { it.str("project") != activeProject && it.category() == "待处理" }
    val loadedCurrent =
        loaded.count { it.str("project") == activeProject && it.category() == "待处理" }
    val serverOther = (serverPendingAttention - loadedCurrent).coerceAtLeast(0)
    return maxOf(loadedOther, serverOther)
}

internal fun sortConversationsForHome(
    chats: List<Obj>,
    sortOrder: String,
    hasServerSections: Boolean,
    isPinned: (Obj) -> Boolean,
): List<Obj> {
    val base =
        if (sortOrder == "created") {
            chats.sortedWith(
                compareByDescending<Obj> { it.created ?: it.updated ?: 0L }
                    .thenByDescending { it.updated ?: 0L }
            )
        } else {
            chats
        }
    val pinned = base.filter(isPinned)
    val unpinned = base.filterNot(isPinned)
    val sortedPinned =
        if (hasServerSections) {
            pinned.sortedWith(
                compareBy<Obj> { it.sectionPosition ?: Int.MAX_VALUE }
                    .thenByDescending { it.updated ?: 0L }
            )
        } else {
            pinned
        }
    return sortedPinned + unpinned
}

internal fun resolveEffectiveGrouping(
    requestedGrouping: String,
    query: String,
    projectFilter: String?,
): String =
    if (query.isNotEmpty() || (projectFilter != null && requestedGrouping == "项目")) "不分组"
    else requestedGrouping

internal fun resolveDefaultNewChatTarget(
    snapshot: Snapshot,
    projectFilter: String?,
    defaultNewTarget: String,
    lastProjectId: String,
): String? {
    if (projectFilter != null) return snapshot.newChatTarget(projectFilter)
    return when (defaultNewTarget) {
        "independent" -> ""
        "lastProject" ->
            if (lastProjectId.isNotBlank()) {
                snapshot.projects
                    .firstOrNull { it.id == lastProjectId && !it.flag("unavailable") }
                    ?.id
            } else null
        else -> null
    }
}

private class Browser(
    private val s: Session,
    val query: String,
    val archived: Boolean,
    val sortOrder: String,
) {
    var extra by mutableStateOf<List<Obj>>(emptyList())
    var cursor by mutableStateOf<String?>(null)
    var error by mutableStateOf<String?>(null)
    var loading by mutableStateOf(false)

    val remote
        get() = s.access.full && (archived || query.isNotBlank() || sortOrder == "created")

    val next
        get() = cursor ?: if (remote) "" else s.snapshot.cursor

    fun chats(): List<Obj> {
        val snapshotChats = if (archived) emptyList() else s.snapshot.chats
        if (!archived && sortOrder == "created" && s.access.full && extra.isNotEmpty()) {
            val liveById = snapshotChats.associateBy { it.id }
            return extra
                .distinctBy { it.id }
                .map { pageChat -> liveById[pageChat.id] ?: pageChat }
                .filter {
                    query.isEmpty() ||
                        it.title.contains(query, true) ||
                        s.snapshot.projectName(it.str("project")).contains(query, true)
                }
        }
        val filtered =
            if (query.isEmpty()) snapshotChats
            else
                snapshotChats.filter {
                    it.title.contains(query, true) ||
                        s.snapshot.projectName(it.str("project")).contains(query, true)
                }
        return (filtered + extra).distinctBy { it.id }
    }

    fun patchRow(threadId: String, transform: (Obj) -> Obj) {
        if (extra.none { it.id == threadId }) return
        extra = extra.map { if (it.id == threadId) transform(it) else it }
    }

    suspend fun fetch() {
        val from = next
        if (!s.access.full || loading || (from.isBlank() && (!remote || cursor != null))) return
        loading = true
        error = null
        try {
            val sortParam = if (sortOrder == "created") "created_at" else "updated_at"
            val value =
                s.read(
                        "threads",
                        mapOf(
                            "archived" to if (archived) "1" else "0",
                            "search" to query,
                            "cursor" to from,
                            "sort" to sortParam,
                        ),
                    )
                    .obj()
            extra = (extra + value["chats"].rows()).distinctBy { it.id }
            cursor = value.str("cursor").takeUnless { it == from }.orEmpty()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice().loc
        } finally {
            loading = false
        }
    }
}

@Composable
fun MainPages(s: Session) {
    val activeLang = LocalAppLanguage.current
    val ctx = androidx.compose.ui.platform.LocalContext.current
    LaunchedEffect(activeLang, s.isDemo) {
        if (s.isDemo) {
            s.mobile.refreshNow()
            s.updateLibrary(true)
        } else {
            AppUpdateInstaller.checkInBackgroundIfNeeded(ctx)
        }
    }
    val row = s.chat
    val state = remember { HomeState() }
    val metrics = androidx.compose.ui.platform.LocalConfiguration.current
    val wide = metrics.screenWidthDp >= 840 && metrics.smallestScreenWidthDp >= 600
    val sharedFiles by ShareInbox.files.collectAsState()
    val sharedText by ShareInbox.sharedText.collectAsState()
    val shareSheetVisible by ShareInbox.sheetVisible.collectAsState()
    val hasStagedShare = sharedFiles.isNotEmpty() || !sharedText.isNullOrBlank()

    fun deliverStagedShareToRoom(targetRoom: Room?) {
        if (targetRoom == null || targetRoom.archived) return
        val uris = ShareInbox.deliverableUris(ctx)
        val text = ShareInbox.sharedText.value?.trim().orEmpty()
        ShareInbox.release()
        if (text.isNotEmpty()) {
            targetRoom.draft =
                if (targetRoom.draft.isBlank()) text else targetRoom.draft.trimEnd() + "\n\n" + text
        }
        if (uris.isNotEmpty()) {
            targetRoom.addAttachmentsFromUris(ctx, uris)
        }
    }

    if (row != null) BackHandler { s.leaveRoom() }
    Box(Modifier.fillMaxSize()) {
        if (wide)
            Row(Modifier.fillMaxSize()) {
                Box(Modifier.width((metrics.screenWidthDp * .35f).dp.coerceIn(328.dp, 415.dp))) {
                    HomePage(s, state = state)
                }
                VerticalDivider(thickness = .6.dp, color = paint.line)
                Box(Modifier.weight(1f).fillMaxHeight(), contentAlignment = Alignment.Center) {
                    if (row != null) key(s.room) { ChatPage(s, row) }
                    else
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(15.dp),
                        ) {
                            Logo(73)
                            Label("选择一条会话".loc, 21, bold = true)
                            Label("从左侧打开会话，继续电脑上的工作。".loc, 14, paint.sub)
                            if (s.access.full) Pill("新建会话".loc, true, icon = RI.Add) { s.modal = "new" }
                        }
                }
            }
        else if (row == null) HomePage(s, state = state) else key(s.room) { ChatPage(s, row) }

        if (hasStagedShare && !shareSheetVisible && row == null) {
            SharePendingDeliveryPill(
                fileCount = sharedFiles.size,
                hasSharedText = !sharedText.isNullOrBlank(),
                onClick = { ShareInbox.showSheet() },
                modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 24.dp),
            )
        }
    }

    if (shareSheetVisible && hasStagedShare) {
        ShareTargetSheet(
            session = s,
            files = sharedFiles,
            sharedText = sharedText,
            onRemoveFile = { ShareInbox.remove(ctx, it) },
            onRemoveText = { ShareInbox.clearText() },
            onSelectProject = { projectId ->
                s.draft(projectId)
                deliverStagedShareToRoom(s.room)
            },
            onSelectConversation = { targetChat ->
                s.open(targetChat)
                deliverStagedShareToRoom(s.room)
            },
            onSelectCurrent = {
                deliverStagedShareToRoom(s.room)
            },
            onDiscard = { ShareInbox.clear(ctx) },
            onDismiss = { ShareInbox.hideSheet() },
        )
    }

    fun close() {
        s.modal = ""
    }
    when (s.modal) {
        "settings" -> Settings(s, ::close)
        "hosts" -> HostsSheet(s.mobile, ::close)
        "new" -> NewChat(s, ::close)
        "limits" -> QuotaSheet(s, ::close)
        "tasks" -> Terminals(s, null, ::close)
        "archive" -> ArchiveSheet(s, ::close)
    }
}

private class HomeState {
    val list = LazyListState()
    val search = mutableStateOf("")
    val status = mutableStateOf("全部")
    val project = mutableStateOf<String?>(null)
    val sectionFilter = mutableStateOf<String?>(null)
    val hidden = mutableStateOf(setOf<String>())
    val expandedOverflow = mutableStateOf(setOf<String>())
    val optimistic = HomeOptimisticState()
    var filter: List<Any?>? = null
    var pages: Browser? = null
    var version: List<Any?>? = null
}

/**
 * Rich offline / initial connection failure diagnostic card matching Modex iOS
 * `HomeOfflineErrorCard` & MGY `ErrorDiagnosticStateView`.
 */
internal fun offlineTroubleshootingSteps(vpnActive: Boolean): List<String> =
    buildList {
        add("确认电脑已开机，且 Modex 网关与 Codex 桌面端正在运行。".loc)
        add("确认手机与电脑在同一局域网，或已开启 Tailscale / E2EE 远程中继。".loc)
        add("若刚切换网络或重启网关，点击下方「重试」刷新路由连接。".loc)
        if (vpnActive) {
            add("检测到本机已开启 VPN：局域网直连仅绕过系统 HTTP 代理，请在 VPN 中开启「绕过局域网」或将 Modex 加入直连白名单后重试。".loc)
        }
    }

@Composable
fun HomeOfflineErrorCard(
    hostName: String,
    error: String,
    retrying: Boolean,
    onRetry: () -> Unit,
    onSwitchHost: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val vpnActive = remember(error, retrying) { isVpnActive(context) }
    val steps = offlineTroubleshootingSteps(vpnActive)
    Column(
        modifier = modifier.fillMaxWidth().padding(vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Box(
            Modifier.size(56.dp).clip(CircleShape).background(paint.orange.copy(alpha = 0.14f)),
            contentAlignment = Alignment.Center,
        ) {
            Glyph(RI.WifiOff, paint.orange, 26)
        }
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.padding(horizontal = 8.dp),
        ) {
            Label("无法连接「%s」".loc(hostName), 17, paint.ink, bold = true, center = true)
            Label(error, 13, paint.sub, center = true)
        }
        Column(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(paint.card)
                .border(0.7.dp, paint.line, RoundedCornerShape(14.dp))
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Label("建议排查步骤".loc, 12, paint.sub, bold = true)
            steps.forEachIndexed { idx, tip ->
                Row(
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        Modifier.size(18.dp)
                            .clip(CircleShape)
                            .background(paint.accent.copy(alpha = 0.13f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Label("${idx + 1}", 11, paint.accent, bold = true)
                    }
                    Label(tip, 13, paint.ink.copy(alpha = 0.9f), modifier = Modifier.weight(1f))
                }
            }
        }
        Solid(
            text = if (retrying) "正在重试…".loc else "重试".loc,
            modifier = Modifier.fillMaxWidth(),
            icon = RI.Refresh,
            enabled = !retrying,
            color = paint.brand,
            onClick = onRetry,
        )
        if (onSwitchHost != null) {
            TextButton(onClick = onSwitchHost) {
                Label("切换或管理主机".loc, 13, paint.accent, bold = true)
            }
        }
    }
}

/** 4-card pulsing skeleton placeholder shown while syncing initial conversations. */
@Composable
fun HomeRefreshingSkeletonView(modifier: Modifier = Modifier) {
    val transition = rememberInfiniteTransition(label = "homeSkeletonPulse")
    val pulseAlpha by
        transition.animateFloat(
            initialValue = 1.0f,
            targetValue = 0.55f,
            animationSpec =
                infiniteRepeatable(
                    animation = tween(1050, easing = FastOutSlowInEasing),
                    repeatMode = RepeatMode.Reverse,
                ),
            label = "skeletonAlpha",
        )
    Column(modifier = modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(
            Modifier.fillMaxWidth().padding(vertical = 6.dp),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = paint.accent)
            Spacer(Modifier.width(9.dp))
            Label("正在同步会话列表…".loc, 13, paint.sub)
        }
        repeat(4) { idx ->
            val baseOpacity = (1.0f - idx * 0.16f).coerceAtLeast(0.35f)
            Column(
                Modifier.fillMaxWidth()
                    .graphicsLayer { alpha = pulseAlpha }
                    .clip(RoundedCornerShape(14.dp))
                    .background(paint.card.copy(alpha = baseOpacity))
                    .border(
                        0.6.dp,
                        paint.line.copy(alpha = 0.6f * baseOpacity),
                        RoundedCornerShape(14.dp),
                    )
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Box(
                        Modifier.width(if (idx % 2 == 0) 168.dp else 132.dp)
                            .height(15.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .background(paint.ink.copy(alpha = 0.08f * baseOpacity))
                    )
                    Box(
                        Modifier.width(48.dp)
                            .height(15.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .background(paint.ink.copy(alpha = 0.06f * baseOpacity))
                    )
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Box(
                        Modifier.width(86.dp)
                            .height(12.dp)
                            .clip(RoundedCornerShape(4.dp))
                            .background(paint.ink.copy(alpha = 0.06f * baseOpacity))
                    )
                    Box(
                        Modifier.width(96.dp)
                            .height(12.dp)
                            .clip(RoundedCornerShape(4.dp))
                            .background(paint.ink.copy(alpha = 0.05f * baseOpacity))
                    )
                }
            }
        }
    }
}

/** Isolated scroll-distance alpha calculation matching MGY `ConversationListContent.kt`. */
internal fun computeEdgeJumpAlpha(
    listState: LazyListState,
    jumpToTopActive: Boolean,
): Float {
    val info = listState.layoutInfo
    val total = info.totalItemsCount
    val visible = info.visibleItemsInfo
    if (total <= 3 || visible.isEmpty() || (!listState.canScrollBackward && !listState.canScrollForward)) {
        return 0f
    }
    var sumHeight = 0
    for (i in visible.indices) sumHeight += visible[i].size
    val avgH = (sumHeight.toFloat() / visible.size).coerceAtLeast(120f)
    return if (jumpToTopActive) {
        if (!listState.canScrollBackward) 0f
        else {
            val distPx =
                listState.firstVisibleItemIndex * avgH + listState.firstVisibleItemScrollOffset
            ((distPx - 60f) / 680f).coerceIn(0f, 1f)
        }
    } else {
        if (!listState.canScrollForward) 0f
        else {
            val lastVis = visible.last()
            val remainingItems = (total - 1 - lastVis.index).coerceAtLeast(0)
            val tailOverflow =
                (lastVis.offset + lastVis.size - info.viewportEndOffset).coerceAtLeast(0)
            val distPx = remainingItems * avgH + tailOverflow
            ((distPx - 60f) / 680f).coerceIn(0f, 1f)
        }
    }
}

@Composable
internal fun ListEdgeJumpFloatingButton(
    listState: LazyListState,
    suppressed: Boolean,
    hapticEnabled: Boolean,
) {
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    var jumpToTopActive by remember { mutableStateOf(false) }

    LaunchedEffect(listState) {
        var prevFirst = 0
        var prevOffset = 0
        snapshotFlow {
                Triple(
                    listState.firstVisibleItemIndex to listState.firstVisibleItemScrollOffset,
                    listState.canScrollBackward,
                    listState.canScrollForward,
                )
            }
            .collect { (pos, canBack, canFwd) ->
                when {
                    !canBack -> jumpToTopActive = false
                    !canFwd -> jumpToTopActive = true
                    pos.first > prevFirst ||
                        (pos.first == prevFirst && pos.second > prevOffset + 12) -> {
                        jumpToTopActive = false
                    }
                    pos.first < prevFirst ||
                        (pos.first == prevFirst && pos.second < prevOffset - 12) -> {
                        jumpToTopActive = true
                    }
                }
                prevFirst = pos.first
                prevOffset = pos.second
            }
    }

    val isVisible by
        remember(listState, jumpToTopActive, suppressed) {
            derivedStateOf { !suppressed && computeEdgeJumpAlpha(listState, jumpToTopActive) > 0.02f }
        }
    val isClickable by
        remember(listState, jumpToTopActive, suppressed) {
            derivedStateOf { !suppressed && computeEdgeJumpAlpha(listState, jumpToTopActive) > 0.12f }
        }

    if (isVisible) {
        Box(
            modifier =
                Modifier.graphicsLayer {
                        alpha = computeEdgeJumpAlpha(listState, jumpToTopActive)
                    }
                    .size(42.dp)
                    .shadow(4.dp, CircleShape)
                    .clip(CircleShape)
                    .background(paint.card.copy(alpha = 0.94f))
                    .border(0.75.dp, paint.accent.copy(alpha = 0.30f), CircleShape)
                    .clickable(enabled = isClickable) {
                        if (hapticEnabled) {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        }
                        scope.launch {
                            if (jumpToTopActive) {
                                listState.animateScrollToItem(0)
                            } else {
                                val lastIdx = (listState.layoutInfo.totalItemsCount - 1).coerceAtLeast(0)
                                listState.animateScrollToItem(lastIdx)
                            }
                        }
                    },
            contentAlignment = Alignment.Center,
        ) {
            Glyph(
                if (jumpToTopActive) RI.KeyboardDoubleArrowUp else RI.KeyboardDoubleArrowDown,
                paint.accent,
                20,
                if (jumpToTopActive) "回到顶部".loc else "跳到末尾".loc,
            )
        }
    }
}

private data class HomeDerivedLists(
    val all: List<Obj>,
    val sectionMatches: List<Obj>,
    val ordered: List<Obj>,
    val projects: List<Obj>,
    val buckets: Map<String, List<Obj>>,
    val groups: List<String>,
)

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun HomePage(
    s: Session,
    state: HomeState = remember { HomeState() },
) {
    val vm = s.mobile
    val p = s.prefs
    val snap = s.snapshot
    val list = state.list
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val focus = LocalFocusManager.current
    val haptic = LocalHapticFeedback.current

    var search by state.search
    var status by state.status
    var project by state.project
    var sectionFilter by state.sectionFilter
    var hidden by state.hidden
    var expandedOverflow by state.expandedOverflow
    val optimistic = state.optimistic

    var filterMenuOpen by remember { mutableStateOf(false) }
    var sectionSubmenuOpen by remember { mutableStateOf(false) }
    var showSectionManager by remember { mutableStateOf(false) }
    var quickCreateSectionChat by remember { mutableStateOf<Obj?>(null) }
    var renamingProject by remember { mutableStateOf<Pair<String, String>?>(null) }
    var highlightedGroupKey by remember { mutableStateOf<String?>(null) }
    var searchFocused by remember { mutableStateOf(false) }
    var quickNewMenuOpen by remember { mutableStateOf(false) }
    var retryingOffline by remember { mutableStateOf(false) }
    val tray = remember { mutableStateOf<String?>(null) }
    var refreshing by remember { mutableStateOf(false) }
    var refreshTriggerToken by remember { mutableIntStateOf(0) }
    val pullRefreshState = rememberPullToRefreshState()
    var cycle by remember { mutableIntStateOf(0) }

    LaunchedEffect(list.isScrollInProgress) { if (list.isScrollInProgress) tray.value = null }

    val q = search.trim()
    val sortOrder = p.sortOrder
    val browser =
        remember(q, sortOrder, cycle, s.revision) {
            val next = listOf(q, sortOrder, cycle, s.revision)
            state.pages?.takeIf { state.version == next }
                ?: Browser(s, q, archived = false, sortOrder = sortOrder).also {
                    state.pages = it
                    state.version = next
                }
        }
    LaunchedEffect(browser) {
        if (browser.remote && browser.cursor == null) {
            if (q.isNotEmpty()) delay(300L)
            browser.fetch()
        }
    }

    val customSections =
        remember(snap.sections) { snap.sections.filter { it.id != PINNED_SECTION_ID } }
    LaunchedEffect(customSections) {
        if (sectionFilter != null && customSections.none { it.id == sectionFilter }) {
            sectionFilter = null
        }
    }

    val requestedGrouping = p.text("grouping", "不分组")
    val grouping = resolveEffectiveGrouping(requestedGrouping, q, project)
    LaunchedEffect(requestedGrouping) {
        hidden = emptySet()
        expandedOverflow = emptySet()
    }

    val filters = p.bool("statusBar")
    val branchesSet = remember(s.device.id, s.revision, snap.chats.size) {
        BranchHints.list(p, s.device.id)
    }

    val derivedLists by
        remember(browser, project, sectionFilter, filters, status, sortOrder, grouping, s, optimistic) {
            derivedStateOf {
                val allChats = browser.chats()
                val projectMatches =
                    allChats.filter { project == null || it.str("project") == project }
                val sectionMatches =
                    projectMatches.filter { row ->
                        val targetSec = sectionFilter
                        targetSec == null || optimistic.effectiveSectionId(row) == targetSec
                    }
                val statusMatches =
                    if (filters && status != "全部") sectionMatches.filter { it.matches(status) }
                    else sectionMatches
                val orderedChats =
                    sortConversationsForHome(
                        chats = statusMatches,
                        sortOrder = sortOrder,
                        hasServerSections = s.snapshot.hasSections && s.access.full,
                        isPinned = { optimistic.isPinned(it, s) },
                    )
                val projectList = projectRows(s)
                val groupedBuckets =
                    orderedChats.groupBy {
                        when (grouping) {
                            "项目" -> it.str("project")
                            "状态" -> it.category()
                            else -> ""
                        }
                    }
                val groupKeys =
                    if (grouping == "项目") {
                        val order = projectList.map { it.id } + groupedBuckets.keys
                        order.distinct().filter { it in groupedBuckets }
                    } else {
                        groupedBuckets.keys.toList()
                    }
                HomeDerivedLists(
                    all = allChats,
                    sectionMatches = sectionMatches,
                    ordered = orderedChats,
                    projects = projectList,
                    buckets = groupedBuckets,
                    groups = groupKeys,
                )
            }
        }
    val all = derivedLists.all
    val sectionMatches = derivedLists.sectionMatches
    val ordered = derivedLists.ordered
    val projects = derivedLists.projects
    val buckets = derivedLists.buckets
    val groups = derivedLists.groups

    LaunchedEffect(q, status, project, sectionFilter, grouping, sortOrder) {
        val nextFilter = listOf(q, status, project, sectionFilter, grouping, sortOrder)
        if (state.filter != nextFilter) {
            state.filter = nextFilter
            list.scrollToItem(0)
        }
    }

    // Draw-phase collapsing large title (48.dp threshold, zero root recomposition on scroll)
    val scrollThresholdPx = with(density) { 48.dp.toPx() }
    val scrollProgressProvider: () -> Float =
        remember(list, scrollThresholdPx) {
            {
                if (list.firstVisibleItemIndex > 0) 1f
                else (list.firstVisibleItemScrollOffset / scrollThresholdPx).coerceIn(0f, 1f)
            }
        }
    val inlineTitleAlphaProvider: () -> Float =
        remember(scrollProgressProvider) {
            {
                val prog = scrollProgressProvider()
                if (prog < 0.25f) 0f else ((prog - 0.25f) / 0.75f).coerceIn(0f, 1f)
            }
        }
    val largeTitleAlphaProvider: () -> Float =
        remember(scrollProgressProvider) { { (1f - scrollProgressProvider() * 1.5f).coerceIn(0f, 1f) } }
    val topBarDividerAlphaProvider: () -> Float =
        remember(scrollProgressProvider) { { (scrollProgressProvider() * 1.2f).coerceIn(0f, 1f) } }
    val inlineTitleEnabled by
        remember(inlineTitleAlphaProvider) { derivedStateOf { inlineTitleAlphaProvider() > 0.5f } }
    val largeTitleEnabled by
        remember(largeTitleAlphaProvider) { derivedStateOf { largeTitleAlphaProvider() > 0.4f } }

    fun triggerNewChat() {
        focus.clearFocus()
        if (!s.access.full) {
            s.notify("请更新电脑上的 Modex 网关后重试。".loc)
            return
        }
        val target = resolveDefaultNewChatTarget(snap, project, p.defaultNewTarget, p.lastProjectId)
        if (target != null) {
            if (target.isNotEmpty()) p.lastProjectId = target
            s.draft(target)
        } else {
            s.modal = "new"
        }
    }

    suspend fun reloadAll(userInitiated: Boolean = false) {
        vm.refresh(manual = true, userInitiated = userInitiated)
        cycle++
    }

    fun togglePinFor(row: Obj) {
        val currentlyPinned = optimistic.isPinned(row, s)
        if (!snap.hasSections || !s.access.full) {
            p.toggle(s.key("pin"), row.id)
            return
        }
        val nextPinned = !currentlyPinned
        val prevPin = optimistic.pins[row.id]
        val prevSec = optimistic.sections[row.id]
        optimistic.pins = optimistic.pins + (row.id to nextPinned)
        optimistic.sections = optimistic.sections + (row.id to if (nextPinned) PINNED_SECTION_ID else "")
        scope.launch {
            try {
                val kind = if (nextPinned) "pinThread" else "unpinThread"
                s.postDirect(action(kind, "thread" to row.id))
                reloadAll()
                optimistic.clearFor(row.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                optimistic.pins =
                    if (prevPin != null) optimistic.pins + (row.id to prevPin)
                    else optimistic.pins - row.id
                optimistic.sections =
                    if (prevSec != null) optimistic.sections + (row.id to prevSec)
                    else optimistic.sections - row.id
                s.notify(e.notice().loc)
            }
        }
    }

    fun moveSectionFor(row: Obj, targetSectionId: String) {
        if (!s.access.full) return
        val nextPinned = targetSectionId == PINNED_SECTION_ID
        val prevPin = optimistic.pins[row.id]
        val prevSec = optimistic.sections[row.id]
        optimistic.pins = optimistic.pins + (row.id to nextPinned)
        optimistic.sections = optimistic.sections + (row.id to targetSectionId)
        scope.launch {
            try {
                s.postDirect(
                    action(
                        "moveSection",
                        "thread" to row.id,
                        "turn" to "",
                        "entry" to targetSectionId,
                    )
                )
                reloadAll()
                optimistic.clearFor(row.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                optimistic.pins =
                    if (prevPin != null) optimistic.pins + (row.id to prevPin)
                    else optimistic.pins - row.id
                optimistic.sections =
                    if (prevSec != null) optimistic.sections + (row.id to prevSec)
                    else optimistic.sections - row.id
                s.notify(e.notice().loc)
            }
        }
    }

    fun renameOptimistically(row: Obj, cleanTitle: String) {
        val originalTitle = s.optimisticTitleFor(row.id) ?: row.title
        s.beginOptimisticRename(row.id, cleanTitle)
        browser.patchRow(row.id) { Obj(it + fields("title" to cleanTitle)) }
        scope.launch {
            try {
                s.postDirect(action("rename", "thread" to row.id, "text" to cleanTitle))
                s.commitOptimisticRename(row.id)
                reloadAll()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                s.revertOptimisticRename(row.id, originalTitle)
                browser.patchRow(row.id) { Obj(it + fields("title" to originalTitle)) }
                s.notify(e.notice().loc)
            }
        }
    }

    val statusLabels = listOf("全部", "运行中", "待处理", "异常", "未读", "空闲")
    val hasActiveFilter =
        project != null ||
            sectionFilter != null ||
            requestedGrouping != "不分组" ||
            (filters && status != "全部") ||
            sortOrder == "created"
    val activeSectionObj = customSections.firstOrNull { it.id == sectionFilter }
    val searchPlaceholder =
        when {
            activeSectionObj != null -> "在分区「%s」中搜索…".loc(activeSectionObj.name)
            project != null -> "在「%s」中搜索…".loc(snap.projectName(project.orEmpty()))
            else -> "搜索会话或工作区…".loc
        }

    // Track group item indices for "定位分组" smooth scrolling
    val groupScrollIndices = remember { mutableMapOf<String, Int>() }
    val topBarHeight = 60.dp
    val listItemHeightCache = remember { FloatArray(3) }
    val listScrollOffsetPxProvider: () -> Float =
        remember(list, density) {
            {
                val visible = list.layoutInfo.visibleItemsInfo
                for (info in visible) {
                    val idx = info.index
                    if (idx in 0..2 && info.size > 0) {
                        listItemHeightCache[idx] = info.size.toFloat()
                    }
                }
                val fallbackItemPx = with(density) { 64.dp.toPx() }
                val h0 =
                    if (listItemHeightCache[0] > 0f) listItemHeightCache[0]
                    else with(density) { 52.dp.toPx() }
                val h1 =
                    if (listItemHeightCache[1] > 0f) listItemHeightCache[1] else fallbackItemPx
                val h2 =
                    if (listItemHeightCache[2] > 0f) listItemHeightCache[2] else fallbackItemPx
                when (val idx = list.firstVisibleItemIndex) {
                    0 -> list.firstVisibleItemScrollOffset.toFloat()
                    1 -> h0 + list.firstVisibleItemScrollOffset.toFloat()
                    2 -> h0 + h1 + list.firstVisibleItemScrollOffset.toFloat()
                    else ->
                        h0 +
                            h1 +
                            h2 +
                            (idx - 2).coerceAtLeast(1) * fallbackItemPx +
                            list.firstVisibleItemScrollOffset.toFloat()
                }
            }
        }

    Box(Modifier.fillMaxSize().background(paint.canvas)) {
        ModexPullToRefreshBox(
            isRefreshing = refreshing,
            onRefresh = {
                refreshTriggerToken++
                scope.launch {
                    refreshing = true
                    try {
                        reloadAll(userInitiated = true)
                    } finally {
                        refreshing = false
                    }
                }
            },
            state = pullRefreshState,
            refreshTriggerToken = refreshTriggerToken,
            topBarHeight = topBarHeight,
            isDark = paint.dark,
            hapticEnabled = p.bool("haptic", true),
            listScrollOffsetPxProvider = listScrollOffsetPxProvider,
            modifier = Modifier.fillMaxSize(),
            topBarOverlay = {
                // Sticky Compact Top Bar with draw-phase fading centered HostTitle + hairline divider.
                // Hosted below the Modex Blue Gradient Spring canvas so scrolled cards pass cleanly behind
                // the Top Bar while the blooming/lifting Modex logo floats freely unobstructed.
                Box(
                    Modifier.align(Alignment.TopCenter)
                        .fillMaxWidth()
                        .height(topBarHeight)
                        .background(paint.canvas)
                ) {
                    Row(
                        Modifier.fillMaxSize().padding(horizontal = 16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box {
                            RoundButton(RI.Settings, "设置".loc) { s.modal = "settings" }
                            AppUpdateBadgeDot(Modifier.align(Alignment.TopEnd))
                        }
                        Box(
                            Modifier.weight(1f)
                                .padding(horizontal = 8.dp)
                                .graphicsLayer {
                                    val a = inlineTitleAlphaProvider()
                                    alpha = a
                                    translationY = (1f - a) * 8.dp.toPx()
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            HostTitle(vm, collapsed = true, gestureEnabled = inlineTitleEnabled) {
                                s.modal = if (s.isDemo) "settings" else "hosts"
                            }
                        }
                        Box(
                            Modifier.size(43.dp)
                                .shadow(
                                    3.dp,
                                    CircleShape,
                                    ambientColor = Color.Black.copy(alpha = 0.15f),
                                    spotColor = Color.Black.copy(alpha = 0.09f),
                                )
                                .clip(CircleShape)
                                .background(paint.card)
                                .border(0.65.dp, paint.line, CircleShape)
                                .combinedClickable(
                                    onClick = { triggerNewChat() },
                                    onLongClick = {
                                        if (p.bool("haptic", true)) {
                                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        }
                                        if (s.access.full) s.draft("") else s.notify(Fault.DENIED.note.loc)
                                    },
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            Glyph(
                                RI.Add,
                                if (s.access.full) paint.accent else paint.muted,
                                24,
                                "新建会话".loc,
                            )
                        }
                    }
                    Box(
                        Modifier.fillMaxWidth()
                            .height(0.6.dp)
                            .align(Alignment.BottomCenter)
                            .graphicsLayer { alpha = topBarDividerAlphaProvider() }
                            .background(paint.line)
                    )
                }
            },
        ) {
            LazyColumn(
                Modifier.fillMaxSize(),
                state = list,
                contentPadding = PaddingValues(16.dp, topBarHeight + 3.dp, 16.dp, 100.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                    var itemCursor = 0
                    fun nextIdx(): Int = itemCursor++

                    nextIdx()
                    item("main") {
                        Box(Modifier.graphicsLayer { alpha = largeTitleAlphaProvider() }) {
                            HostTitle(vm, collapsed = false, gestureEnabled = largeTitleEnabled) {
                                s.modal = if (s.isDemo) "settings" else "hosts"
                            }
                        }
                    }

                    if (s.isDemo) {
                        nextIdx()
                        item("demo_banner") {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(14.dp))
                                    .background(paint.accent.copy(alpha = if (paint.dark) 0.14f else 0.08f))
                                    .border(
                                        0.75.dp,
                                        paint.accent.copy(alpha = 0.28f),
                                        RoundedCornerShape(14.dp),
                                    )
                                    .padding(horizontal = 12.dp, vertical = 9.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(9.dp),
                            ) {
                                Glyph(RI.PlayCircle, paint.accent, 18)
                                Column(
                                    Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(1.dp),
                                ) {
                                    Label("离线演示模式".loc, 13, paint.ink, bold = true, lines = 1)
                                    Label("模拟本地运行 · 无需电脑".loc, 11, paint.sub, lines = 1)
                                }
                                Row(
                                    Modifier.clip(CircleShape)
                                        .background(paint.brand)
                                        .clickable { vm.exitDemoMode() }
                                        .padding(horizontal = 11.dp, vertical = 5.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Label("退出体验".loc, 12, Color.White, bold = true, lines = 1)
                                }
                            }
                        }
                    }

                    if (s.access.full) {
                        nextIdx()
                        item("quota") { QuotaStrip(s) { s.modal = "limits" } }
                    } else {
                        nextIdx()
                        item("access") {
                            Line(
                                if (s.access.changed) "账号已切换，请下拉刷新".loc
                                else "请更新电脑上的 Modex 网关以解锁完整控制".loc,
                                icon = RI.VerifiedUser,
                                tint = paint.sub,
                            ) {
                                s.modal = "settings"
                            }
                        }
                    }

                    // Inline bordered orange warning card when session exists + issue present
                    if (vm.issue != null && (all.isNotEmpty() || snap.connected)) {
                        nextIdx()
                        item("offline_inline") {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(paint.orange.copy(alpha = 0.10f))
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
                                    vm.issue.orEmpty(),
                                    12,
                                    paint.ink,
                                    lines = 2,
                                    modifier = Modifier.weight(1f),
                                )
                                TextButton(
                                    onClick = {
                                        vm.reconnectNow()
                                        cycle++
                                    },
                                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                ) {
                                    Label("刷新".loc, 12, paint.accent, bold = true)
                                }
                            }
                        }
                    }

                    if (snap.projectsPartial) {
                        nextIdx()
                        item("partial") {
                            Label("项目列表未完整载入。仍可打开已有对话，下拉刷新可重试。".loc, 13, paint.orange)
                        }
                    }

                    // Running banner including both active chats AND activeTerminals
                    val activeChatsCount = snap.chats.count { it.flag("active") }
                    val activeTerminalsCount = snap.activeTerminals
                    if (s.access.full && (activeChatsCount > 0 || activeTerminalsCount > 0)) {
                        val runningLabel =
                            when {
                                activeChatsCount > 0 && activeTerminalsCount > 0 ->
                                    "%d 个对话 · %d 个后台命令运行中".loc(
                                        activeChatsCount,
                                        activeTerminalsCount,
                                    )
                                activeChatsCount > 0 ->
                                    if (snap.cursor.isEmpty()) "%d 个对话运行中".loc(activeChatsCount)
                                    else "最近有 %d 个对话运行中".loc(activeChatsCount)
                                else -> "%d 个后台命令运行中".loc(activeTerminalsCount)
                            }
                        nextIdx()
                        item("running") {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(CircleShape)
                                    .background(paint.card)
                                    .border(0.8.dp, paint.accent.copy(alpha = 0.28f), CircleShape)
                                    .clickable { s.modal = "tasks" }
                                    .padding(horizontal = 13.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                CircularProgressIndicator(
                                    Modifier.size(13.dp),
                                    color = paint.green,
                                    strokeWidth = 1.6.dp,
                                )
                                Label(runningLabel, 12, paint.ink, bold = true, lines = 1, modifier = Modifier.weight(1f))
                                Label("查看 ›".loc, 12, paint.accent, bold = true)
                            }
                        }
                    }

                    if (filters && all.isNotEmpty()) {
                        nextIdx()
                        item("filters") {
                            Row(
                                Modifier.horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(7.dp),
                            ) {
                                statusLabels.forEach { name ->
                                    val count = sectionMatches.count { it.matches(name) }
                                    val suffix =
                                        if (count == 0 && name != "全部") ""
                                        else
                                            " $count" +
                                                if (name == "全部" && browser.next.isNotBlank()) "+"
                                                else ""
                                    Pill(
                                        name.loc + suffix,
                                        name == status,
                                        if (name == status) paint.accent else paint.sub,
                                    ) {
                                        status = if (name == status) "全部" else name
                                    }
                                }
                            }
                        }
                    }

                    // Cross-project pending-approval amber banner + Upgraded project filter capsule
                    if (project != null) {
                        val activeProjId = project.orEmpty()
                        val otherAttention =
                            computeCrossProjectAttentionCount(
                                loaded = all,
                                activeProject = activeProjId,
                                serverPendingAttention = snap.pendingAttention,
                            )
                        if (otherAttention > 0) {
                            nextIdx()
                            item("other_attention") {
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(CircleShape)
                                        .background(paint.amber.copy(alpha = 0.12f))
                                        .border(0.8.dp, paint.amber.copy(alpha = 0.36f), CircleShape)
                                        .clickable {
                                            project = null
                                            p.set("statusBar", true)
                                            status = "待处理"
                                        }
                                        .padding(horizontal = 13.dp, vertical = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Glyph(RI.ErrorOutline, paint.amber, 15)
                                    Label(
                                        "其他工作区有 %d 个待处理".loc(otherAttention),
                                        12,
                                        paint.ink,
                                        bold = true,
                                        lines = 1,
                                        modifier = Modifier.weight(1f),
                                    )
                                    Label("查看 ›".loc, 12, paint.amber, bold = true)
                                }
                            }
                        }

                        nextIdx()
                        item("project_capsule") {
                            var projMenuOpen by remember { mutableStateOf(false) }
                            val moreSuffix = if (browser.next.isNotBlank()) "+" else ""
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(CircleShape)
                                    .background(paint.card)
                                    .border(0.8.dp, paint.accent.copy(alpha = 0.30f), CircleShape)
                                    .padding(horizontal = 12.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Box {
                                    Row(
                                        Modifier.clickable { projMenuOpen = true },
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                                    ) {
                                        Glyph(
                                            if (activeProjId.isEmpty()) RI.Forum else RI.Folder,
                                            paint.accent,
                                            14,
                                        )
                                        Label(
                                            snap.projectName(activeProjId),
                                            13,
                                            paint.ink,
                                            bold = true,
                                            mono = activeProjId.isNotEmpty(),
                                            lines = 1,
                                            modifier = Modifier.widthIn(max = 165.dp),
                                        )
                                        Glyph(RI.KeyboardArrowDown, paint.sub, 15)
                                    }
                                    DropdownMenu(
                                        expanded = projMenuOpen,
                                        onDismissRequest = { projMenuOpen = false },
                                        modifier = Modifier.heightIn(max = 380.dp),
                                        containerColor = paint.card,
                                    ) {
                                        MenuEntry("全部对话".loc, RI.Apps) {
                                            project = null
                                            status = "全部"
                                            projMenuOpen = false
                                        }
                                        DividerLine()
                                        projects.forEach { proj ->
                                            MenuEntry(
                                                proj.label,
                                                if (proj.id == project) RI.Check
                                                else if (proj.id.isEmpty()) RI.Forum else RI.FolderOpen,
                                            ) {
                                                project = proj.id
                                                projMenuOpen = false
                                            }
                                        }
                                        DividerLine()
                                        MenuEntry(
                                            "最近活跃".loc,
                                            if (sortOrder == "updated") RI.Check else RI.Schedule,
                                        ) {
                                            p.sortOrder = "updated"
                                            projMenuOpen = false
                                        }
                                        MenuEntry(
                                            "创建时间".loc,
                                            if (sortOrder == "created") RI.Check else RI.CalendarToday,
                                        ) {
                                            p.sortOrder = "created"
                                            projMenuOpen = false
                                        }
                                    }
                                }
                                Spacer(Modifier.weight(1f))
                                Label(
                                    "%d%s 个会话".loc(sectionMatches.size, moreSuffix),
                                    11,
                                    paint.sub,
                                    lines = 1,
                                )
                                Box(
                                    Modifier.size(22.dp)
                                        .clip(CircleShape)
                                        .clickable { project = null },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Glyph(RI.Cancel, paint.sub, 16, "退出项目筛选".loc)
                                }
                            }
                        }
                    }

                    // Active Section Filter Capsule
                    if (activeSectionObj != null) {
                        nextIdx()
                        item("section_capsule") {
                            var secMenuOpen by remember { mutableStateOf(false) }
                            val secTint = paint.sectionTint(activeSectionObj.color)
                            val moreSuffix = if (browser.next.isNotBlank()) "+" else ""
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(CircleShape)
                                    .background(paint.card)
                                    .border(0.8.dp, secTint.copy(alpha = 0.35f), CircleShape)
                                    .padding(horizontal = 12.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Box {
                                    Row(
                                        Modifier.clickable { secMenuOpen = true },
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                                    ) {
                                        Glyph(Icons.AutoMirrored.Rounded.Label, secTint, 14)
                                        Label(
                                            activeSectionObj.name,
                                            13,
                                            paint.ink,
                                            bold = true,
                                            lines = 1,
                                        )
                                        Glyph(RI.KeyboardArrowDown, paint.sub, 15)
                                    }
                                    DropdownMenu(
                                        expanded = secMenuOpen,
                                        onDismissRequest = { secMenuOpen = false },
                                        containerColor = paint.card,
                                    ) {
                                        MenuEntry("全部分区".loc, RI.ViewAgenda) {
                                            sectionFilter = null
                                            secMenuOpen = false
                                        }
                                        DividerLine()
                                        customSections.forEach { sec ->
                                            MenuEntry(
                                                sec.name,
                                                if (sec.id == sectionFilter) RI.Check else Icons.AutoMirrored.Rounded.Label,
                                            ) {
                                                sectionFilter = sec.id
                                                secMenuOpen = false
                                            }
                                        }
                                        if (s.access.full) {
                                            DividerLine()
                                            MenuEntry("管理分区…".loc, RI.Settings) {
                                                secMenuOpen = false
                                                showSectionManager = true
                                            }
                                        }
                                    }
                                }
                                Spacer(Modifier.weight(1f))
                                Label(
                                    "%d%s 个会话".loc(sectionMatches.size, moreSuffix),
                                    11,
                                    paint.sub,
                                    lines = 1,
                                )
                                Box(
                                    Modifier.size(22.dp)
                                        .clip(CircleShape)
                                        .clickable { sectionFilter = null },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Glyph(RI.Cancel, paint.sub, 16, "退出分区筛选".loc)
                                }
                            }
                        }
                    }

                    // Offline error card / 4-card pulsing skeleton when list is empty & syncing/offline
                    if (!snap.connected && all.isEmpty() && vm.issue != null) {
                        nextIdx()
                        item("offline_card") {
                            HomeOfflineErrorCard(
                                hostName = s.host,
                                error = vm.issue.orEmpty(),
                                retrying = retryingOffline,
                                onRetry = {
                                    if (retryingOffline) return@HomeOfflineErrorCard
                                    retryingOffline = true
                                    scope.launch {
                                        try {
                                            vm.reconnectNow()
                                            reloadAll(userInitiated = true)
                                        } finally {
                                            retryingOffline = false
                                        }
                                    }
                                },
                                onSwitchHost =
                                    if (vm.hosts.devices.size > 1) ({ s.modal = "hosts" }) else null,
                            )
                        }
                    } else if (all.isEmpty() && (vm.loading || refreshing || browser.loading)) {
                        nextIdx()
                        item("skeleton_loading") { HomeRefreshingSkeletonView() }
                    }

                    // Group Locator Menu & Expand/Collapse All Bar
                    if (grouping != "不分组" && groups.size > 1) {
                        val allClosed = groups.all { it in hidden }
                        nextIdx()
                        item("allgroups") {
                            var locatorOpen by remember { mutableStateOf(false) }
                            Row(
                                Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Box {
                                    Row(
                                        Modifier.clip(CircleShape)
                                            .clickable { locatorOpen = true }
                                            .padding(horizontal = 4.dp, vertical = 4.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                                    ) {
                                        Glyph(Icons.AutoMirrored.Rounded.List, paint.accent, 15)
                                        Label("定位分组".loc, 13, paint.accent, bold = true)
                                    }
                                    DropdownMenu(
                                        expanded = locatorOpen,
                                        onDismissRequest = { locatorOpen = false },
                                        modifier = Modifier.heightIn(max = 360.dp),
                                        containerColor = paint.card,
                                    ) {
                                        groups.forEach { grp ->
                                            val labelText =
                                                if (grouping == "项目") snap.projectName(grp)
                                                else grp.loc
                                            MenuEntry(
                                                "$labelText (${buckets[grp]?.size ?: 0})",
                                                if (grouping == "项目") RI.FolderOpen else RI.Adjust,
                                            ) {
                                                locatorOpen = false
                                                hidden = hidden - grp
                                                groupScrollIndices[grp]?.let { idx ->
                                                    scope.launch { list.animateScrollToItem(idx) }
                                                }
                                            }
                                        }
                                    }
                                }
                                Spacer(Modifier.weight(1f))
                                Label(
                                    if (allClosed) "全部展开".loc else "全部收起".loc,
                                    13,
                                    paint.accent,
                                    bold = true,
                                    modifier =
                                        Modifier.clickable {
                                                hidden =
                                                    if (allClosed) emptySet() else groups.toSet()
                                            }
                                            .padding(4.dp),
                                )
                            }
                        }
                    }

                    groupScrollIndices.clear()
                    val allClosedState = groups.isNotEmpty() && groups.all { it in hidden }

                    for (group in groups) {
                        val rows = buckets.getValue(group)
                        if (grouping != "不分组") {
                            val headerIndex = nextIdx()
                            groupScrollIndices[group] = headerIndex
                            item("group:$group") {
                                GroupLine(
                                    s = s,
                                    id = group,
                                    rows = rows,
                                    project = grouping == "项目",
                                    collapsed = group in hidden,
                                    allGroupIds = groups,
                                    allCollapsed = allClosedState,
                                    isHighlighted = highlightedGroupKey == group,
                                    toggle = {
                                        hidden =
                                            if (group in hidden) hidden - group else hidden + group
                                    },
                                    toggleAll = {
                                        hidden =
                                            if (allClosedState) emptySet() else groups.toSet()
                                    },
                                    filter = { project = group },
                                    onMovedFolder = { movedId ->
                                        highlightedGroupKey = movedId
                                        scope.launch {
                                            delay(120L)
                                            groupScrollIndices[movedId]?.let { idx ->
                                                list.animateScrollToItem(idx)
                                            }
                                            delay(1400L)
                                            if (highlightedGroupKey == movedId) {
                                                highlightedGroupKey = null
                                            }
                                        }
                                    },
                                    onReorderProject = { projId, beforeProjId ->
                                        scope.launch {
                                            try {
                                                s.postDirect(
                                                    action(
                                                        "reorderProject",
                                                        "project" to projId,
                                                        "entry" to beforeProjId,
                                                    )
                                                )
                                                reloadAll()
                                            } catch (e: CancellationException) {
                                                throw e
                                            } catch (_: Exception) {
                                                // Older gateway without project/move keeps local order
                                            }
                                        }
                                    },
                                    onRenameProject = { projId, curName ->
                                        renamingProject = projId to curName
                                    },
                                )
                            }
                        }

                        if (grouping == "不分组" || group !in hidden) {
                            val isOverflowingProject =
                                grouping == "项目" && rows.size > DEFAULT_PROJECT_ROW_LIMIT
                            val isExpanded = group in expandedOverflow
                            val visibleRows =
                                if (isOverflowingProject && !isExpanded) {
                                    rows.take(DEFAULT_PROJECT_ROW_LIMIT)
                                } else rows
                            val hiddenRows =
                                if (isOverflowingProject && !isExpanded) {
                                    rows.drop(DEFAULT_PROJECT_ROW_LIMIT)
                                } else emptyList()

                            itemCursor += visibleRows.size
                            items(visibleRows, key = { "row:" + it.id }) { row ->
                                val effSecId = optimistic.effectiveSectionId(row)
                                val secObj =
                                    if (effSecId != null && effSecId != PINNED_SECTION_ID) {
                                        customSections.firstOrNull { it.id == effSecId }
                                    } else null
                                val rowIsBranch =
                                    row.flag("fork") ||
                                        row.str("forkParentId").isNotBlank() ||
                                        BranchHints.digest(row.id) in branchesSet

                                ConversationCard(
                                    s = s,
                                    row = row,
                                    archived = false,
                                    pinned = optimistic.isPinned(row, s),
                                    tray = tray,
                                    projectFilter = project,
                                    hideProjectTag = grouping == "项目",
                                    sortOrder = sortOrder,
                                    section = secObj,
                                    effectiveSectionId = effSecId,
                                    customSections = customSections,
                                    isBranch = rowIsBranch,
                                    isRecentlyReturned = s.recentlyReturnedId == row.id,
                                    onTogglePin = { togglePinFor(row) },
                                    onOptimisticRename = { newTitle ->
                                        renameOptimistically(row, newTitle)
                                    },
                                    onMoveSection = { targetSec -> moveSectionFor(row, targetSec) },
                                    onQuickCreateSectionAndMove = { targetChat ->
                                        quickCreateSectionChat = targetChat
                                    },
                                    onMutated = { cycle++ },
                                    filter = { project = it },
                                )
                            }

                            if (isOverflowingProject) {
                                nextIdx()
                                item("overflow:$group") {
                                    ConversationOverflowRow(
                                        hiddenChats = hiddenRows,
                                        isExpanded = isExpanded,
                                    ) {
                                        expandedOverflow =
                                            if (isExpanded) expandedOverflow - group
                                            else expandedOverflow + group
                                    }
                                }
                            }
                        }
                    }

                    if (
                        s.access.full &&
                            browser.next.isBlank() &&
                            q.isEmpty() &&
                            project == null &&
                            sectionFilter == null &&
                            status == "全部" &&
                            !browser.loading
                    ) {
                        val archiveFooterLabel =
                            snap.archivedCount?.let { "已归档会话 (%d)".loc(it) }
                                ?: "已归档会话".loc
                        nextIdx()
                        item("archived") {
                            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                TextButton(onClick = { s.modal = "archive" }) {
                                    Glyph(RI.Archive, paint.sub, 17)
                                    Spacer(Modifier.width(6.dp))
                                    Label(archiveFooterLabel, 14, paint.sub)
                                    Spacer(Modifier.width(3.dp))
                                    Glyph(RI.ChevronRight, paint.muted, 15)
                                }
                            }
                        }
                    }

                    nextIdx()
                    item("footer") {
                        when {
                            browser.loading -> Busy()
                            browser.error != null ->
                                EmptyView("暂时无法读取会话".loc, browser.error.orEmpty()) {
                                    scope.launch { browser.fetch() }
                                }
                            browser.next.isNotBlank() ->
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                    TextButton(onClick = { scope.launch { browser.fetch() } }) {
                                        Text("加载更多会话".loc)
                                    }
                                }
                            ordered.isEmpty() && (snap.connected || vm.issue == null) ->
                                Column(
                                    Modifier.fillMaxWidth(),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                ) {
                                    if (filters && status != "全部") {
                                        TextButton(onClick = { status = "全部" }) {
                                            Label("清除状态筛选".loc, 13, paint.accent, bold = true)
                                        }
                                    }
                                    EmptyView(
                                        if (all.isEmpty() && q.isEmpty()) "暂无对话".loc
                                        else "没有匹配的会话".loc,
                                        if (all.isEmpty() && q.isEmpty())
                                            "从右上角新建，或在电脑上打开 Codex".loc
                                        else "",
                                    )
                                }
                        }
                    }
                }
        }

        // Right-bottom floating buttons stack: Scroll-direction Edge Jump + Optional Quick New Chat FAB
        Column(
            modifier =
                Modifier.align(Alignment.BottomEnd)
                    .padding(end = 16.dp, bottom = 74.dp),
            horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
                    if (p.bool("jump", true)) {
                        ListEdgeJumpFloatingButton(
                            listState = list,
                            suppressed = searchFocused,
                            hapticEnabled = p.bool("haptic", true),
                        )
                    }

                    if (p.floatingNewChat && !searchFocused && s.access.full) {
                        Box {
                            Box(
                                Modifier.size(48.dp)
                                    .shadow(8.dp, CircleShape, spotColor = paint.brand.copy(alpha = 0.35f))
                                    .clip(CircleShape)
                                    .background(paint.brand)
                                    .border(0.8.dp, Color.White.copy(alpha = 0.22f), CircleShape)
                                    .combinedClickable(
                                        onClick = {
                                            if (p.bool("haptic", true)) {
                                                haptic.performHapticFeedback(
                                                    HapticFeedbackType.LongPress
                                                )
                                            }
                                            triggerNewChat()
                                        },
                                        onLongClick = {
                                            if (p.bool("haptic", true)) {
                                                haptic.performHapticFeedback(
                                                    HapticFeedbackType.LongPress
                                                )
                                            }
                                            quickNewMenuOpen = true
                                        },
                                    ),
                                contentAlignment = Alignment.Center,
                            ) {
                                Glyph(RI.Add, Color.White, 22, "新建会话".loc)
                            }
                            DropdownMenu(
                                expanded = quickNewMenuOpen,
                                onDismissRequest = { quickNewMenuOpen = false },
                                containerColor = paint.card,
                            ) {
                                MenuEntry("独立会话".loc, RI.Forum) {
                                    quickNewMenuOpen = false
                                    s.draft("")
                                }
                                val quickProjects =
                                    projects.filter { it.id.isNotEmpty() && !it.flag("unavailable") }.take(4)
                                if (quickProjects.isNotEmpty()) {
                                    DividerLine()
                                    quickProjects.forEach { proj ->
                                        MenuEntry(proj.label, RI.Folder) {
                                            quickNewMenuOpen = false
                                            p.lastProjectId = proj.id
                                            s.draft(proj.id)
                                        }
                                    }
                                }
                                DividerLine()
                                MenuEntry("选择全部工作区…".loc, RI.Apps) {
                                    quickNewMenuOpen = false
                                    s.modal = "new"
                                }
                            }
                        }
                    }
                }

                // Bottom Separated Filter Button (w/ active indigo dot) + Contextual Search Bar
                Row(
                    Modifier.align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box {
                        Box(
                            Modifier.size(46.dp)
                                .shadow(8.dp, CircleShape, spotColor = Color.Black.copy(alpha = 0.14f))
                                .clip(CircleShape)
                                .background(paint.card.copy(alpha = 0.96f))
                                .border(0.75.dp, paint.line, CircleShape)
                                .clickable {
                                    focus.clearFocus()
                                    filterMenuOpen = true
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Glyph(
                                RI.FilterList,
                                if (hasActiveFilter) paint.accent else paint.ink,
                                21,
                                "项目筛选".loc,
                            )
                            if (hasActiveFilter) {
                                Box(
                                    Modifier.align(Alignment.TopEnd)
                                        .padding(top = 9.dp, end = 9.dp)
                                        .size(7.dp)
                                        .clip(CircleShape)
                                        .background(paint.accent)
                                )
                            }
                        }

                        DropdownMenu(
                            expanded = filterMenuOpen,
                            onDismissRequest = {
                                filterMenuOpen = false
                                sectionSubmenuOpen = false
                            },
                            modifier = Modifier.heightIn(max = 480.dp),
                            containerColor = paint.card,
                        ) {
                            // Grouping
                            listOf("不分组", "项目", "状态").forEach { grp ->
                                MenuEntry(
                                    grp.loc,
                                    if (grp == requestedGrouping) RI.Check
                                    else Icons.AutoMirrored.Rounded.List,
                                ) {
                                    p.set("grouping", grp)
                                    filterMenuOpen = false
                                    hidden = emptySet()
                                    expandedOverflow = emptySet()
                                }
                            }
                            DividerLine()
                            // Sort order
                            MenuEntry(
                                "按最近活跃排序".loc,
                                if (sortOrder == "updated") RI.Check else RI.Schedule,
                            ) {
                                p.sortOrder = "updated"
                                filterMenuOpen = false
                            }
                            MenuEntry(
                                "按创建时间排序".loc,
                                if (sortOrder == "created") RI.Check else RI.CalendarToday,
                            ) {
                                p.sortOrder = "created"
                                filterMenuOpen = false
                            }
                            DividerLine()
                            // Quick view toggles
                            MenuEntry(
                                "状态筛选".loc,
                                if (filters) RI.CheckBox else RI.CheckBoxOutlineBlank,
                            ) {
                                p.set("statusBar", !filters)
                                if (filters) status = "全部"
                                filterMenuOpen = false
                            }
                            MenuEntry(
                                "项目聚合".loc,
                                if (p.bool("projectTap")) RI.CheckBox else RI.CheckBoxOutlineBlank,
                            ) {
                                p.set("projectTap", !p.bool("projectTap"))
                                filterMenuOpen = false
                            }
                            MenuEntry(
                                "分支标签".loc,
                                if (p.bool("branches", true)) RI.CheckBox
                                else RI.CheckBoxOutlineBlank,
                            ) {
                                p.set("branches", !p.bool("branches", true))
                                filterMenuOpen = false
                            }
                            // Sections
                            if (s.access.full && snap.hasSections) {
                                DividerLine()
                                MenuEntry(
                                    if (activeSectionObj != null) "分区：%s".loc(activeSectionObj.name)
                                    else "分区".loc,
                                    Icons.AutoMirrored.Rounded.Label,
                                ) {
                                    sectionSubmenuOpen = !sectionSubmenuOpen
                                }
                                if (sectionSubmenuOpen) {
                                    MenuEntry(
                                        "全部分区".loc,
                                        if (sectionFilter == null) RI.Check else RI.ViewAgenda,
                                    ) {
                                        sectionFilter = null
                                        filterMenuOpen = false
                                        sectionSubmenuOpen = false
                                    }
                                    customSections.forEach { sec ->
                                        val cnt =
                                            all.count { optimistic.effectiveSectionId(it) == sec.id }
                                        val suffix = if (cnt > 0) "  $cnt" else ""
                                        MenuEntry(
                                            sec.name + suffix,
                                            if (sec.id == sectionFilter) RI.Check else Icons.AutoMirrored.Rounded.Label,
                                        ) {
                                            sectionFilter = sec.id
                                            filterMenuOpen = false
                                            sectionSubmenuOpen = false
                                        }
                                    }
                                    MenuEntry("管理分区…".loc, RI.Settings) {
                                        filterMenuOpen = false
                                        sectionSubmenuOpen = false
                                        showSectionManager = true
                                    }
                                }
                            }
                            DividerLine()
                            // Projects
                            MenuEntry(
                                "全部对话".loc,
                                if (project == null && sectionFilter == null) RI.Check else RI.Apps,
                            ) {
                                project = null
                                sectionFilter = null
                                status = "全部"
                                filterMenuOpen = false
                            }
                            projects.forEach { proj ->
                                val cnt = all.count { it.str("project") == proj.id }
                                val suffix =
                                    if (cnt > 0) "  $cnt${if (browser.next.isNotBlank()) "+" else ""}"
                                    else ""
                                MenuEntry(
                                    proj.label + suffix,
                                    if (proj.id == project) RI.Check
                                    else if (proj.id.isEmpty()) RI.Forum else RI.FolderOpen,
                                ) {
                                    project = proj.id
                                    filterMenuOpen = false
                                }
                            }
                            if (s.access.full) {
                                DividerLine()
                                val archiveLabel =
                                    snap.archivedCount?.let { "已归档 (%d)".loc(it) } ?: "已归档".loc
                                MenuEntry(archiveLabel, RI.Archive) {
                                    s.modal = "archive"
                                    filterMenuOpen = false
                                }
                            }
                            DividerLine()
                            MenuEntry("刷新".loc, RI.Refresh) {
                                filterMenuOpen = false
                                scope.launch { reloadAll(userInitiated = true) }
                            }
                        }
                    }

                    Input(
                        value = search,
                        onChange = { search = it },
                        placeholder = searchPlaceholder,
                        modifier =
                            Modifier.weight(1f)
                                .shadow(8.dp, CircleShape, spotColor = Color.Black.copy(alpha = 0.14f))
                                .onFocusChanged { searchFocused = it.isFocused },
                        search = true,
                        background = paint.card.copy(alpha = 0.965f),
                    )
                }

        // Top 1.8s host switch toast banner
        HostSwitchToastBanner(vm.switchBannerText)
    }

    if (showSectionManager) {
        val sectionCounts =
            all.mapNotNull { optimistic.effectiveSectionId(it) }.groupingBy { it }.eachCount()
        SectionManagementSheet(
            s = s,
            counts = sectionCounts,
            onRefresh = { reloadAll() },
            dismiss = { showSectionManager = false },
        )
    }

    quickCreateSectionChat?.let { targetChat ->
        EditDialog(
            title = "新建分区".loc,
            old = "",
            prompt = "输入分区名称（创建后自动移入）".loc,
            dismiss = { quickCreateSectionChat = null },
            max = 64,
        ) { rawName ->
            quickCreateSectionChat = null
            val clean = sanitizeSingleLineTitle(rawName)
            if (clean.isNotEmpty() && s.access.full) {
                scope.launch {
                    try {
                        val receipt = s.postDirect(action("createSection", "text" to clean))
                        val newSectionId = receipt.outcome.orEmpty()
                        if (newSectionId.isNotEmpty()) {
                            s.postDirect(
                                action(
                                    "moveSection",
                                    "thread" to targetChat.id,
                                    "turn" to "",
                                    "entry" to newSectionId,
                                )
                            )
                        }
                        reloadAll()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        s.notify(e.notice().loc)
                    }
                }
            }
        }
    }

    renamingProject?.let { (projId, curName) ->
        EditDialog(
            title = "重命名项目".loc,
            old = curName,
            prompt = "输入项目名称".loc,
            dismiss = { renamingProject = null },
            max = 64,
        ) { rawName ->
            renamingProject = null
            val clean = sanitizeSingleLineTitle(rawName)
            if (clean.isNotEmpty() && clean != curName && s.access.full) {
                scope.launch {
                    try {
                        s.postDirect(
                            action("renameProject", "project" to projId, "text" to clean)
                        )
                        reloadAll()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        s.notify(e.notice().loc)
                    }
                }
            }
        }
    }
}
