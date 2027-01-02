package page.modex.app

import android.Manifest
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.SystemClock
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.contract.ActivityResultContracts.*
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.content.MediaType
import androidx.compose.foundation.content.ReceiveContentListener
import androidx.compose.foundation.content.consume
import androidx.compose.foundation.content.contentReceiver
import androidx.compose.foundation.content.hasMediaType
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.CallSplit
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.*

private enum class PendingAudioAction {
    NONE,
    INLINE_DICTATE,
    WECHAT_HOLD,
    REALTIME_CALL,
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ComposeBar(
    room: Room,
    dictationManager: ModexAudioDictationManager,
    realtimeManager: ModexRealtimeVoiceManager,
    showGlassPopover: Boolean,
    onToggleGlassPopover: (Boolean) -> Unit,
    onPlusAnchorPositioned: (Offset) -> Unit,
    onRegisterPopoverHandlers: (GlassPopoverCallbacks) -> Unit,
) {
    val compact = compactEditing()
    val t = room.timeline
    val s = room.s
    val prefs = s.prefs
    val ctx = LocalContext.current
    val focus = LocalFocusManager.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val expected = t.current

    val currentPermission = t.settings.str("permission")
    var permissionSheet by remember(room, t.live, expected, currentPermission, t.online, s.mobile.foreground) {
        mutableStateOf(false)
    }
    LaunchedEffect(s.mobile.foreground) {
        if (!s.mobile.foreground) room.permissionDraft = room.permissionDraft.invalidate()
    }
    var speedMenu by remember { mutableStateOf(false) }
    var speedPick by remember(t.live, expected, room.selected) { mutableStateOf("") }
    var slashMenu by remember { mutableStateOf(false) }
    var showAttachmentSheet by remember { mutableStateOf(false) }
    var showTemplatesSheet by remember { mutableStateOf(false) }
    var confirmStopDialog by remember { mutableStateOf(false) }
    var previewPhotoIndex by remember { mutableStateOf<Int?>(null) }
    var editingDraftPhotoIndex by remember { mutableStateOf<Int?>(null) }
    var wechatVoiceMode by remember { mutableStateOf(false) }
    var pendingCameraUri by remember { mutableStateOf<Uri?>(null) }
    var pendingAudioAction by remember { mutableStateOf(PendingAudioAction.NONE) }

    // 0.65s stopGuard timer reactivity
    var stopGuardActive by remember { mutableStateOf(false) }
    LaunchedEffect(room.stopGuardUntilMs) {
        val remain = room.stopGuardUntilMs - SystemClock.elapsedRealtime()
        if (remain > 0L) {
            stopGuardActive = true
            delay(remain)
            stopGuardActive = false
        } else {
            stopGuardActive = false
        }
    }

    // 250ms debounced disk draft persistence
    LaunchedEffect(room.draft, room.id, room.permissionDraft) {
        if (room.local || room.archived || room.editingQueueItem != null) return@LaunchedEffect
        delay(250L)
        room.persistDraftToDisk()
    }

    // Delivery mode: enqueue now supports skills AND up to 6 photos!
    val queued =
        t.live &&
            room.queue.isNotEmpty() &&
            prefs.text("delivery") == "排队等待"
    val defaultSendOp = if (!t.live) "start" else if (queued) "enqueue" else "steer"
    val immediateSendOp = if (!t.live) "start" else "steer"

    fun importPhotoUris(uris: List<Uri>) {
        if (uris.isEmpty() || room.importing) return
        if (!room.allowsImages) {
            s.notify(
                if (t.live) "当前轮次不支持图片，请在下一轮更换模型后再发送。".loc
                else "所选模型不支持图片，请先选择其他模型。".loc
            )
            return
        }
        val remaining = Photo.MAX_PHOTOS - room.photos.size
        if (remaining <= 0) {
            s.notify("每条消息最多 %d 张图片。".loc(Photo.MAX_PHOTOS))
            return
        }
        room.importing = true
        scope.launch {
            try {
                val loaded =
                    withContext(Dispatchers.IO) {
                        uris.take(remaining).map { Photo.load(ctx, it) }
                    }
                if (room.current) {
                    room.photos += loaded
                    if (remaining < uris.size) {
                        s.notify("每条消息最多 %d 张图片。".loc(Photo.MAX_PHOTOS))
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                s.notify("图片无法读取，或压缩后仍超过 1.5 MB。".loc)
            } finally {
                room.importing = false
            }
        }
    }

    val systemAlbumLauncher =
        rememberLauncherForActivityResult(PickMultipleVisualMedia(Photo.MAX_PHOTOS)) { uris ->
            importPhotoUris(uris)
        }

    val cameraLauncher =
        rememberLauncherForActivityResult(TakePicture()) { success ->
            val uri = pendingCameraUri
            pendingCameraUri = null
            if (success && uri != null) {
                importPhotoUris(listOf(uri))
            }
        }

    fun launchCameraInternal() {
        if (!room.allowsImages) {
            s.notify("当前模型不支持图片，请先切换模型。".loc)
            return
        }
        if (room.photos.size >= Photo.MAX_PHOTOS) {
            s.notify("每条消息最多 %d 张图片。".loc(Photo.MAX_PHOTOS))
            return
        }
        val uri = runCatching { ModexImageCache.createCameraCaptureUri(ctx) }.getOrNull()
        if (uri == null) {
            s.notify("无法创建临时相机文件。".loc)
            return
        }
        pendingCameraUri = uri
        runCatching { cameraLauncher.launch(uri) }.onFailure {
            pendingCameraUri = null
            s.notify("当前设备无法启动相机。".loc)
        }
    }

    val cameraPermissionLauncher =
        rememberLauncherForActivityResult(RequestPermission()) { granted ->
            if (granted) launchCameraInternal()
            else s.notify("相机权限未开启，请在系统设置中允许 Modex 使用相机。".loc)
        }

    fun openCamera() {
        val ok =
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.CAMERA) ==
                PackageManager.PERMISSION_GRANTED
        if (ok) launchCameraInternal() else cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
    }

    val filesLauncher =
        rememberLauncherForActivityResult(OpenMultipleDocuments()) { uris ->
            if (uris.isNotEmpty() && room.current && !s.busy && !room.archived) {
                room.addAttachmentsFromUris(ctx, uris)
            }
        }

    fun openFileImporter() {
        filesLauncher.launch(arrayOf("*/*"))
    }

    fun openSystemPhotoPicker() {
        if (room.photos.size >= Photo.MAX_PHOTOS) {
            s.notify("每条消息最多 %d 张图片。".loc(Photo.MAX_PHOTOS))
            return
        }
        if (!room.allowsImages) {
            s.notify("所选模型不支持图片，请先选择其他模型。".loc)
            return
        }
        systemAlbumLauncher.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly))
    }

