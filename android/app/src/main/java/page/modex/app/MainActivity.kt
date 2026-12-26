package page.modex.app

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.animation.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.*
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

class MainActivity : ComponentActivity() {
    private val mobile: Mobile by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val expiration = System.currentTimeMillis() - 3600_000
        File(cacheDir, "exports")
            .listFiles()
            ?.filter { it.lastModified() < expiration }
            ?.forEach { it.delete() }
        handleNotificationIntent(intent)
        setContent {
            val dark =
                when (mobile.prefs.text("theme")) {
                    "深色" -> true
                    "浅色" -> false
                    else -> isSystemInDarkTheme()
                }
            val fontScale = mobile.prefs.fontScaleMultiplier
            val activeLanguage by L10n.currentLangFlow.collectAsState()
            DisposableEffect(dark) {
                val style = if (dark) SystemBarStyle.dark(0) else SystemBarStyle.light(0, 0)
                enableEdgeToEdge(style, style)
                onDispose {}
            }
            ModexStyle(dark = dark, fontScale = fontScale) {
                CompositionLocalProvider(LocalAppLanguage provides activeLanguage) {
                    Box(Modifier.fillMaxSize().background(paint.canvas).safeDrawingPadding()) {
                        ExportHost(mobile) { MobileRoot(mobile) }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleNotificationIntent(intent)
    }

    private fun handleNotificationIntent(intent: Intent?) {
        if (intent == null) return
        val threadId = intent.getStringExtra(EXTRA_THREAD_ID)?.trim().orEmpty()
        if (threadId.isEmpty()) return
        val deviceId = intent.getStringExtra(EXTRA_DEVICE_ID)?.trim()?.ifBlank { null }
        intent.removeExtra(EXTRA_THREAD_ID)
        intent.removeExtra(EXTRA_DEVICE_ID)
        mobile.openThreadFromNotification(threadId = threadId, deviceId = deviceId)
    }

    override fun onStart() {
        super.onStart()
        mobile.visible(true)
    }

    override fun onStop() {
        mobile.visible(false)
        ModexCache.flushPendingWrites()
        super.onStop()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        ModexCache.onTrimMemory(level)
        trimMemoryHooks.forEach { hook -> runCatching { hook(level) } }
    }

    override fun onDestroy() {
        destroyHooks.forEach { hook -> runCatching { hook() } }
        super.onDestroy()
    }

    companion object {
        const val EXTRA_THREAD_ID = "extra_thread_id"
        const val EXTRA_DEVICE_ID = "extra_device_id"

        private val trimMemoryHooks = CopyOnWriteArrayList<(Int) -> Unit>()
        private val destroyHooks = CopyOnWriteArrayList<() -> Unit>()

        /**
         * Registers a callback invoked from `MainActivity.onTrimMemory(level)` (e.g. for
         * KaTeX/Mermaid offscreen WebView memory trimming). Returns an unregister handle.
         */
        fun registerTrimMemoryHook(hook: (Int) -> Unit): () -> Unit {
            if (!trimMemoryHooks.contains(hook)) trimMemoryHooks.add(hook)
            return { trimMemoryHooks.remove(hook) }
        }

        /**
         * Registers a callback invoked from `MainActivity.onDestroy()` (e.g. for releasing
         * KaTeX/Mermaid offscreen WebView instances cleanly). Returns an unregister handle.
         */
        fun registerDestroyHook(hook: () -> Unit): () -> Unit {
            if (!destroyHooks.contains(hook)) destroyHooks.add(hook)
            return { destroyHooks.remove(hook) }
        }

        fun unregisterTrimMemoryHook(hook: (Int) -> Unit) {
            trimMemoryHooks.remove(hook)
        }

        fun unregisterDestroyHook(hook: () -> Unit) {
            destroyHooks.remove(hook)
        }
    }
}

@Composable
private fun MobileRoot(m: Mobile) {
    val s = m.session
    when {
        !m.ready ->
            if (m.loading) Busy()
            else EmptyView("设备授权暂不可用", m.issue.orEmpty(), RI.Lock) { m.unlock() }
        m.active == null -> Pairing(m)
        s == null -> ConnectionPage(m)
        else -> key(s) { MainPages(s) }
    }
    m.alert?.let { alert ->
        AlertDialog(
            onDismissRequest = { m.alert = null },
            title = { Label("Modex", 18, bold = true) },
            text = { Label(alert, 15, paint.sub) },
            confirmButton = { TextButton(onClick = { m.alert = null }) { Text("知道了") } },
        )
    }
}

@Composable
private fun ConnectionPage(m: Mobile) {
    var show by remember { mutableStateOf(false) }
    Column(
        Modifier.fillMaxSize(),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Logo()
        Spacer(Modifier.height(12.dp))
        Label(m.active?.label ?: "Modex", 22, bold = true)
        if (m.issue == null && m.loading) Busy()
        else
            EmptyView(
                if (m.revoked) "设备授权已撤销" else "未能连接到主机",
                m.issue.orEmpty(),
                RI.CloudOff,
                if (m.revoked) null else ({ m.refreshNow() }),
            )
        TextButton(onClick = { show = true }) { Text("已配对主机") }
    }
    if (show) HostsSheet(m) { show = false }
}

@Composable
fun HostsSheet(m: Mobile, close: () -> Unit) {
    var edit by remember { mutableStateOf<Device?>(null) }
    var remove by remember { mutableStateOf<Device?>(null) }
    var add by remember { mutableStateOf("") }
    Sheet("已配对主机", close) {
        ScrollBody {
            Heading("选择电脑")
            Panel {
                m.hosts.devices.forEachIndexed { index, device ->
                    if (index > 0) DividerLine(16)
                    val selected = device.id == m.hosts.active
                    var menu by remember { mutableStateOf(false) }
                    Line(
                        device.label,
                        icon = RI.Computer,
                        sub = device.host.displayEndpoint.ifBlank { device.name },
                        end = {
                            if (selected)
                                Glyph(
                                    RI.CheckCircle,
                                    if (m.issue == null) paint.green else paint.orange,
                                )
                            Box {
                                IconButton(onClick = { menu = true }) {
                                    Glyph(RI.MoreHoriz, desc = "主机选项")
                                }
                                DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
                                    DropdownMenuItem(
                                        { Text("设置别名") },
                                        onClick = {
                                            menu = false
                                            edit = device
                                        },
                                    )
                                    DropdownMenuItem(
                                        { Text("解除配对", color = paint.red) },
                                        onClick = {
                                            menu = false
                                            remove = device
                                        },
                                    )
                                }
                            }
                        },
                    ) {
                        if (selected) close() else m.select(device.id, close)
                    }
                }
            }
            Foot("轻点主机切换，也可在首页标题左右轻扫。每台电脑单独配对和授权。")
            Heading("添加主机")
            Panel {
                Line("扫码配对", icon = RI.QrCodeScanner) { add = "scan" }
                DividerLine(16)
                Line("链接配对", icon = RI.Link) { add = "link" }
                DividerLine(16)
                Line("手动安装网关", icon = RI.Terminal) { add = "setup" }
            }
        }
        edit?.let { d ->
            EditDialog("主机别名", d.label, "显示名称", { edit = null }, max = 48) {
                m.rename(d.id, it)
                edit = null
            }
        }
        remove?.let { d ->
            AlertDialog(
                onDismissRequest = { remove = null },
                title = { Label("解除与「${d.label}」的配对？", 18, bold = true) },
                text = {
                    Column {
                        Label("通知电脑会同时撤销网关权限。如果只从手机移除，仍需在电脑端手动撤销权限。", 14, paint.sub)
                        TextButton(
                            onClick = {
                                remove = null
                                m.remove(d, false)
                            }
                        ) {
                            Text("仅从手机移除", color = paint.red)
                        }
                    }
                },
                confirmButton = {
                    TextButton(
                        onClick = {
                            remove = null
                            m.remove(d, true)
                        }
                    ) {
                        Text("通知电脑并移除", color = paint.red)
                    }
                },
                dismissButton = { TextButton(onClick = { remove = null }) { Text("取消") } },
            )
        }
        if (add.isNotBlank()) Pairing(m, { add = "" }, add)
    }
}
