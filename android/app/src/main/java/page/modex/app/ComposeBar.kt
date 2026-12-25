package page.modex.app

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.*

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ComposeBar(room: Room) {
    val compact = compactEditing()
    val t = room.timeline
    val s = room.s
    val ctx = LocalContext.current
    val focus = LocalFocusManager.current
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
    var delivery by remember(expected, t.live) { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    val queued =
        t.live &&
            room.queue.isNotEmpty() &&
            s.prefs.text("delivery") == "排队等待" &&
            room.photos.isEmpty()
    val mode = if (!t.live) "start" else if (queued) "enqueue" else "steer"
    val album =
        rememberLauncherForActivityResult(PickMultipleVisualMedia(3)) { uris ->
            if (uris.isNotEmpty() && !room.importing) {
                room.importing = true
                scope.launch {
                    try {
                        val remaining = 3 - room.photos.size
                        val photos =
                            withContext(Dispatchers.IO) {
                                uris.take(remaining).map { Photo.load(ctx, it) }
                            }
                        room.photos += photos
                        if (remaining < uris.size) s.notify("每条消息最多三张图片。")
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        s.notify("图片无法读取，或压缩后仍超过 1.5 MB。")
                    } finally {
                        room.importing = false
                    }
                }
            }
        }
    val editor = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    fun mention() {
        if (!room.feature("canSearchFiles") || !room.ready) return
        if (commandTail.find(room.draft)?.groupValues?.get(1) != "@")
            room.draft += if (room.draft.lastOrNull()?.isWhitespace() != false) "@" else " @"
        editor.requestFocus()
        keyboard?.show()
    }
    val files =
        rememberLauncherForActivityResult(OpenDocument()) { uri ->
            if (uri != null && room.current && !s.busy && !room.importing) {
                room.importing = true
                scope.launch {
                    try {
                        val text =
                            withContext(Dispatchers.IO) {
                                require(uri.scheme == "content")
                                requireNotNull(ctx.contentResolver.openInputStream(uri))
                                    .use(::readDraft)
                            }
                        if (!room.current) return@launch
                        room.draft = insertDraft(room.draft, text, room.quotes)
                        room.expanded = true
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        s.notify("请选择非空的 UTF-8 文本或代码文件，含草稿与引用需小于 64 KB。")
                    } finally {
                        room.importing = false
                    }
                }
            }
        }
    fun addPhotos() {
        if (room.photos.size >= 3) {
            s.notify("每条消息最多三张图片。")
            return
        }
        if (!room.allowsImages) {
            s.notify(if (t.live) "当前轮次不支持图片，请在下一轮更换模型后再发送。" else "所选模型不支持图片，请先选择其他模型。")
            return
        }
        album.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly))
    }
    fun submit(op: String) {
        focus.clearFocus()
        room.submit(op, expected)
    }
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 13.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        PermissionNotice(room)
        if (!compact) {
            if (room.quotes.isNotEmpty()) QuoteStrip(room)
            if (t.live && room.model != null)
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Label("模型与强度在下次发起新轮次时生效", 12, paint.sub, modifier = Modifier.weight(1f))
                    Pill("撤销模型") { room.resetModel() }
                }
            if (!t.live && (room.mode.isNotBlank() || room.speed.isNotBlank()))
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Label(
                        listOfNotNull(
                                room.mode
                                    .takeIf { it.isNotBlank() }
                                    ?.let { if (it == "plan") "发送后同步切换到计划模式" else "发送后同步切换到默认模式" },
                                room.speed
                                    .takeIf { it.isNotBlank() }
                                    ?.let { "仅下一轮 · ${speedName(it)}" },
                            )
                            .joinToString("  "),
                        12,
                        paint.accent,
                        modifier = Modifier.weight(1f),
                    )
                    Pill("撤销") {
                        room.mode = ""
                        room.speed = ""
                    }
                }
            if (room.importing || room.photos.isNotEmpty() || room.skills.isNotEmpty()) {
                Row(
                    Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    room.photos.forEach { photo ->
                        Box {
                            Image(
                                photo.thumbnail.asImageBitmap(),
                                "待发送图片",
                                Modifier.size(56.dp).clip(RoundedCornerShape(12.dp)),
                            )
                            Glyph(
                                RI.Cancel,
                                Color.White,
                                19,
                                "移除图片",
                                Modifier.align(Alignment.TopEnd)
                                    .background(Color.Black.copy(.55f), CircleShape)
                                    .clickable { room.photos = room.photos - photo },
                            )
                        }
                    }
                    if (room.importing) CircularProgressIndicator(Modifier.size(22.dp))
                    room.skills.forEach { skill ->
                        Pill(skill.label, icon = RI.Close) { room.skills = room.skills - skill }
                    }
                }
            }
            if (
                room.input.selection.collapsed &&
                    room.input.selection.end == room.draft.length &&
                    room.draft.isNotBlank() &&
                    room.ready
            )
                Suggestions(room) { addPhotos() }
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                Box {
                    Chip(
                        "",
                        RI.Add,
                        enabled = room.ready,
                        hold = if (room.feature("canSearchFiles")) ::mention else null,
                    ) {
                        more = true
                    }
                    DropdownMenu(more, { more = false }, containerColor = paint.card) {
                        MenuEntry("从相册选择", RI.PhotoLibrary) {
                            more = false
                            addPhotos()
                        }
                        MenuEntry("导入文本与代码", RI.Description) {
                            more = false
                            files.launch(
                                arrayOf(
                                    "text/*",
                                    "application/json",
                                    "application/xml",
                                    "application/javascript",
                                    "application/octet-stream",
                                    "application/x-kotlin",
                                    "application/x-yaml",
                                    "application/yaml",
                                )
                            )
                        }
                        MenuEntry("长文本编辑", RI.OpenInFull) {
                            more = false
                            room.expanded = true
                        }
                        if (!room.local) {
                            if (room.feature("canSearchFiles"))
                                MenuEntry("工作区", RI.FolderOpen) {
                                    more = false
                                    room.page = "工作区"
                                }
                            if (room.feature("canReadChanges"))
                                MenuEntry("查看改动", RI.Difference) {
                                    more = false
                                    room.page = "改动"
                                }
                            if (room.full)
                                MenuEntry("工具与任务看板", RI.Dashboard) {
                                    more = false
                                    room.page = "工具"
                                }
                            MenuEntry("上下文详情", RI.DataUsage) {
                                more = false
                                room.page = "上下文"
                            }
                            if (room.full)
                                MenuEntry("定时任务", RI.Schedule) {
                                    more = false
                                    room.page = "定时"
                                }
                        }
                        if (room.full)
                            MenuEntry("模型与强度", RI.Tune) {
                                more = false
                                room.page = "模型"
                            }
                    }
                }
                ModelChip(room)
                if (room.full && "permissionModes" in s.snapshot.raw)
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
                if (!t.live && s.access.allows("turnSpeed") && room.speeds.isNotEmpty())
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
                            MenuEntry("沿用桌面设置", RI.DesktopWindows) {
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
                if (
                    room.feature("canSwitchMode") && room.effectiveMode in listOf("plan", "default")
                ) {
                    Chip(
                        if (room.effectiveMode == "plan") "计划" else "",
                        RI.Checklist,
                        room.effectiveMode == "plan",
                        room.ready && !t.live,
                        "切换计划模式",
                    ) {
                        room.changeMode()
                    }
                }
                if (!room.local && room.full)
                    Chip("技能", active = room.skills.isNotEmpty(), enabled = room.ready) {
                        room.page = "技能"
                    }
                if (!room.local && room.feature("canSearchFiles"))
                    Chip("@", enabled = room.ready) { mention() }
            }
        }
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val placeholder =
                when {
                    !t.online -> "正在连接电脑…"
                    queued -> "加入等待队列…"
                    t.live -> "向本轮追加指令…"
                    else -> "给 Codex 发消息…"
                }
            BasicTextField(
                room.input,
                { room.input = it },
                Modifier.weight(1f)
                    .focusRequester(editor)
                    .clip(RoundedCornerShape(23.dp))
                    .background(paint.soft)
                    .border(.65.dp, paint.line, RoundedCornerShape(23.dp))
                    .onPreviewKeyEvent {
                        val sendKey =
                            it.key == Key.Enter &&
                                !it.isShiftPressed &&
                                (it.isCtrlPressed || s.prefs.bool("enterSend"))
                        if (
                            sendKey &&
                                it.type == KeyEventType.KeyDown &&
                                it.nativeKeyEvent.repeatCount == 0 &&
                                room.canSend
                        )
                            submit(mode)
                        sendKey
                    }
                    .padding(horizontal = 15.dp, vertical = 12.dp),
                readOnly = s.busy && room.local,
                textStyle = TextStyle(color = paint.ink, fontSize = 16.sp, lineHeight = 22.sp),
                cursorBrush = SolidColor(paint.accent),
                maxLines = if (compact) 2 else 6,
                decorationBox = { field ->
                    if (room.draft.isEmpty()) Label(placeholder, 15, paint.muted)
                    field()
                },
            )
            if (compact || '\n' in room.draft || room.draft.length > 80)
                IconButton({ room.expanded = true }) { Glyph(RI.OpenInFull, desc = "展开全屏编辑") }
            val stop = t.live && room.draft.isBlank() && room.photos.isEmpty()
            val enabled = if (stop) room.ready else room.canSend
            key(expected, t.live, stop, mode) {
                Box {
                    Box(
                        Modifier.size(45.dp)
                            .clip(CircleShape)
                            .background(if (!enabled || stop) paint.soft else paint.brand)
                            .combinedClickable(
                                enabled = enabled,
                                onClick = { submit(if (stop) "interrupt" else mode) },
                                onLongClick =
                                    if (
                                        t.live &&
                                            !stop &&
                                            room.photos.isEmpty() &&
                                            room.queue.isNotEmpty()
                                    )
                                        ({ delivery = true })
                                    else null,
                            ),
                        contentAlignment = Alignment.Center,
                    ) {
                        when {
                            s.busy ->
                                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                            stop -> Glyph(RI.Stop, paint.red, 24, "中断本轮")
                            else ->
                                Glyph(
                                    when {
                                        queued -> Icons.AutoMirrored.Rounded.PlaylistAdd
                                        t.live -> RI.TurnRight
                                        else -> RI.ArrowUpward
                                    },
                                    if (enabled) Color.White else paint.muted,
                                    24,
                                    if (!t.live) "发送" else if (queued) "排队等待" else "追加到本轮",
                                )
                        }
                    }
                    if (t.live)
                        DropdownMenu(delivery, { delivery = false }, containerColor = paint.card) {
                            MenuEntry("追加到本轮", RI.TurnRight) {
                                delivery = false
                                submit("steer")
                            }
                            if (room.photos.isEmpty() && room.queue.isNotEmpty())
                                MenuEntry("排队等待", Icons.AutoMirrored.Rounded.PlaylistAdd) {
                                    delivery = false
                                    submit("enqueue")
                                }
                        }
                }
            }
            if (t.live && !stop)
                key(expected) {
                    Box(
                        Modifier.size(45.dp).clip(CircleShape).background(paint.soft).clickable(
                            enabled = room.ready
                        ) {
                            submit("interrupt")
                        },
                        contentAlignment = Alignment.Center,
                    ) {
                        Glyph(RI.Stop, if (room.ready) paint.red else paint.muted, 24, "中断本轮")
                    }
                }
        }
    }
    if (room.expanded) ExpandedComposer(room, mode, expected)
    if (permissionSheet) PermissionSheet(room) { permissionSheet = false }
    if (speedPick.isNotBlank())
        Confirm(
            "本轮使用${speedName(speedPick)}速度？",
            "加速可能增加额度或点数消耗，只对下一条消息生效。",
            "确认使用",
            { speedPick = "" },
        ) {
            room.speed = speedPick
            speedPick = ""
        }
}