    val editor = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current

    // Auto-focus new chats when prefs.autofocus == true
    LaunchedEffect(room.local, room.id) {
        if (room.local && prefs.autofocus) {
            delay(180L)
            runCatching {
                editor.requestFocus()
                keyboard?.show()
            }
        }
    }

    fun mention() {
        if (!room.feature("canSearchFiles") || !room.ready) return
        if (commandTail.find(room.draft)?.groupValues?.get(1) != "@") {
            room.draft += if (room.draft.lastOrNull()?.isWhitespace() != false) "@" else " @"
        }
        editor.requestFocus()
        keyboard?.show()
    }

    fun pasteFromClipboardOrMention(allowMentionFallback: Boolean = false) {
        val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        val clip = cm?.primaryClip
        if (clip != null && clip.itemCount > 0) {
            val imageUris = mutableListOf<Uri>()
            for (i in 0 until clip.itemCount) {
                val uri = clip.getItemAt(i)?.uri ?: continue
                val mime = ctx.contentResolver.getType(uri).orEmpty()
                if (mime.startsWith("image/")) imageUris.add(uri)
            }
            if (imageUris.isNotEmpty()) {
                importPhotoUris(imageUris)
                return
            }
            val pastedText = clip.getItemAt(0)?.coerceToText(ctx)?.toString()?.trim().orEmpty()
            if (pastedText.isNotEmpty()) {
                room.draft =
                    if (room.draft.isEmpty()) pastedText
                    else room.draft.trimEnd() + "\n" + pastedText
                editor.requestFocus()
                return
            }
        }
        if (allowMentionFallback && room.feature("canSearchFiles")) {
            mention()
        } else {
            s.notify("剪贴板暂无可粘贴的文本或图片。".loc)
        }
    }

    fun submitOp(op: String) {
        focus.clearFocus()
        room.submit(op, expected)
    }

    fun requestStop() {
        if (stopGuardActive || !room.ready) return
        if (prefs.confirmBeforeStop) {
            confirmStopDialog = true
        } else {
            submitOp("interrupt")
        }
    }

    // Audio permission + Voice actions
    fun startInlineDictation() {
        focus.clearFocus()
        dictationManager.start(room.draft, DictationTriggerSource.INLINE_MIC)
    }

    fun finishDictation(autoSendIfEnabled: Boolean) {
        dictationManager.stopAndTranscribe(s) { result ->
            if (!room.current) return@stopAndTranscribe
            if (!result.userEditedManually && result.text.isNotBlank()) {
                room.draft = result.text
            }
            if (autoSendIfEnabled && prefs.autoSendOnRelease && result.canAutoSend) {
                submitOp(defaultSendOp)
            }
        }
    }

    fun startRealtimeCall() {
        focus.clearFocus()
        realtimeManager.startCall(s, room.id)
    }

    val audioPermissionLauncher =
        rememberLauncherForActivityResult(RequestPermission()) { granted ->
            val pending = pendingAudioAction
            pendingAudioAction = PendingAudioAction.NONE
            if (!granted) {
                s.notify("麦克风权限未开启，请在系统设置中允许 Modex 访问麦克风。".loc)
                return@rememberLauncherForActivityResult
            }
            when (pending) {
                PendingAudioAction.INLINE_DICTATE -> startInlineDictation()
                PendingAudioAction.REALTIME_CALL -> startRealtimeCall()
                PendingAudioAction.WECHAT_HOLD -> wechatVoiceMode = true
                PendingAudioAction.NONE -> Unit
            }
        }

