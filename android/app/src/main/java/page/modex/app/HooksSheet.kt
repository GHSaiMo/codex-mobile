package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.IconButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException

/**
 * Read-only lifecycle hooks inventory sheet matching Modex iOS `ModexLifecycleHooksSheet`.
 * Fetches `GET /v1/library?kind=hooks` and never exposes raw shell commands or local file paths.
 */
@Composable
fun HooksSheet(s: Session, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    var serial by remember { mutableIntStateOf(0) }
    var hooks by remember(serial) { mutableStateOf<List<Obj>?>(null) }
    var unavailable by remember(serial) { mutableStateOf<String?>(null) }
    var loading by remember(serial) { mutableStateOf(false) }

    LaunchedEffect(s.device.id, s.revision, serial) {
        if (!s.access.full) {
            hooks = null
            unavailable = "请更新电脑上的 Modex 网关以查看生命周期 Hooks。".loc
            loading = false
            return@LaunchedEffect
        }
        loading = true
        unavailable = null
        try {
            val result = s.library("hooks").rows()
            hooks = result
            unavailable = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: GatewayException) {
            hooks = null
            unavailable =
                when (e.fault) {
                    Fault.REJECTED ->
                        "当前电脑端网关或 Codex 版本暂不支持读取生命周期 Hooks，请更新网关后重试。".loc
                    Fault.DENIED -> "请更新电脑上的 Modex 网关以查看生命周期 Hooks。".loc
                    else -> e.notice().loc
                }
        } catch (e: Exception) {
            hooks = null
            unavailable = e.notice().loc
        } finally {
            loading = false
        }
    }

    Sheet(
        "生命周期 Hooks".loc,
        close,
        trailing = {
            IconButton(onClick = { if (!loading) serial++ }) {
                Glyph(RI.Refresh, desc = "刷新".loc)
            }
        },
    ) {
        ScrollBody {
            when {
                unavailable != null -> {
                    EmptyView(
                        "暂不可用".loc,
                        unavailable.orEmpty(),
                        RI.Hub,
                        retry = if (s.access.full) ({ serial++ }) else null,
                    )
                }
                loading && hooks == null -> {
                    Busy()
                }
                hooks.isNullOrEmpty() -> {
                    EmptyView(
                        "暂无生命周期 Hooks".loc,
                        "当前电脑端 Codex 未检测到已启用的生命周期钩子配置。".loc,
                        RI.Hub,
                    )
                }
                else -> {
                    val items = hooks.orEmpty()
                    Heading("已配置 Hooks（%d）".loc(items.size))
                    Panel {
                        items.forEachIndexed { index, hook ->
                            if (index > 0) DividerLine(16)
                            HookItemRow(hook)
                        }
                    }
                    Foot("生命周期 Hooks 为电脑端本地配置，移动端仅提供只读查看，不支持远程修改。".loc)
                }
            }
        }
    }
}

@Composable
private fun HookItemRow(hook: Obj) {
    val enabled = hook.flag("enabled")
    val detail = hook.str("detail")
    val events = hook.strings("options")
    val badgeColor = if (enabled) paint.green else paint.sub

    Column(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Label(hook.label, 15, bold = true, modifier = Modifier.weight(1f), lines = 2)
            Box(
                Modifier.clip(CircleShape)
                    .background(badgeColor.copy(alpha = 0.12f))
                    .padding(horizontal = 8.dp, vertical = 3.dp)
            ) {
                Label(
                    if (enabled) "已启用".loc else "已停用".loc,
                    11,
                    badgeColor,
                    bold = true,
                    lines = 1,
                )
            }
        }
        if (detail.isNotBlank()) {
            Label(detail, 13, paint.sub)
        }
        if (events.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                events.forEach { tag ->
                    Box(
                        Modifier.clip(CircleShape)
                            .background(paint.accent.copy(alpha = 0.10f))
                            .padding(horizontal = 8.dp, vertical = 3.dp)
                    ) {
                        Label(tag, 11, paint.accent, mono = true, lines = 1)
                    }
                }
            }
        }
    }
}