@Composable
internal fun PermissionNotice(room: Room) {
    val pending = room.permissionDraft.change
    val expired = room.permissionDraft == PermissionDraft.Expired
    if (room.s.busy || pending == null && !expired) return
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Label(
            if (expired) "权限选择已失效，请重新选择或沿用当前权限。" else "发送后本会话将使用" + pending?.mode?.title,
            12,
            if (expired || pending?.mode == PermissionMode.Full) paint.orange else paint.accent,
            modifier = Modifier.weight(1f),
        )
        Pill(
            if (expired) "沿用当前权限" else "撤销",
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
        Modifier.height(35.dp)
            .clip(RoundedCornerShape(11.dp))
            .background(if (active) color.copy(.13f) else paint.soft)
            .combinedClickable(
                enabled = enabled,
                onClick = onClick,
                onLongClick = hold,
                onLongClickLabel = if (hold != null) "引用工作区文件" else null,
            )
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        if (icon != null)
            Glyph(
                icon,
                color,
                if (text.isEmpty()) 18 else 15,
                desc ?: if (icon == RI.Add) "更多选项" else null,
            )
        if (text.isNotEmpty()) Label(text, 13, color, true)
    }
}

private val commandTail = Regex("""(?:^|\s)([/@$])([^\s]{0,100})$""")