    fun ensureAudioPermission(action: PendingAudioAction, onReady: () -> Unit) {
        if (ModexAudioDictationManager.hasRecordPermission(ctx)) {
            onReady()
        } else {
            pendingAudioAction = action
            audioPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    // Register callbacks for root-level anchored ChatAttachmentGlassPopover
    SideEffect {
        onRegisterPopoverHandlers(
            GlassPopoverCallbacks(
                onOpenCamera = ::openCamera,
                onPickPhotos = ::openSystemPhotoPicker,
                onImportFile = ::openFileImporter,
                onPasteClipboard = { pasteFromClipboardOrMention(false) },
                onMentionFiles = ::mention,
                onOpenTemplates = { showTemplatesSheet = true },
                onExpandEditor = { room.expanded = true },
            )
        )
    }

    // IME / Clipboard image drop receiver on BasicTextField
    val contentReceiverListener =
        remember(room) {
            ReceiveContentListener { transferableContent ->
                if (!transferableContent.hasMediaType(MediaType.Image)) {
                    return@ReceiveContentListener transferableContent
                }
                val uris = mutableListOf<Uri>()
                val remaining =
                    transferableContent.consume { item ->
                        val uri = item.uri
                        if (uri != null && ctx.contentResolver.getType(uri)?.startsWith("image/") == true) {
                            uris.add(uri)
                            true
                        } else false
                    }
                if (uris.isNotEmpty()) importPhotoUris(uris)
                remaining
            }
        }

    val floatingCard = prefs.floatingComposer
    val cardShape = RoundedCornerShape(24.dp)

    Column(
        Modifier.fillMaxWidth()
            .padding(
                horizontal = if (floatingCard) 10.dp else 13.dp,
                vertical = if (floatingCard) 6.dp else 8.dp,
            ),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        // Inline suggestions & banners above the card
        if (!compact) {
            if (room.editingQueueItem != null) {
                Row(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(paint.accent.copy(alpha = 0.12f))
                        .border(0.7.dp, paint.accent.copy(0.32f), RoundedCornerShape(12.dp))
                        .padding(horizontal = 12.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Glyph(RI.Edit, paint.accent, 16)
                    Label("正在编辑待发消息".loc, 13, paint.accent, bold = true, modifier = Modifier.weight(1f))
                    Pill("取消".loc, color = paint.sub) { room.cancelEditingQueueItem() }
                }
            }

            if (dictationManager.isActive) {
                ModexDictationActiveBar(
                    manager = dictationManager,
                    onCancel = { room.draft = dictationManager.cancel() },
                    onDone = { finishDictation(autoSendIfEnabled = false) },
                )
            }

            dictationManager.errorMessage?.let { err ->
                Row(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(paint.orange.copy(0.11f))
                        .padding(horizontal = 11.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Glyph(RI.MicOff, paint.orange, 15)
                    Label(err, 12, paint.orange, modifier = Modifier.weight(1f), lines = 2)
                    Glyph(
                        RI.Close,
                        paint.sub,
                        16,
                        "关闭".loc,
                        Modifier.clickable { dictationManager.dismissError() },
                    )
                }
            }

            room.attachmentNotice?.let { notice ->
                Row(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(paint.orange.copy(0.11f))
                        .padding(horizontal = 11.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Glyph(RI.AttachFile, paint.orange, 15)
                    Label(notice, 12, paint.orange, modifier = Modifier.weight(1f), lines = 2)
                    Glyph(
                        RI.Close,
                        paint.sub,
                        16,
                        "关闭".loc,
                        Modifier.clickable { room.attachmentNotice = null },
                    )
                }
            }

            if (
                room.input.selection.collapsed &&
                    room.input.selection.end == room.draft.length &&
                    room.draft.isNotBlank() &&
                    room.ready
            ) {
                Suggestions(
                    room = room,
                    onPickPhotos = {
                        if (prefs.glassAttachmentPopover) openSystemPhotoPicker()
                        else showAttachmentSheet = true
                    },
                    onOpenTemplates = { showTemplatesSheet = true },
                )
            }
        }

        // Main Composer Surface (Floating 24.dp Card vs Classic)
        val containerModifier =
            if (floatingCard) {
                Modifier.fillMaxWidth()
                    .shadow(
                        elevation = if (paint.dark) 10.dp else 6.dp,
                        shape = cardShape,
                        ambientColor = Color.Black.copy(alpha = if (paint.dark) 0.38f else 0.10f),
                        spotColor = Color.Black.copy(alpha = if (paint.dark) 0.42f else 0.14f),
                    )
                    .clip(cardShape)
                    .background(paint.card)
                    .border(0.85.dp, paint.line, cardShape)
                    .padding(horizontal = 12.dp, vertical = 9.dp)
            } else {
                Modifier.fillMaxWidth()
            }

        Column(containerModifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PermissionNotice(room)
            if (!compact) {
                if (room.quotes.isNotEmpty()) QuoteStrip(room)

                if (t.live && room.model != null) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Label("模型与强度在下次发起新轮次时生效".loc, 12, paint.sub, modifier = Modifier.weight(1f))
                        Pill("撤销模型".loc) { room.resetModel() }
                    }
                }

                if (!t.live && (room.mode.isNotBlank() || room.speed.isNotBlank())) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Label(
                            listOfNotNull(
                                    room.mode
                                        .takeIf { it.isNotBlank() }
                                        ?.let {
                                            if (it == "plan") "发送后同步切换到计划模式".loc
                                            else "发送后同步切换到默认模式".loc
                                        },
                                    room.speed
                                        .takeIf { it.isNotBlank() }
                                        ?.let { "仅下一轮 · %s".loc(speedName(it)) },
                                )
                                .joinToString("  "),
                            12,
                            paint.accent,
                            modifier = Modifier.weight(1f),
                        )
                        Pill("撤销".loc) {
                            room.mode = ""
                            room.speed = ""
                        }
                    }
                }

                // Draft Photo Strip (64.dp thumbnails, tap to preview/edit, remove badge) + Skills
                if (room.importing || room.photos.isNotEmpty() || room.skills.isNotEmpty()) {
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        room.photos.forEachIndexed { idx, photo ->
                            Box(Modifier.size(64.dp)) {
                                Image(
                                    photo.thumbnail.asImageBitmap(),
                                    "待发送图片".loc,
                                    Modifier.fillMaxSize()
                                        .clip(RoundedCornerShape(12.dp))
                                        .border(0.6.dp, paint.line, RoundedCornerShape(12.dp))
                                        .clickable { previewPhotoIndex = idx },
                                    contentScale = ContentScale.Crop,
                                )
                                Box(
                                    Modifier.align(Alignment.BottomStart)
                                        .padding(4.dp)
                                        .size(18.dp)
                                        .clip(CircleShape)
                                        .background(Color.Black.copy(0.58f))
                                        .clickable { editingDraftPhotoIndex = idx },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Glyph(RI.Edit, Color.White, 11, "编辑图片".loc)
                                }
                                Box(
                                    Modifier.align(Alignment.TopEnd)
                                        .padding(3.dp)
                                        .size(19.dp)
                                        .clip(CircleShape)
                                        .background(Color.Black.copy(0.62f))
                                        .clickable { room.photos = room.photos.filterIndexed { i, _ -> i != idx } },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Glyph(RI.Close, Color.White, 12, "移除图片".loc)
                                }
                            }
                        }
                        if (room.importing) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                        room.skills.forEach { skill ->
                            Pill(skill.label, icon = RI.Close) { room.skills = room.skills - skill }
                        }
                    }
                }

                // Draft File Attachment Strip (ZIP / WeChat archive / PDF / Office / code / media)
                if (room.files.isNotEmpty()) {
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        room.files.forEach { file ->
                            key(file.id) {
                                DraftFileChip(
                                    file = file,
                                    onRemove = { room.removeFile(file.id) },
                                    onRetry = { room.retryFile(file.id) },
                                )
                            }
                        }
                    }
                }
            }

            // Input Row (Borderless inside Floating Card, pill-bordered in Classic) OR WeChat Hold-to-Talk Bar
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                if (prefs.voiceEnabled && prefs.wechatHoldToTalk && !compact && room.editingQueueItem == null) {
                    WeChatVoiceToggleButton(
                        voiceModeActive = wechatVoiceMode,
                        enabled = room.ready,
                        onToggle = {
                            if (!wechatVoiceMode) {
                                ensureAudioPermission(PendingAudioAction.WECHAT_HOLD) {
                                    focus.clearFocus()
                                    wechatVoiceMode = true
                                }
                            } else {
                                wechatVoiceMode = false
                                editor.requestFocus()
                            }
                        },
                    )
                }

                if (wechatVoiceMode && prefs.voiceEnabled && prefs.wechatHoldToTalk && room.editingQueueItem == null) {
                    WeChatHoldToTalkBar(
                        manager = dictationManager,
                        enabled = room.ready,
                        autoSendOnRelease = prefs.autoSendOnRelease,
                        onStart = {
                            dictationManager.start(room.draft, DictationTriggerSource.WECHAT_HOLD)
                        },
                        onReleaseFinish = { finishDictation(autoSendIfEnabled = true) },
                        onCancel = { room.draft = dictationManager.cancel() },
                        modifier = Modifier.weight(1f),
                    )
                } else {
                    val placeholder =
                        when {
                            room.editingQueueItem != null -> "编辑待发消息…".loc
                            !t.online -> "正在连接电脑…".loc
                            queued -> "加入等待队列…".loc
                            t.live -> "向本轮追加指令…".loc
                            else -> "给 Codex 发消息…".loc
                        }
                    val fieldModifier =
                        if (floatingCard) {
                            Modifier.weight(1f)
                                .padding(horizontal = 4.dp, vertical = 4.dp)
                        } else {
                            Modifier.weight(1f)
                                .clip(RoundedCornerShape(22.dp))
                                .background(paint.soft)
                                .border(.65.dp, paint.line, RoundedCornerShape(22.dp))
                                .padding(horizontal = 14.dp, vertical = 10.dp)
                        }
                    BasicTextField(
                        value = room.input,
                        onValueChange = {
                            if (dictationManager.isActive) dictationManager.markManualEdit()
                            room.input = it
                        },
                        modifier =
                            fieldModifier
                                .focusRequester(editor)
                                .contentReceiver(contentReceiverListener)
                                .onPreviewKeyEvent {
                                    val sendKey =
                                        it.key == Key.Enter &&
                                            !it.isShiftPressed &&
                                            (it.isCtrlPressed || prefs.bool("enterSend"))
                                    if (
                                        sendKey &&
                                            it.type == KeyEventType.KeyDown &&
                                            it.nativeKeyEvent.repeatCount == 0
                                    ) {
                                        if (room.editingQueueItem != null) room.commitEditingQueueItem()
                                        else if (room.canSend) submitOp(defaultSendOp)
                                    }
                                    sendKey
                                },
                        readOnly = s.busy && room.local,
                        textStyle = TextStyle(color = paint.ink, fontSize = 16.sp, lineHeight = 22.sp),
                        cursorBrush = SolidColor(paint.accent),
                        maxLines = if (compact) 2 else 6,
                        decorationBox = { field ->
                            if (room.draft.isEmpty()) Label(placeholder, 15, paint.muted)
                            field()
                        },
                    )
                    if (compact || '\n' in room.draft || room.draft.length > 80) {
                        IconButton(
                            onClick = { room.expanded = true },
                            modifier = Modifier.size(34.dp),
                        ) {
                            Glyph(RI.OpenInFull, paint.sub, 18, "展开全屏编辑".loc)
                        }
                    }
                }

                // In classic mode, action button sits inline with input row; in floating mode, it sits in the bottom toolbar row!
                if (!floatingCard || compact) {
                    ComposerSingleSlotAction(
                        room = room,
                        dictationManager = dictationManager,
                        realtimeManager = realtimeManager,
                        stopGuardActive = stopGuardActive,
                        defaultSendOp = defaultSendOp,
                        immediateSendOp = immediateSendOp,
                        queued = queued,
                        onCommitQueueEdit = { room.commitEditingQueueItem() },
                        onStopDictation = { finishDictation(autoSendIfEnabled = false) },
                        onTapSend = { submitOp(defaultSendOp) },
                        onHoldImmediateSend = { submitOp(immediateSendOp) },
                        onTapStop = ::requestStop,
                        onTapRealtime = {
                            if (realtimeManager.isInCall) realtimeManager.endCall()
                            else ensureAudioPermission(PendingAudioAction.REALTIME_CALL) { startRealtimeCall() }
                        },
                        onHoldVoiceDictation = {
                            ensureAudioPermission(PendingAudioAction.INLINE_DICTATE) { startInlineDictation() }
                        },
                    )
                }
            }

