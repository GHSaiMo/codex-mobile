package page.modex.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.CallSplit
import androidx.compose.material.icons.automirrored.rounded.ViewSidebar
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

@Composable
fun ChatPage(s: Session, row: Obj) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val room = s.room ?: return
    val t = room.timeline
    val ctx = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val foreground = s.mobile.foreground

    // Managers scoped to this chat room and disposed cleanly when leaving
    val dictationManager = remember(room) { ModexAudioDictationManager(ctx) }
    val realtimeManager = remember(room) { ModexRealtimeVoiceManager(ctx) }

    DisposableEffect(room) {
        onDispose {
            room.persistDraftToDisk()
            dictationManager.dispose()
            realtimeManager.dispose()
        }
    }

    DisposableEffect(lifecycleOwner, room) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                room.persistDraftToDisk()
                if (realtimeManager.isInCall) realtimeManager.endCall()
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // Clear unconfirmed optimistic preview if s.post failed and released busy
    LaunchedEffect(s.busy, room.sendingPreview) {
        val preview = room.sendingPreview
        if (!s.busy && preview != null && !preview.confirming) {
            delay(180L)
            if (!s.busy && room.sendingPreview?.id == preview.id && !room.sendingPreview!!.confirming) {
                room.sendingPreview = null
            }
        }
    }

    LaunchedEffect(foreground, room.archived) { if (foreground) room.watch() }
    LaunchedEffect(t.online, t.queueVersion, s.revision, room.archived) {
        if (t.online && !room.archived) room.reload("queue")
    }
    LaunchedEffect(t.online, t.detailsVersion, s.revision, room.archived) {
        if (t.online && !room.archived) room.reload("details")
    }
    LaunchedEffect(t.online, t.cursor, room.archived) {
        if (!room.archived) room.indexEarlier()
    }

    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val count = t.turns.size
    val dragged by list.interactionSource.collectIsDraggedAsState()
    var navigation by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }

    // Jump HUD ("第 N 轮") + 2.dp Indigo outer ring on target user bubble
    var jumpHudText by remember { mutableStateOf<String?>(null) }
    var highlightedTurnId by remember { mutableStateOf<String?>(null) }
    var jumpHudJob by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
    var highlightJob by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }

    // Popover & Hub states
    var showHub by remember { mutableStateOf(false) }
    var showGlassPopover by remember { mutableStateOf(false) }
    var plusAnchorOffset by remember { mutableStateOf<Offset?>(null) }
    var rootContainerSize by remember { mutableStateOf(IntSize.Zero) }
    val glassCallbacksHolder = remember { GlassPopoverCallbackHolder() }
    val registerGlassCallbacks =
        remember(glassCallbacksHolder) {
            { cbs: GlassPopoverCallbacks -> glassCallbacksHolder.callbacks = cbs }
        }
    var hubDocTarget by remember { mutableStateOf<Pair<String, Obj>?>(null) }
    var hubShareTarget by remember { mutableStateOf<Pair<String, Obj>?>(null) }

    val activeIndex by remember {
        derivedStateOf {
            val history = room.timeline.turns
            val before = room.earlier?.size ?: 0
            val pin = room.pinnedTurn?.let { id -> history.indexOfFirst { it.id == id } } ?: -1
            val first =
                list.layoutInfo.visibleItemsInfo.firstOrNull {
                    it.key.toString().startsWith("turn/") && it.offset + it.size > 0
                }
            before +
                when {
                    room.follow -> history.lastIndex.coerceAtLeast(0)
                    pin >= 0 -> pin
                    else -> {
                        val turnOffset = if (room.timeline.forkParentId.isNotBlank()) 2 else 1
                        ((first?.index ?: turnOffset) - turnOffset).coerceAtLeast(0)
                    }
                }
        }
    }

    fun flashJumpFeedback(turnIndex: Int, turnId: String?) {
        jumpHudJob?.cancel()
        jumpHudText = "第 %d 轮".loc(turnIndex + 1)
        jumpHudJob =
            scope.launch {
                delay(1150L)
                jumpHudText = null
            }
        if (!turnId.isNullOrBlank()) {
            highlightJob?.cancel()
            highlightedTurnId = turnId
            highlightJob =
                scope.launch {
                    delay(1800L)
                    if (highlightedTurnId == turnId) highlightedTurnId = null
                }
        }
    }

    fun bottom() {
        navigation?.cancel()
        room.pinnedTurn = null
        room.follow = true
        scope.launch {
            val extra = if (room.timeline.forkParentId.isNotBlank()) 3 else 2
            list.scrollToItem(room.timeline.turns.size + extra)
        }
    }

    fun navigate(id: String, showHud: Boolean = true) {
        navigation?.cancel()
        room.follow = false
        room.pinnedTurn = id
        navigation =
            scope.launch {
                val visited = mutableSetOf<String>()
                while (
                    room.timeline.turns.none { it.id == id } &&
                        room.timeline.cursor.isNotBlank() &&
                        room.timeline.online &&
                        visited.size < 32 &&
                        visited.add(room.timeline.cursor)
                ) room.older()
                val index = room.timeline.turns.indexOfFirst { it.id == id }
                if (index >= 0) {
                    val headerItems = if (room.timeline.forkParentId.isNotBlank()) 2 else 1
                    withFrameNanos {}
                    list.scrollToItem(index + headerItems)
                    if (showHud) {
                        val totalIdx = (room.earlier?.size ?: 0) + index
                        flashJumpFeedback(totalIdx, id)
                    }
                } else {
                    room.pinnedTurn = null
                    s.notify("未能找到该轮次，请重新加载。".loc)
                }
            }
    }

    LaunchedEffect(list) {
        snapshotFlow { Triple(list.isScrollInProgress, dragged, list.canScrollForward) }
            .collect { (moving, down, more) ->
                if (down) {
                    navigation?.cancel()
                    room.pinnedTurn = null
                    room.follow = false
                } else if (!moving && !more && room.pinnedTurn == null) room.follow = true
            }
    }
    LaunchedEffect(room.follow) {
        if (!room.follow) return@LaunchedEffect
        snapshotFlow {
                Triple(
                    room.timeline.turns.lastOrNull(),
                    room.sendingPreview,
                    list.layoutInfo.viewportEndOffset to list.canScrollForward,
                )
            }
            .collectLatest {
                withFrameNanos {}
                if (room.follow && !dragged && (room.timeline.turns.isNotEmpty() || room.sendingPreview != null)) {
                    val extra = if (room.timeline.forkParentId.isNotBlank()) 3 else 2
                    list.scrollToItem(room.timeline.turns.size + extra)
                }
            }
    }

    val focus = LocalFocusManager.current
    val imeOpen = WindowInsets.ime.getBottom(LocalDensity.current) > 0

    Box(Modifier.fillMaxSize().onSizeChanged { rootContainerSize = it }) {
        Column(Modifier.fillMaxSize()) {
            if (!compactEditing()) {
                ChatHeader(
                    room = room,
                    index = activeIndex,
                    onToggleHub = { showHub = !showHub },
                )
            }
            room.error?.let {
                Label(
                    it,
                    13,
                    paint.orange,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                    center = true,
                )
            }

            Box(Modifier.fillMaxWidth().weight(1f)) {
                LazyColumn(
                    Modifier.fillMaxSize(),
                    state = list,
                    contentPadding = PaddingValues(top = 4.dp, bottom = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (t.forkParentId.isNotBlank()) {
                        item("forkOrigin") { ForkOriginBanner(room, t.forkParentId) }
                    }
                    item("earlier") {
                        if (t.cursor.isNotEmpty())
                            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                if (room.paging) Busy()
                                else
                                    TextButton(
                                        onClick = {
                                            room.follow = false
                                            scope.launch { room.older() }
                                        }
                                    ) {
                                        Text("加载更早的消息".loc)
                                    }
                            }
                    }
                    items(t.turns, key = { "turn/" + it.id }) { turn ->
                        TurnContent(
                            room = room,
                            turn = turn,
                            highlightedTurnId = highlightedTurnId,
                        )
                    }
                    room.sendingPreview?.let { preview ->
                        item("optimistic/" + preview.id) {
                            OptimisticUserBubbleRow(preview, s.prefs)
                        }
                    }
                    item("end") {
                        val lastTurn = t.turns.lastOrNull()
                        if (t.live && lastTurn != null) {
                            ActiveTurnStatusPill(
                                turn = lastTurn,
                                hasReviews = t.reviews.isNotEmpty(),
                            )
                        }
                    }
                }

                if (count == 0 && room.sendingPreview == null) {
                    when {
                        room.local && !room.expanded ->
                            DraftLaunchpad(s, room, modifier = Modifier.fillMaxSize())
                        room.local -> Unit
                        !t.online ->
                            Box(Modifier.fillMaxWidth().align(Alignment.Center)) { Busy() }
                        else ->
                            Box(Modifier.fillMaxWidth().align(Alignment.Center)) {
                                EmptyView("暂无消息".loc)
                            }
                    }
                }

                // Floating Top "第 N 轮" Jump HUD
                androidx.compose.animation.AnimatedVisibility(
                    visible = jumpHudText != null,
                    enter = fadeIn() + slideInVertically { -it / 2 },
                    exit = fadeOut() + slideOutVertically { -it / 2 },
                    modifier = Modifier.align(Alignment.TopCenter).padding(top = 10.dp),
                ) {
                    Box(
                        Modifier.shadow(6.dp, CircleShape)
                            .clip(CircleShape)
                            .background(paint.brand)
                            .padding(horizontal = 14.dp, vertical = 6.dp)
                    ) {
                        Label(jumpHudText.orEmpty(), 12, Color.White, bold = true)
                    }
                }

                // MGY-style vertical PromptJumpStepper (replaces Rail; collapses to bottom-only when IME open)
                val showStepper =
                    s.prefs.bool("rail", true) &&
                        (room.total > 1 || (!room.follow && list.canScrollForward))
                if (showStepper) {
                    val showCompactOnly = imeOpen || room.total <= 1
                    val shouldShowCompactBottom = !room.follow && list.canScrollForward
                    if (!showCompactOnly || shouldShowCompactBottom) {
                        PromptJumpStepper(
                            currentTurn = activeIndex,
                            totalTurns = room.total,
                            isAtTop = activeIndex <= 0 && !list.canScrollBackward,
                            isAtLastTurn = activeIndex >= room.total - 1,
                            compactBottomOnly = showCompactOnly,
                            onForceJumpTop = {
                                room.turnAt(0)?.let { navigate(it, showHud = true) }
                            },
                            onJumpPrevious = {
                                val target = (activeIndex - 1).coerceAtLeast(0)
                                room.turnAt(target)?.let { navigate(it, showHud = true) }
                            },
                            onJumpNext = {
                                val target = (activeIndex + 1).coerceAtMost((room.total - 1).coerceAtLeast(0))
                                room.turnAt(target)?.let { navigate(it, showHud = true) }
                            },
                            onForceJumpBottom = { bottom() },
                            modifier =
                                Modifier.align(Alignment.BottomEnd)
                                    .padding(end = 12.dp, bottom = 14.dp),
                        )
                    }
                }
            }

            // Floating Experimental Realtime Voice Card overlay
            ModexRealtimeVoiceCard(realtimeManager)

            // Docked Approvals (Indigo ReviewCard + Orange QuestionPanel)
            if (t.reviews.isNotEmpty() && !room.archived) {
                ReviewArea(room)
            }

            // Inline upward-expanding QueueCard (can coexist cleanly with approvals)
            if (t.online && !room.archived && room.queue["items"].rows().isNotEmpty()) {
                QueueCard(room)
            }

            if (room.archived) {
                ArchivedReadOnlyBar()
            } else {
                if (!s.prefs.floatingComposer) DividerLine()
                ComposeBar(
                    room = room,
                    dictationManager = dictationManager,
                    realtimeManager = realtimeManager,
                    showGlassPopover = showGlassPopover,
                    onToggleGlassPopover = { showGlassPopover = it },
                    onPlusAnchorPositioned = { plusAnchorOffset = it },
                    onRegisterPopoverHandlers = registerGlassCallbacks,
                )
            }
        }

        // Anchored Liquid Glass Attachment Popover (when prefs.glassAttachmentPopover == true)
        ChatAttachmentGlassPopover(
            visible = showGlassPopover,
            allowsImages = room.allowsImages,
            remainingImages = (Photo.MAX_PHOTOS - room.photos.size).coerceAtLeast(0),
            canSearchFiles = room.feature("canSearchFiles"),
            plusOffsetInRoot = plusAnchorOffset,
            rootSize = rootContainerSize,
            onDismiss = { showGlassPopover = false },
            onOpenCamera = { glassCallbacksHolder.callbacks?.onOpenCamera?.invoke() },
            onPickPhotos = { glassCallbacksHolder.callbacks?.onPickPhotos?.invoke() },
            onImportFile = { glassCallbacksHolder.callbacks?.onImportFile?.invoke() },
            onPasteClipboard = { glassCallbacksHolder.callbacks?.onPasteClipboard?.invoke() },
            onMentionFiles = { glassCallbacksHolder.callbacks?.onMentionFiles?.invoke() },
            onOpenTemplates = { glassCallbacksHolder.callbacks?.onOpenTemplates?.invoke() },
            onExpandEditor = { glassCallbacksHolder.callbacks?.onExpandEditor?.invoke() },
        )

        // Top-right Conversation Hub Popover
        ConversationHub(
            room = room,
            visible = showHub,
            onDismiss = { showHub = false },
            onOpenLatestDoc = { turnId, item -> hubDocTarget = turnId to item },
            onOpenLatestShareCard = { turnId, item -> hubShareTarget = turnId to item },
        )
    }

    fun close() {
        room.page = ""
    }
    LaunchedEffect(room.page) { if (room.page.isNotEmpty()) focus.clearFocus() }
    when (room.page) {
        "大纲" ->
            OutlineSheet(
                room,
                activeIndex,
                ::close,
                { id ->
                    close()
                    navigate(id, showHud = true)
                },
                {
                    close()
                    bottom()
                },
            )
        "上下文" -> ContextSheet(room, ::close)
        "模型" ->
            ModelsSheet(s, "选择模型与推理强度".loc, room.selected, ::close) {
                room.choose(it)
                close()
            }
        "工具" -> LibrarySheet(s, row, ::close)
        "技能" -> SkillsPicker(room, ::close)
        "详情" -> DetailsSheet(room, ::close)
        "工作区" -> Workspace(room, ::close)
        "改动" -> Changes(room, ::close)
        "目标" -> GoalSheet(room, ::close)
        "排队" -> QueueSheet(room, ::close)
        "任务" -> Terminals(s, row, ::close)
        "定时" -> Sheet("定时任务".loc, ::close) { ScrollBody { Schedules(s, row, "") } }
        "配额" -> QuotaSheet(s, ::close)
    }

    hubDocTarget?.let { (tid, item) -> ReplyDocument(room, tid, item) { hubDocTarget = null } }
    hubShareTarget?.let { (tid, item) -> ReplyCard(room, tid, item) { hubShareTarget = null } }
    room.target?.let { target -> DocumentSheet(room, target) { room.target = null } }
    room.galleryState?.let { gs -> FullScreenImageGallery(room, gs) { room.galleryState = null } }
    room.previewAttachment?.let { target ->
        val attId = target.attachmentId
        if (!attId.isNullOrBlank()) {
            AttachmentPreviewSheet(
                session = s,
                attachmentId = attId,
                fileName = target.name,
                isZip = AttachmentRules.isZipName(target.name),
                onDismiss = { room.previewAttachment = null },
            )
        } else {
            room.previewAttachment = null
        }
    }
}

