package page.modex.app

import android.widget.Toast
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import java.util.Locale
import kotlinx.coroutines.launch

fun formatCacheByteCount(bytes: Long): String {
    val clamped = bytes.coerceAtLeast(0L)
    if (clamped == 0L) return "0 KB"
    return when {
        clamped < 1024L * 1024L -> {
            val kb = (clamped / 1024.0).coerceAtLeast(1.0)
            String.format(Locale.US, "%.0f KB", kb)
        }
        clamped < 1024L * 1024L * 1024L -> {
            val mb = clamped / (1024.0 * 1024.0)
            String.format(Locale.US, "%.1f MB", mb)
        }
        else -> {
            val gb = clamped / (1024.0 * 1024.0 * 1024.0)
            String.format(Locale.US, "%.2f GB", gb)
        }
    }
}

@Composable
fun FilesAndStorageSettingsSheet(
    s: Session,
    initialBytes: Long?,
    onUsageChanged: (Long) -> Unit,
    close: () -> Unit,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val prefs = s.prefs

    var usageBytes by remember { mutableStateOf(initialBytes) }
    var pruning by remember { mutableStateOf(false) }
    var showRetentionMenu by remember { mutableStateOf(false) }
    var showMediaMenu by remember { mutableStateOf(false) }
    var showClearConfirm by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        val measured = ModexCache.totalDiskUsageBytes()
        usageBytes = measured
        onUsageChanged(measured)
    }

    fun applyPolicyAndRefresh() {
        scope.launch {
            pruning = true
            try {
                ModexCache.pruneAllDevices()
                val measured = ModexCache.totalDiskUsageBytes()
                usageBytes = measured
                onUsageChanged(measured)
            } finally {
                pruning = false
            }
        }
    }

    val retentionDays = prefs.cacheRetentionDays
    val mediaLimitMB = prefs.cacheMediaLimitMB

    Sheet("文件与存储".loc, close) {
        ScrollBody {
            Heading("本地滚动缓存".loc)
            Panel {
                Box {
                    Line(
                        "缓存保留时长".loc,
                        if (retentionDays == ModexCache.DEFAULT_RETENTION_DAYS) {
                            "%d 天（默认）".loc(retentionDays)
                        } else {
                            "%d 天".loc(retentionDays)
                        },
                        end = { Glyph(RI.UnfoldMore, paint.sub, 18) },
                    ) {
                        showRetentionMenu = true
                    }
                    DropdownMenu(
                        expanded = showRetentionMenu,
                        onDismissRequest = { showRetentionMenu = false },
                        containerColor = paint.card,
                    ) {
                        ModexCache.RETENTION_DAY_OPTIONS.forEach { days ->
                            val label =
                                if (days == ModexCache.DEFAULT_RETENTION_DAYS) {
                                    "%d 天（默认）".loc(days)
                                } else {
                                    "%d 天".loc(days)
                                }
                            DropdownMenuItem(
                                text = { Label(label, 15, bold = days == retentionDays) },
                                trailingIcon =
                                    if (days == retentionDays) {
                                        { Glyph(RI.Check, paint.accent, 18) }
                                    } else null,
                                onClick = {
                                    showRetentionMenu = false
                                    if (days != retentionDays) {
                                        prefs.cacheRetentionDays = days
                                        applyPolicyAndRefresh()
                                    }
                                },
                            )
                        }
                    }
                }

                DividerLine(16)

                Box {
                    Line(
                        "媒体缓存上限".loc,
                        if (mediaLimitMB == ModexCache.DEFAULT_MEDIA_LIMIT_MB) {
                            "%d MB（默认）".loc(mediaLimitMB)
                        } else {
                            "%d MB".loc(mediaLimitMB)
                        },
                        end = { Glyph(RI.UnfoldMore, paint.sub, 18) },
                    ) {
                        showMediaMenu = true
                    }
                    DropdownMenu(
                        expanded = showMediaMenu,
                        onDismissRequest = { showMediaMenu = false },
                        containerColor = paint.card,
                    ) {
                        ModexCache.MEDIA_LIMIT_MB_OPTIONS.forEach { mb ->
                            val label =
                                if (mb == ModexCache.DEFAULT_MEDIA_LIMIT_MB) {
                                    "%d MB（默认）".loc(mb)
                                } else {
                                    "%d MB".loc(mb)
                                }
                            DropdownMenuItem(
                                text = { Label(label, 15, bold = mb == mediaLimitMB) },
                                trailingIcon =
                                    if (mb == mediaLimitMB) {
                                        { Glyph(RI.Check, paint.accent, 18) }
                                    } else null,
                                onClick = {
                                    showMediaMenu = false
                                    if (mb != mediaLimitMB) {
                                        prefs.cacheMediaLimitMB = mb
                                        applyPolicyAndRefresh()
                                    }
                                },
                            )
                        }
                    }
                }

                DividerLine(16)

                Line(
                    "当前本地缓存".loc,
                    end = {
                        val measured = usageBytes
                        if (pruning || measured == null) {
                            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        } else {
                            Label(formatCacheByteCount(measured), 14, paint.sub, mono = true)
                        }
                    },
                )
            }
            Foot("历史对话记录与查看过的图片将按设定保留时长与媒体上限自动滚动清理，无需每次重新向网关拉取。".loc)

            Panel {
                Line(
                    "清空本地缓存".loc,
                    tint = paint.red,
                    icon = RI.DeleteSweep,
                    end = {},
                ) {
                    if (!pruning) showClearConfirm = true
                }
            }
            Foot("清空缓存仅移除本机离线会话、图片与公式渲染副本，不会影响已配对主机与电脑端对话。".loc)
        }

        if (showClearConfirm) {
            Confirm(
                title = "确定清空本地缓存？".loc,
                body = "本机缓存的会话记录、图片预览及渲染缓存将被清理，不会影响已配对主机与电脑端对话，下次打开时将按需重新同步。".loc,
                accept = "清空".loc,
                cancel = { showClearConfirm = false },
                danger = true,
            ) {
                showClearConfirm = false
                scope.launch {
                    pruning = true
                    try {
                        ModexCache.clearAllLocalCaches()
                        val measured = ModexCache.totalDiskUsageBytes()
                        usageBytes = measured
                        onUsageChanged(measured)
                        Toast.makeText(context, "已清空本地缓存".loc, Toast.LENGTH_SHORT).show()
                    } finally {
                        pruning = false
                    }
                }
            }
        }
    }
}