            // Bottom Compact Toolbar Row (`+`, Model, Speed, Plan, `/`, Skills, Mic, Single-Slot Action)
            if (!compact) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    // Dual-mode `+` button
                    Box(
                        Modifier.size(32.dp)
                            .onGloballyPositioned { coords ->
                                onPlusAnchorPositioned(coords.positionInRoot())
                            }
                            .clip(CircleShape)
                            .background(if (showGlassPopover) paint.accent.copy(0.16f) else paint.soft)
                            .border(
                                0.7.dp,
                                if (showGlassPopover) paint.accent.copy(0.45f) else paint.line,
                                CircleShape,
                            )
                            .combinedClickable(
                                enabled = room.ready,
                                onClick = {
                                    if (prefs.glassAttachmentPopover) {
                                        onToggleGlassPopover(!showGlassPopover)
                                    } else {
                                        focus.clearFocus()
                                        showAttachmentSheet = true
                                    }
                                },
                                onLongClick =
                                    if (room.feature("canSearchFiles")) {
                                        {
                                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                            mention()
                                        }
                                    } else null,
                            ),
                        contentAlignment = Alignment.Center,
                    ) {
                        Glyph(
                            RI.Add,
                            if (room.ready) paint.ink else paint.muted,
                            18,
                            "添加附件".loc,
                        )
                    }

