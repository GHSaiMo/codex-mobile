package page.modex.app

import androidx.compose.material.icons.rounded.*
import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException

internal enum class PermissionMode(val key: String, private val labelKey: String, private val detailKey: String) {
    ReadOnly("readOnly", "只读", "本地命令默认只能读取。写入或联网时按需审批。"),
    Workspace("workspace", "默认权限", "可在工作区和临时目录内写入。访问其他位置或联网时按需审批。"),
    Full("full", "完全访问", "可读写电脑上的任意文件、联网和运行命令，无需逐次审批。");

    val title: String get() = labelKey.loc
    val detail: String get() = detailKey.loc

    fun allowed(access: Access) =
        access.full && access.allows("permissionModes") && (this != Full || access.allows("fullAccess"))
}

internal data class PermissionChange(val mode: PermissionMode, val version: String) {
    fun forMessage(kind: String, access: Access): Obj? {
        if (kind !in listOf("start", "create", "standalone")) return null
        if (!mode.allowed(access)) fail(Fault.DENIED)
        if (version.length != 64) fail(Fault.CHANGED)
        return fields("mode" to mode.key, "version" to version)
    }
}

// Never silently fall back to a potentially broader desktop profile after
// a reconnect, failed submission or restored draft.
internal sealed interface PermissionDraft {
    data object Inherit : PermissionDraft
    data object Expired : PermissionDraft
    data class Pending(val request: PermissionChange) : PermissionDraft

    val change: PermissionChange?
        get() = (this as? Pending)?.request

    fun invalidate(): PermissionDraft = if (this == Inherit) Inherit else Expired
}

internal fun permissionTitle(key: String) =
    PermissionMode.entries.find { it.key == key }?.title
        ?: if (key == "custom") "自定义权限".loc else "会话权限".loc

@Composable
internal fun PermissionSheet(room: Room, close: () -> Unit) {
    val access = room.s.access
    val blocked =
        room.timeline.live || room.queue.flag("more") || room.queue["items"].rows().isNotEmpty()
    val current = room.timeline.settings.str("permission")
    var options by remember { mutableStateOf<Obj?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var confirm by remember { mutableStateOf(false) }
    val allowed = access.full && access.allows("permissionModes")
    LaunchedEffect(allowed, blocked) {
        options = null
        error = null
        confirm = false
        if (!allowed || blocked) return@LaunchedEffect
        try {
            val result =
                room.s.read(
                    "library",
                    "kind" to "permissions",
                    "thread" to if (room.local) "" else room.id,
                    "project" to if (room.local) room.row.str("project") else "",
                ).obj()
            if (result.str("version").length != 64 || current != result.str("current"))
                fail(Fault.CHANGED)
            options = result
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice().loc
        }
    }
    fun choose(mode: PermissionMode?) {
        val preview = options ?: return
        if (!room.ready || blocked || current != preview.str("current")) return
        if (mode != null && (!mode.allowed(access) || mode.key !in preview.strings("choices"))) return
        room.permissionDraft =
            if (mode == null || mode.key == current) PermissionDraft.Inherit
            else PermissionDraft.Pending(PermissionChange(mode, preview.str("version")))
        close()
    }
    Sheet("会话权限".loc, close, full = false) {
        ScrollBody {
            if (current.isNotBlank()) Foot("当前权限".loc + " · " + permissionTitle(current))
            when {
                !allowed -> Foot("在电脑的 Modex 网关打开「已配对设备」，勾选「允许切换会话权限」并保存，然后在手机首页下拉刷新。".loc)
                blocked -> Foot("任务结束且队列清空后，才能切换会话权限。".loc)
                error != null -> Foot(error.orEmpty())
                options == null -> Foot("正在核对电脑权限…".loc)
                else -> {
                    Foot("发送后，本轮及后续轮次都使用所选权限，电脑和手机同步生效。".loc)
                    Panel {
                        Line(if (room.local) "沿用桌面设置".loc else "保持当前权限".loc, icon = RI.DesktopWindows) {
                            choose(null)
                        }
                        val selected = room.permissionDraft.change?.mode?.key ?: current
                        PermissionMode.entries.forEach { mode ->
                            if (mode.allowed(access) && mode.key in options.obj().strings("choices")) {
                                DividerLine(16)
                                Line(
                                    mode.title,
                                    icon = if (mode.key == selected) RI.Check else RI.Security,
                                    sub = mode.detail,
                                    tint = if (mode == PermissionMode.Full) paint.orange else paint.ink,
                                ) {
                                    if (mode == PermissionMode.Full && current != mode.key)
                                        confirm = true
                                    else choose(mode)
                                }
                            }
                        }
                    }
                    if (options.obj().strings("choices").isEmpty())
                        Foot("电脑策略未提供可切换的权限。".loc)
                    if (!access.allows("fullAccess"))
                        Foot("如需在手机上选择完全访问，请在电脑上勾选「另允许选择完全访问」。".loc)
                }
            }
        }
    }
    if (confirm && !blocked)
        Confirm(
            "允许本会话完全访问电脑？".loc,
            "发送后，本轮及后续轮次可读写任意文件、联网和执行命令，无需逐次审批。其他能控制本会话的设备也能使用这些权限。撤销手机授权不会重置会话权限。".loc,
            "选择完全访问".loc,
            { confirm = false },
            danger = true,
        ) { choose(PermissionMode.Full) }
}