@Composable
private fun ChatHeader(room: Room, index: Int, onToggleHub: () -> Unit) {
    val t = room.timeline
    val prefs = room.s.prefs
    val activeTasks = room.activeTaskCount

    Row(
        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RoundButton(RI.ChevronLeft, "返回会话".loc, paint.ink) { room.s.leaveRoom() }
        Column(
            Modifier.weight(1f).padding(horizontal = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Label(
                    room.displayTitle,
                    16,
                    bold = true,
                    lines = 1,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (room.archived) {
                    Box(
                        Modifier.clip(CircleShape)
                            .background(paint.slate.copy(alpha = 0.16f))
                            .padding(horizontal = 7.dp, vertical = 2.dp)
                    ) {
                        Label("已归档".loc, 10, paint.slate, bold = true)
                    }
                }
            }
            Row(
                Modifier.padding(top = 3.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val count = room.total
                if (count > 0) {
                    val title =
                        if (!room.knownTotal) "最近 %d 轮".loc(count)
                        else "第 %d/%d 轮".loc((index + 1).coerceAtMost(count), count)
                    Row(
                        Modifier.clip(CircleShape)
                            .background(paint.accent.copy(.1f))
                            .clickable { room.page = "大纲" }
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Label(title, 11, paint.accent, true)
                        Glyph(RI.ExpandMore, size = 15)
                    }
                }
                if (!room.local && !room.archived && prefs.showContext) {
                    ContextRingBadge(t.usage, t.online) { room.page = "上下文" }
                }
                if (t.reviews.isNotEmpty() && !room.archived) {
                    Label("等待确认".loc, 11, paint.orange, bold = true)
                }
                if (room.local) {
                    Label(
                        room.s.snapshot.projectName(room.row.str("project")),
                        12,
                        paint.sub,
                        lines = 1,
                    )
                }
            }
        }
        if (!room.local) {
            Box {
                RoundButton(
                    Icons.AutoMirrored.Rounded.ViewSidebar,
                    "会话概览".loc,
                    paint.blue,
                    action = onToggleHub,
                )
                if (activeTasks > 0 && !room.archived) {
                    Box(
                        Modifier.align(Alignment.TopEnd)
                            .offset(x = 2.dp, y = (-2).dp)
                            .sizeIn(minWidth = 16.dp, minHeight = 16.dp)
                            .clip(CircleShape)
                            .background(paint.green)
                            .padding(horizontal = 4.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Label(activeTasks.toString(), 9, Color.White, bold = true, mono = true)
                    }
                }
            }
        } else {
            Spacer(Modifier.width(43.dp))
        }
    }
}

@Composable
private fun ForkOriginBanner(room: Room, parentId: String) {
    val parentChat = remember(room.s.snapshot.chats, parentId) {
        room.s.snapshot.chats.firstOrNull { it.id == parentId }
    }
    Row(
        Modifier.fillMaxWidth()
            .padding(horizontal = 15.dp, vertical = 2.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(paint.accent.copy(alpha = 0.09f))
            .border(0.7.dp, paint.accent.copy(alpha = 0.25f), RoundedCornerShape(12.dp))
            .then(
                if (parentChat != null) Modifier.clickable { room.s.open(parentChat) } else Modifier
            )
            .padding(horizontal = 11.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Glyph(Icons.AutoMirrored.Rounded.CallSplit, paint.accent, 15)
        Label("分叉自原会话".loc, 12, paint.accent, bold = true)
        Box(
            Modifier.clip(CircleShape)
                .background(paint.accent.copy(0.14f))
                .padding(horizontal = 7.dp, vertical = 1.5.dp)
        ) {
            Label(parentId.take(8), 11, paint.accent, mono = true)
        }
        Spacer(Modifier.weight(1f))
        if (parentChat != null) {
            Label("查看原会话".loc, 11, paint.accent)
            Glyph(RI.ChevronRight, paint.accent, 15)
        }
    }
}

@Composable
private fun ArchivedReadOnlyBar() {
    DividerLine()
    Row(
        Modifier.fillMaxWidth()
            .background(paint.soft)
            .padding(horizontal = 16.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
    ) {
        Glyph(RI.Inventory2, paint.slate, 17)
        Label("已归档会话 · 只读预览".loc, 13, paint.slate, bold = true)
    }
}

/**
 * MGY-ported vertical PromptJumpStepper (Top / Prev / Next / Bottom; collapses to compact
 * bottom-only when IME is open).
 */
@Composable
private fun PromptJumpStepper(
    currentTurn: Int,
    totalTurns: Int,
    isAtTop: Boolean,
    isAtLastTurn: Boolean,
    compactBottomOnly: Boolean,
    onForceJumpTop: () -> Unit,
    onJumpPrevious: () -> Unit,
    onJumpNext: () -> Unit,
    onForceJumpBottom: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val haptic = LocalHapticFeedback.current
    val buttonSize = if (compactBottomOnly) 38.dp else 40.dp

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(7.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (!compactBottomOnly && !isAtTop && totalTurns >= 2) {
            StepperCircleButton(
                icon = RI.KeyboardDoubleArrowUp,
                desc = "回到顶部".loc,
                tint = paint.ink,
                size = buttonSize,
                onClick = {
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    onForceJumpTop()
                },
            )
        }
        if (!compactBottomOnly && totalTurns >= 2) {
            StepperCircleButton(
                icon = RI.KeyboardArrowUp,
                desc = "上一轮提问".loc,
                tint = paint.ink,
                size = buttonSize,
                enabled = !isAtTop,
                onClick = {
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    onJumpPrevious()
                },
            )
            if (!isAtLastTurn) {
                StepperCircleButton(
                    icon = RI.KeyboardArrowDown,
                    desc = "下一轮提问".loc,
                    tint = paint.ink,
                    size = buttonSize,
                    onClick = {
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        onJumpNext()
                    },
                )
            }
        }
        StepperCircleButton(
            icon = RI.KeyboardDoubleArrowDown,
            desc = "直达最新消息".loc,
            tint = paint.accent,
            borderTint = paint.accent.copy(alpha = 0.34f),
            size = buttonSize,
            onClick = {
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                onForceJumpBottom()
            },
        )
    }
}

@Composable
private fun StepperCircleButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    desc: String,
    tint: Color,
    size: Dp,
    enabled: Boolean = true,
    borderTint: Color = paint.line,
    onClick: () -> Unit,
) {
    Box(
        Modifier.size(size)
            .shadow(4.dp, CircleShape, ambientColor = Color.Black.copy(0.16f))
            .clip(CircleShape)
            .background(paint.card.copy(alpha = 0.92f))
            .border(0.7.dp, borderTint, CircleShape)
            .clickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Glyph(
            icon,
            tint,
            19,
            desc,
            Modifier.alpha(if (enabled) 1f else 0.28f),
        )
    }
}

fun Obj.usagePercent(): Int? {
    val tokens = int("tokens") ?: return null
    val window = int("window")?.takeIf { it > 0 } ?: return null
    return (100.0 * tokens / window).roundToInt().coerceIn(0, 100)
}