                    // Scrollable chips area
                    Row(
                        Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        ModelChip(room)
                        if (room.full && !s.isDemo && "permissionModes" in s.snapshot.raw) {
                            Chip(
                                room.permissionDraft.change?.mode?.title ?: permissionTitle(currentPermission),
                                RI.Security,
                                room.permissionDraft.change != null,
                                room.ready,
                                desc = "会话权限",
                                warning = (room.permissionDraft.change?.mode?.key ?: currentPermission) == "full",
                            ) {
                                focus.clearFocus()
                                permissionSheet = true
                            }
                        }

                        if (!t.live && s.access.allows("turnSpeed") && room.speeds.isNotEmpty()) {
                            Box {
                                Chip(
                                    speedName(room.speed),
                                    RI.Bolt,
                                    room.speed.isNotEmpty(),
                                    room.ready && !t.live,
                                ) {
                                    speedMenu = true
                                }
                                DropdownMenu(
                                    speedMenu,
                                    { speedMenu = false },
                                    containerColor = paint.card,
                                ) {
                                    MenuEntry("沿用桌面设置".loc, RI.DesktopWindows) {
                                        room.speed = ""
                                        speedMenu = false
                                    }
                                    (listOf("default") + room.speeds).distinct().forEach { speed ->
                                        MenuEntry(
                                            speedName(speed),
                                            if (speed == room.speed) RI.Check else RI.Bolt,
                                        ) {
                                            speedMenu = false
                                            if (speed == "default") room.speed = speed
                                            else speedPick = speed
                                        }
                                    }
                                }
                            }
                        }

                        if (
                            room.feature("canSwitchMode") &&
                                room.effectiveMode in listOf("plan", "default")
                        ) {
                            Chip(
                                if (room.effectiveMode == "plan") "计划".loc else "",
                                RI.Checklist,
                                room.effectiveMode == "plan",
                                room.ready && !t.live,
                                "切换计划模式".loc,
                            ) {
                                room.changeMode()
                            }
                        }

                        // `/` Toolbar shortcut menu
                        if (prefs.slash) {
                            Box {
                                Chip("/", enabled = room.ready, desc = "快捷指令".loc) {
                                    slashMenu = true
                                }
                                DropdownMenu(
                                    slashMenu,
                                    { slashMenu = false },
                                    containerColor = paint.card,
                                ) {
                                    if (room.feature("canCompact")) {
                                        MenuEntry("/compact · " + "压缩上下文".loc, RI.Compress) {
                                            slashMenu = false
                                            room.page = "上下文"
                                        }
                                    }
                                    MenuEntry("/review · " + "代码审查".loc, RI.VerifiedUser) {
                                        slashMenu = false
                                        room.draft =
                                            if (room.draft.isBlank()) "请审查当前工作区改动，指出潜在问题与改进建议。".loc
                                            else room.draft
                                    }
                                    if (room.feature("canSwitchMode") && !t.live) {
                                        MenuEntry("/plan · " + "切换计划模式".loc, RI.Checklist) {
                                            slashMenu = false
                                            room.changeMode()
                                        }
                                    }
                                    if (!room.local && room.details.flag("goalsEnabled")) {
                                        MenuEntry("/goal · " + "会话目标".loc, RI.Flag) {
                                            slashMenu = false
                                            room.page = "目标"
                                        }
                                    }
                                    if (
                                        !room.local &&
                                            room.full &&
                                            room.feature("canFork") &&
                                            t.turns.lastOrNull()?.status == "completed"
                                    ) {
                                        MenuEntry("/fork · " + "分叉会话".loc, Icons.AutoMirrored.Rounded.CallSplit) {
                                            slashMenu = false
                                            room.page = "详情"
                                        }
                                    }
                                    MenuEntry("提示词模板".loc, RI.AutoAwesome) {
                                        slashMenu = false
                                        showTemplatesSheet = true
                                    }
                                }
                            }
                        }

                        if (!room.local && room.full) {
                            Chip("技能".loc, active = room.skills.isNotEmpty(), enabled = room.ready) {
                                room.page = "技能"
                            }
                        }
                    }

                    // Inline Mic button when STT enabled & not in WeChat hold mode
                    if (prefs.voiceEnabled && !prefs.wechatHoldToTalk) {
                        InlineMicDictationButton(
                            isRecording = dictationManager.isRecording,
                            isTranscribing = dictationManager.isTranscribing,
                            enabled = room.ready,
                            onClick = {
                                if (dictationManager.isRecording) {
                                    finishDictation(autoSendIfEnabled = false)
                                } else {
                                    ensureAudioPermission(PendingAudioAction.INLINE_DICTATE) {
                                        startInlineDictation()
                                    }
                                }
                            },
                        )
                    }