@Composable
private fun Suggestions(room: Room, photos: () -> Unit) {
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
                    if (room.full && !room.local) add("skills" to "技能")
                    if (!room.local) add("tasks" to "任务")
                    if (room.feature("canSearchFiles")) add("search" to "工作区")
                    if (room.feature("canReadChanges")) add("changes" to "改动")
                    if (room.feature("canCompact")) add("compact" to "上下文")
                    add("photos" to "添加图片")
                }
            }
            .filter { it.first.contains(query, true) }
    var options by remember(mark, query) { mutableStateOf<List<Obj>>(emptyList()) }
    val suffix = mark + query
    LaunchedEffect(mark, query) {
        delay(220)
        try {
            if (file && query.isNotEmpty()) {
                val result = room.s.read("files", "thread" to room.id, "q" to query)
                options =
                    result.jsonArray.map { fields("name" to it.jsonPrimitive.content) }.take(9)
            } else if (room.full && !room.local && !file && query.isNotEmpty()) {
                options =
                    room.s
                        .library("skills", room.id)
                        .rows()
                        .filter { it.flag("enabled") && it.label.contains(query, true) }
                        .take(9)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {}
    }
    if (commands.isEmpty() && options.isEmpty()) return
    LazyColumn(
        Modifier.fillMaxWidth()
            .heightIn(max = 170.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(paint.soft)
    ) {
        items(commands) { (name, page) ->
            Line("/$name", page) {
                room.draft = room.draft.removeSuffix(suffix)
                when (name) {
                    "photos" -> photos()
                    "plan" -> room.changeMode()
                    else -> room.page = page
                }
            }
        }
        items(options) { option ->
            Line(option.label, if (file) "文件" else "技能") {
                room.draft = room.draft.removeSuffix(suffix)
                if (file) room.draft += fileMention(option.label)
                else if (room.skills.size < 8)
                    room.skills = (room.skills + option).distinctBy { it.id }
            }
        }
    }
}