                    // Single-Slot Action Button (in floating card mode)
                    if (floatingCard) {
                        ComposerSingleSlotAction(
                            room = room,
                            dictationManager = dictationManager,
                            realtimeManager = realtimeManager,
                            stopGuardActive = stopGuardActive,
                            defaultSendOp = defaultSendOp,
                            immediateSendOp = immediateSendOp,
                            queued = queued,
                            onCommitQueueEdit = { room.commitEditingQueueItem() },
                            onStopDictation = { finishDictation(autoSendIfEnabled = false) },
                            onTapSend = { submitOp(defaultSendOp) },
                            onHoldImmediateSend = { submitOp(immediateSendOp) },
                            onTapStop = ::requestStop,
                            onTapRealtime = {
                                if (realtimeManager.isInCall) realtimeManager.endCall()
                                else ensureAudioPermission(PendingAudioAction.REALTIME_CALL) { startRealtimeCall() }
                            },
                            onHoldVoiceDictation = {
                                ensureAudioPermission(PendingAudioAction.INLINE_DICTATE) { startInlineDictation() }
                            },
                        )
                    }
                }
            }
        }
    }

    // Default pull-up Attachment Picker Sheet (`!prefs.glassAttachmentPopover`)
    if (showAttachmentSheet) {
        AttachmentPickerSheet(
            remainingSlots = (Photo.MAX_PHOTOS - room.photos.size).coerceAtLeast(0),
            allowsImages = room.allowsImages,
            canSearchFiles = room.feature("canSearchFiles"),
            onDismiss = { showAttachmentSheet = false },
            onImportFile = ::openFileImporter,
            onPasteOrMention = { pasteFromClipboardOrMention(allowMentionFallback = true) },
            onOpenDocOrTemplates = { showTemplatesSheet = true },
            onOpenCamera = ::openCamera,
            onOpenSystemPhotoPicker = ::openSystemPhotoPicker,
            onConfirmUris = ::importPhotoUris,
            onConfirmEditedPhoto = { edited ->
                if (room.photos.size < Photo.MAX_PHOTOS) room.photos += edited
            },
        )
    }

    if (showTemplatesSheet) {
        PromptTemplatesSheet(
            onPick = { tplPrompt ->
                room.draft =
                    if (room.draft.isBlank()) tplPrompt else room.draft.trimEnd() + "\n" + tplPrompt
                editor.requestFocus()
            },
            onDismiss = { showTemplatesSheet = false },
        )
    }

    previewPhotoIndex?.let { startIdx ->
        if (room.photos.isNotEmpty()) {
            DraftPhotoPreviewSheet(
                photos = room.photos,
                initialIndex = startIdx.coerceIn(0, room.photos.lastIndex),
                onDismiss = { previewPhotoIndex = null },
                onEditIndex = { idx ->
                    previewPhotoIndex = null
                    editingDraftPhotoIndex = idx
                },
                onRemoveIndex = { idx ->
                    room.photos = room.photos.filterIndexed { i, _ -> i != idx }
                    if (room.photos.isEmpty()) previewPhotoIndex = null
                },
            )
        } else {
            previewPhotoIndex = null
        }
    }

    editingDraftPhotoIndex?.let { idx ->
        val photo = room.photos.getOrNull(idx)
        if (photo != null) {
            val fullBmp by
                produceState<android.graphics.Bitmap?>(initialValue = null, key1 = photo.jpeg) {
                    value = null
                    val decoded =
                        withContext(Dispatchers.Default) {
                            runCatching {
                                    android.util.Base64.decode(photo.jpeg, android.util.Base64.DEFAULT)
                                }
                                .getOrNull()
                        }
                            ?.let { ModexImageCache.decodeBounded(it, 2880) }
                    value = decoded ?: photo.thumbnail
                }
            val readyBmp = fullBmp
            if (readyBmp != null) {
                QuickImageEditorSheet(
                    sourceBitmap = readyBmp,
                    onCancel = { editingDraftPhotoIndex = null },
                    onDone = { edited ->
                        room.replacePhoto(idx, edited)
                        editingDraftPhotoIndex = null
                    },
                )
            }
        } else {
            editingDraftPhotoIndex = null
        }
    }

    if (room.expanded) ExpandedComposer(room, defaultSendOp, expected)

    if (confirmStopDialog) {
        Confirm(
            "确认中断当前轮次？".loc,
            "将向电脑端 Codex 发送中断请求，未完成的生成会停止。".loc,
            "中断本轮".loc,
            { confirmStopDialog = false },
            danger = true,
        ) {
            confirmStopDialog = false
            submitOp("interrupt")
        }
    }

    if (permissionSheet) PermissionSheet(room) { permissionSheet = false }
    if (speedPick.isNotBlank()) {
        Confirm(
            "本轮使用%s速度？".loc(speedName(speedPick)),
            "加速可能增加额度或点数消耗，只对下一条消息生效。".loc,
            "确认使用".loc,
            { speedPick = "" },
        ) {
            room.speed = speedPick
            speedPick = ""
        }
    }
}

data class GlassPopoverCallbacks(
    val onOpenCamera: () -> Unit,
    val onPickPhotos: () -> Unit,
    val onImportFile: () -> Unit,
    val onPasteClipboard: () -> Unit,
    val onMentionFiles: () -> Unit,
    val onOpenTemplates: () -> Unit,
    val onExpandEditor: () -> Unit,
)

@Stable
class GlassPopoverCallbackHolder {
    var callbacks: GlassPopoverCallbacks? = null
}

/**
 * Single-slot right composer action button following exact priority:
 * 1. `editingQueueItem` -> Checkmark commit
 * 2. `dictationManager.isRecording` -> Red Stop dictation
 * 3. Non-empty draft -> `SendHoldActionButton` (tap follows delivery mode; long-press 0.38s amber ring + Bolt ALWAYS immediately steers/sends!)
 * 4. Empty + `t.live` -> Stop button (0.65s `stopGuard` + `prefs.confirmBeforeStop`)
 * 5. Empty + idle + `voiceEnabled && codexRealtimeEnabled` -> `ModexVoiceModeButton`
 * 6. Empty + idle -> disabled grey arrow
 */
@Composable
private fun ComposerSingleSlotAction(
    room: Room,
    dictationManager: ModexAudioDictationManager,
    realtimeManager: ModexRealtimeVoiceManager,
    stopGuardActive: Boolean,
    defaultSendOp: String,
    immediateSendOp: String,
    queued: Boolean,
    onCommitQueueEdit: () -> Unit,
    onStopDictation: () -> Unit,
    onTapSend: () -> Unit,
    onHoldImmediateSend: () -> Unit,
    onTapStop: () -> Unit,
    onTapRealtime: () -> Unit,
    onHoldVoiceDictation: () -> Unit,
) {
    val t = room.timeline
    val s = room.s
    val prefs = s.prefs
    val hasDraft =
        room.draft.isNotBlank() || room.photos.isNotEmpty() || room.files.isNotEmpty()
    val showRealtimeVoice =
        prefs.voiceEnabled && prefs.codexRealtimeEnabled && !room.local && !t.live && !hasDraft

    when {
        room.editingQueueItem != null -> {
            val ok = room.draft.isNotBlank() && room.ready
            Box(
                Modifier.size(38.dp)
                    .clip(CircleShape)
                    .background(if (ok) paint.green else paint.soft)
                    .clickable(enabled = ok, onClick = onCommitQueueEdit),
                contentAlignment = Alignment.Center,
            ) {
                Glyph(RI.Check, if (ok) Color.White else paint.muted, 20, "保存修改".loc)
            }
        }
        dictationManager.isRecording -> {
            Box(
                Modifier.size(38.dp)
                    .clip(CircleShape)
                    .background(paint.red)
                    .clickable(onClick = onStopDictation),
                contentAlignment = Alignment.Center,
            ) {
                Box(Modifier.size(13.dp).clip(RoundedCornerShape(3.dp)).background(Color.White))
            }
        }
        hasDraft -> {
            SendHoldActionButton(
                enabled = room.canSend,
                busy = s.busy,
                live = t.live,
                queued = queued,
                canHoldImmediate = t.live && room.canSend,
                onTapSend = onTapSend,
                onHoldImmediateSend = onHoldImmediateSend,
            )
        }
        t.live -> {
            Box(
                Modifier.size(38.dp)
                    .clip(CircleShape)
                    .background(paint.soft)
                    .border(0.8.dp, paint.line, CircleShape)
                    .clickable(enabled = room.ready && !stopGuardActive, onClick = onTapStop),
                contentAlignment = Alignment.Center,
            ) {
                if (s.busy) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                } else {
                    Box(
                        Modifier.size(13.dp)
                            .clip(RoundedCornerShape(3.dp))
                            .background(
                                if (room.ready && !stopGuardActive) paint.red
                                else paint.muted.copy(alpha = 0.4f)
                            )
                    )
                }
            }
        }
        showRealtimeVoice || realtimeManager.isInCall -> {
            ModexVoiceModeButton(
                isInCall = realtimeManager.isInCall,
                isDictating = dictationManager.isRecording,
                enabled = room.ready || realtimeManager.isInCall,
                size = 38.dp,
                onTapRealtime = onTapRealtime,
                onHoldDictation = onHoldVoiceDictation,
            )
        }
        else -> {
            Box(
                Modifier.size(38.dp)
                    .clip(CircleShape)
                    .background(paint.soft),
                contentAlignment = Alignment.Center,
            ) {
                Glyph(RI.ArrowUpward, paint.muted.copy(0.55f), 20, "发送".loc)
            }
        }
    }
}

/**
 * Single-slot Send button with 0.38s (110ms + 270ms) circular Amber charge ring + `RI.Bolt` + haptic
 * that ALWAYS immediately steers/sends regardless of queue delivery preference.
 */
@Composable
private fun SendHoldActionButton(
    enabled: Boolean,
    busy: Boolean,
    live: Boolean,
    queued: Boolean,
    canHoldImmediate: Boolean,
    onTapSend: () -> Unit,
    onHoldImmediateSend: () -> Unit,
) {
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    var pressing by remember { mutableStateOf(false) }
    var charging by remember { mutableStateOf(false) }
    val chargeProgress = remember { Animatable(0f) }

    val latestEnabled by rememberUpdatedState(enabled)
    val latestCanHold by rememberUpdatedState(canHoldImmediate)
    val latestTap by rememberUpdatedState(onTapSend)
    val latestHold by rememberUpdatedState(onHoldImmediateSend)

    val scale by
        animateFloatAsState(
            targetValue = if (charging) 0.92f else if (pressing) 0.96f else 1f,
            animationSpec = tween(110),
            label = "send_hold_scale",
        )
    val amberColor = paint.amber
    val bgColor =
        when {
            !enabled -> paint.soft
            charging -> amberColor
            else -> paint.brand
        }

    Box(
        Modifier.size(38.dp)
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
            }
            .drawBehind {
                val p = chargeProgress.value
                if (p > 0.01f) {
                    val strokeW = 2.6.dp.toPx()
                    val pad = -3.dp.toPx()
                    drawArc(
                        color = amberColor,
                        startAngle = -90f,
                        sweepAngle = 360f * p,
                        useCenter = false,
                        topLeft = Offset(pad, pad),
                        size = Size(size.width - pad * 2f, size.height - pad * 2f),
                        style = Stroke(width = strokeW, cap = StrokeCap.Round),
                    )
                }
            }
            .clip(CircleShape)
            .background(bgColor)
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    if (!latestEnabled) return@awaitEachGesture
                    down.consume()
                    pressing = true
                    var holdFired = false
                    var chargeJob: kotlinx.coroutines.Job? = null
                    if (latestCanHold) {
                        chargeJob =
                            scope.launch {
                                delay(110L)
                                charging = true
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                chargeProgress.snapTo(0f)
                                chargeProgress.animateTo(
                                    targetValue = 1f,
                                    animationSpec = tween(durationMillis = 270, easing = LinearEasing),
                                )
                                holdFired = true
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                latestHold()
                            }
                    }
                    try {
                        val up = waitForUpOrCancellation()
                        chargeJob?.cancel()
                        if (!holdFired && up != null) {
                            up.consume()
                            latestTap()
                        }
                    } finally {
                        chargeJob?.cancel()
                        pressing = false
                        charging = false
                        scope.launch { chargeProgress.snapTo(0f) }
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        when {
            busy -> CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = Color.White)
            charging -> Glyph(RI.Bolt, Color.White, 21, "立即发送".loc)
            else ->
                Glyph(
                    when {
                        queued -> Icons.AutoMirrored.Rounded.PlaylistAdd
                        live -> RI.TurnRight
                        else -> RI.ArrowUpward
                    },
                    if (enabled) Color.White else paint.muted,
                    20,
                    if (!live) "发送".loc else if (queued) "排队等待".loc else "追加到本轮".loc,
                )
        }
    }
}

@Composable
private fun DraftPhotoPreviewSheet(
    photos: List<Photo>,
    initialIndex: Int,
    onDismiss: () -> Unit,
    onEditIndex: (Int) -> Unit,
    onRemoveIndex: (Int) -> Unit,
) {
    val pagerState =
        rememberPagerState(
            initialPage = initialIndex.coerceIn(0, (photos.size - 1).coerceAtLeast(0)),
            pageCount = { photos.size.coerceAtLeast(1) },
        )
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        val page = pagerState.currentPage.coerceIn(0, (photos.size - 1).coerceAtLeast(0))
        Box(Modifier.fillMaxSize().background(Color(0xFF07080B)).systemBarsPadding()) {
            HorizontalPager(pagerState, Modifier.fillMaxSize()) { idx ->
                val photo = photos.getOrNull(idx)
                val fullBmp by
                    produceState<android.graphics.Bitmap?>(
                        initialValue = photo?.thumbnail,
                        key1 = photo?.jpeg,
                    ) {
                        val p = photo
                        if (p == null) {
                            value = null
                            return@produceState
                        }
                        value = p.thumbnail
                        val decoded =
                            withContext(Dispatchers.Default) {
                                runCatching {
                                        android.util.Base64.decode(p.jpeg, android.util.Base64.DEFAULT)
                                    }
                                    .getOrNull()
                            }
                                ?.let { ModexImageCache.decodeBounded(it, 2880) }
                        value = decoded ?: p.thumbnail
                    }
                Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                    val bmp = fullBmp
                    if (bmp != null) {
                        Image(
                            bmp.asImageBitmap(),
                            "预览待发图片".loc,
                            Modifier.fillMaxSize(),
                            contentScale = ContentScale.Fit,
                        )
                    }
                }
            }
            Row(
                Modifier.align(Alignment.TopCenter)
                    .fillMaxWidth()
                    .background(Color.Black.copy(0.45f))
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Label("${page + 1} / ${photos.size}", 14, Color.White, bold = true, mono = true, modifier = Modifier.weight(1f))
                IconButton(onClick = onDismiss) { Glyph(RI.Close, Color.White, 22, "关闭".loc) }
            }
            Row(
                Modifier.align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .background(Color.Black.copy(0.55f))
                    .padding(horizontal = 24.dp, vertical = 16.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
            ) {
                Solid("编辑".loc, Modifier.weight(1f), RI.Edit) { onEditIndex(page) }
                Spacer(Modifier.width(12.dp))
                Solid("移除".loc, Modifier.weight(1f), RI.DeleteOutline, color = paint.red, filled = false) {
                    onRemoveIndex(page)
                }
            }
        }
    }
}

@Composable
internal fun PermissionNotice(room: Room) {
    val pending = room.permissionDraft.change
    val expired = room.permissionDraft == PermissionDraft.Expired
    if (room.s.busy || pending == null && !expired) return
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Label(
            if (expired) "权限选择已失效，请重新选择或沿用当前权限。".loc
            else "发送后本会话将使用%s".loc(pending?.mode?.title.orEmpty()),
            12,
            if (expired || pending?.mode == PermissionMode.Full) paint.orange else paint.accent,
            modifier = Modifier.weight(1f),
        )
        Pill(
            if (expired) "沿用当前权限".loc else "撤销".loc,
            click = if (room.ready) ({ room.permissionDraft = PermissionDraft.Inherit }) else null,
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Chip(
    text: String,
    icon: ImageVector? = null,
    active: Boolean = false,
    enabled: Boolean = true,
    desc: String? = null,
    hold: (() -> Unit)? = null,
    warning: Boolean = false,
    onClick: () -> Unit,
) {
    val color =
        when {
            !enabled -> paint.muted
            warning -> paint.orange
            active || text.isBlank() -> paint.accent
            else -> paint.ink
        }
    Row(
        Modifier.height(32.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(if (active) color.copy(.13f) else paint.soft)
            .combinedClickable(
                enabled = enabled,
                onClick = onClick,
                onLongClick = hold,
                onLongClickLabel = if (hold != null) "引用工作区文件".loc else null,
            )
            .padding(horizontal = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        if (icon != null)
            Glyph(
                icon,
                color,
                if (text.isEmpty()) 17 else 14,
                desc ?: if (icon == RI.Add) "更多选项".loc else null,
            )
        if (text.isNotEmpty()) Label(text, 12, color, true)
    }
}

private val commandTail = Regex("""(?:^|\s)([/@$])([^\s]{0,100})$""")

@Composable
private fun Suggestions(
    room: Room,
    onPickPhotos: () -> Unit,
    onOpenTemplates: () -> Unit,
) {
    val match = commandTail.find(room.draft) ?: return
    val mark = match.groupValues[1]
    val query = match.groupValues[2]
    val file = mark == "@"
    if (file && !room.feature("canSearchFiles")) return
    val commands =
        buildList {
                if (!file && mark == "/") {
                    if (room.full) add("model" to "模型")
                    if (room.feature("canSwitchMode") && !room.timeline.live)
                        add("plan" to "切换计划模式")
                    if (room.feature("canCompact")) add("compact" to "上下文")
                    add("review" to "代码审查")
                    if (!room.local && room.details.flag("goalsEnabled")) add("goal" to "目标")
                    if (
                        !room.local &&
                            room.full &&
                            room.feature("canFork") &&
                            room.timeline.turns.lastOrNull()?.status == "completed"
                    )
                        add("fork" to "分叉会话")
                    add("templates" to "提示词模板")
                    if (room.full && !room.local) add("skills" to "技能")
                    if (!room.local) add("tasks" to "任务")
                    if (room.feature("canSearchFiles")) add("search" to "工作区")
                    if (room.feature("canReadChanges")) add("changes" to "改动")
                    add("photos" to "添加图片")
                }
            }
            .filter { it.first.contains(query, true) || it.second.contains(query, true) }
    var options by remember(mark, query) { mutableStateOf<List<Obj>>(emptyList()) }
    val suffix = mark + query
    LaunchedEffect(mark, query) {
        delay(if (query.isEmpty()) 80 else 200)
        try {
            if (file && query.isNotEmpty()) {
                val result = room.s.read("files", "thread" to room.id, "q" to query)
                options =
                    result.jsonArray.map { fields("name" to it.jsonPrimitive.content) }.take(9)
            } else if (room.full && !room.local && !file) {
                // Support bare `/` and `$` skill loading as well as filtered queries
                options =
                    room.s
                        .library("skills", room.id)
                        .rows()
                        .filter {
                            it.flag("enabled") &&
                                (query.isEmpty() || it.label.contains(query, true))
                        }
                        .take(9)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {}
    }
    if (commands.isEmpty() && options.isEmpty()) return
    Column(
        Modifier.fillMaxWidth()
            .heightIn(max = 180.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(paint.card)
            .border(0.7.dp, paint.line, RoundedCornerShape(16.dp))
            .verticalScroll(rememberScrollState())
    ) {
        commands.forEach { (name, label) ->
            Line("/$name", label.loc) {
                room.draft = room.draft.removeSuffix(suffix)
                when (name) {
                    "photos" -> onPickPhotos()
                    "templates" -> onOpenTemplates()
                    "plan" -> room.changeMode()
                    "review" ->
                        room.draft =
                            (room.draft.trimEnd() + " " + "请审查当前工作区改动，指出潜在问题与改进建议。".loc).trim()
                    "fork" -> room.page = "详情"
                    else -> room.page = label
                }
            }
        }
        options.forEach { option ->
            Line(option.label, if (file) "文件".loc else "技能".loc) {
                room.draft = room.draft.removeSuffix(suffix)
                if (file) room.draft += fileMention(option.label)
                else if (room.skills.size < 8)
                    room.skills = (room.skills + option).distinctBy { it.id }
            }
        }
    }
}
