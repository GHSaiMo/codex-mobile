package page.modex.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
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
        val appCtx = applicationContext
        lifecycleScope.launch(Dispatchers.IO) {
            val expiration = System.currentTimeMillis() - 3600_000
            val dir = appCtx.cacheDir
            File(dir, "exports")
                .listFiles()
                ?.filter { it.lastModified() < expiration }
                ?.forEach { runCatching { it.delete() } }
            File(dir, "attachment_preview")
                .listFiles()
                ?.filter { it.lastModified() < expiration }
                ?.forEach { runCatching { it.delete() } }
            File(dir, HTML_PREVIEW_SUBDIR)
                .listFiles()
                ?.filter { it.lastModified() < expiration }
                ?.forEach { runCatching { it.delete() } }
            dir
                .listFiles { f -> f.isFile && f.name.startsWith("html-preview-") && f.name.endsWith(".html") }
                ?.filter { it.lastModified() < expiration }
                ?.forEach { runCatching { it.delete() } }
            ShareInbox.cleanupStale(appCtx)
        }
        handleLaunchIntent(intent, allowShareIntake = savedInstanceState == null)
        ModexNotificationManager.attach(applicationContext, mobile)
        setContent {
            val dark =
                when (mobile.prefs.text("theme")) {
                    "深色" -> true
                    "浅色" -> false
                    else -> isSystemInDarkTheme()
                }
            val fontScale = mobile.prefs.fontScaleMultiplier
            val activeLanguage by L10n.resolvedLangFlow.collectAsState()
            DisposableEffect(dark) {
                val style = if (dark) SystemBarStyle.dark(0) else SystemBarStyle.light(0, 0)
                enableEdgeToEdge(style, style)
                onDispose {}
            }
            ModexStyle(dark = dark, fontScale = fontScale) {
                CompositionLocalProvider(LocalAppLanguage provides activeLanguage) {
                    Box(Modifier.fillMaxSize().background(paint.canvas)) {
                        ExportHost(mobile) { MobileRoot(mobile) }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunchIntent(intent, allowShareIntake = true)
    }

    private fun handleLaunchIntent(intent: Intent?, allowShareIntake: Boolean) {
        if (intent == null) return
        if (intent.getBooleanExtra(EXTRA_DEMO_MODE, false)) {
            intent.removeExtra(EXTRA_DEMO_MODE)
            mobile.enterDemoModeFromIntent(allowWhenPaired = BuildConfig.DEBUG)
            return
        }
        val threadId = intent.getStringExtra(EXTRA_THREAD_ID)?.trim().orEmpty()
        if (threadId.isNotEmpty()) {
            val deviceId = intent.getStringExtra(EXTRA_DEVICE_ID)?.trim()?.ifBlank { null }
            intent.removeExtra(EXTRA_THREAD_ID)
            intent.removeExtra(EXTRA_DEVICE_ID)
            mobile.openThreadFromNotification(threadId = threadId, deviceId = deviceId)
            return
        }
        if (allowShareIntake) {
            handleShareIntent(intent)
        }
    }

    @Suppress("DEPRECATION")
    private fun handleShareIntent(intent: Intent) {
        val action = intent.action ?: return
        val uris = mutableListOf<Uri>()
        var extraText: String? = null
        when (action) {
            Intent.ACTION_SEND -> {
                val streamUri =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                    } else {
                        intent.getParcelableExtra(Intent.EXTRA_STREAM)
                    }
                if (streamUri != null) uris.add(streamUri)
                extraText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()?.ifBlank { null }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val list =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                    } else {
                        intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                    }
                if (list != null) uris.addAll(list)
                extraText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()?.ifBlank { null }
            }
            Intent.ACTION_VIEW -> {
                val dataUri = intent.data
                if (dataUri != null && dataUri.scheme.equals("content", ignoreCase = true)) {
                    uris.add(dataUri)
                }
            }
            else -> return
        }
        if (uris.isEmpty() && extraText.isNullOrBlank()) return

        // Clear action/extras immediately so configuration changes do not re-stage duplicates.
        intent.action = Intent.ACTION_MAIN
        intent.removeExtra(Intent.EXTRA_STREAM)
        intent.removeExtra(Intent.EXTRA_TEXT)
        intent.data = null

        val safeUris = uris.filter { ShareInbox.isSafeExternalShareUri(applicationContext, it) }
        val suppressDuplicateZipText =
            safeUris.isNotEmpty() &&
                !extraText.isNullOrBlank() &&
                (extraText.endsWith(".zip", ignoreCase = true) ||
                    extraText.startsWith("聊天记录"))

        val appCtx = applicationContext
        if (safeUris.isNotEmpty()) {
            lifecycleScope.launch(Dispatchers.IO) {
                ShareInbox.stage(appCtx, safeUris)
            }
        }
        if (!extraText.isNullOrBlank() && !suppressDuplicateZipText) {
            ShareInbox.stageText(extraText)
        }
    }

    override fun onStart() {
        super.onStart()
        mobile.visible(true)
        AppUpdateInstaller.onAppResumed(applicationContext)
    }

    override fun onStop() {
        mobile.visible(false)
        ModexCache.flushPendingWrites()
        super.onStop()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        // Application.onTrimMemory already dispatches ModexCache.onTrimMemory(level) once.
        trimMemoryHooks.forEach { hook -> runCatching { hook(level) } }
    }

    override fun onDestroy() {
        destroyHooks.forEach { hook -> runCatching { hook() } }
        super.onDestroy()
    }

    companion object {
        const val EXTRA_THREAD_ID = "extra_thread_id"
        const val EXTRA_DEVICE_ID = "extra_device_id"
        const val EXTRA_DEMO_MODE = "demo_mode"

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
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val s = m.session
    when {
        !m.ready ->
            Box(Modifier.fillMaxSize().safeDrawingPadding()) {
                if (m.loading) Busy()
                else EmptyView("设备配对信息暂不可用".loc, m.issue.orEmpty(), RI.Lock) { m.unlock() }
            }
        m.active == null -> Pairing(m)
        s == null ->
            Box(Modifier.fillMaxSize().safeDrawingPadding()) {
                ConnectionPage(m)
            }
        else ->
            Box(Modifier.fillMaxSize().safeDrawingPadding()) {
                key(s) { MainPages(s) }
            }
    }
    m.alert?.let { alert ->
        AlertDialog(
            onDismissRequest = { m.alert = null },
            title = { Label("Modex", 18, bold = true) },
            text = { Label(alert, 15, paint.sub) },
            confirmButton = { TextButton(onClick = { m.alert = null }) { Text("知道了".loc) } },
        )
    }
}

@Composable
private fun ConnectionPage(m: Mobile) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    var show by remember { mutableStateOf(false) }
    val hostName = m.active?.label ?: "Modex"
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        when {
            m.revoked -> {
                Logo()
                Spacer(Modifier.height(12.dp))
                Label(hostName, 22, bold = true)
                EmptyView("设备配对已移除".loc, m.issue.orEmpty(), RI.CloudOff, null)
            }
            m.issue == null -> {
                Logo()
                Spacer(Modifier.height(10.dp))
                Label(hostName, 20, bold = true)
                Spacer(Modifier.height(12.dp))
                HomeRefreshingSkeletonView()
            }
            else -> {
                HomeOfflineErrorCard(
                    hostName = hostName,
                    error = m.issue.orEmpty(),
                    retrying = m.loading,
                    onRetry = { m.reconnectNow() },
                    onSwitchHost = if (m.hosts.devices.size > 1) ({ show = true }) else null,
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        TextButton(onClick = { show = true }) { Text("已配对主机".loc) }
    }
    if (show) HostsSheet(m) { show = false }
}

@Composable
fun HostsSheet(m: Mobile, close: () -> Unit) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    var edit by remember { mutableStateOf<Device?>(null) }
    var remove by remember { mutableStateOf<Device?>(null) }
    var add by remember { mutableStateOf("") }
    Sheet("已配对主机".loc, close) {
        ScrollBody {
            Heading("选择电脑".loc)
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
                                    Glyph(RI.MoreHoriz, desc = "主机选项".loc)
                                }
                                DropdownMenu(menu, { menu = false }, containerColor = paint.card) {
                                    DropdownMenuItem(
                                        { Text("设置别名".loc) },
                                        onClick = {
                                            menu = false
                                            edit = device
                                        },
                                    )
                                    DropdownMenuItem(
                                        { Text("解除配对".loc, color = paint.red) },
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
            Foot("轻点主机切换，也可在首页标题左右轻扫。每台电脑单独配对。".loc)
            Heading("添加主机".loc)
            Panel {
                Line("扫码配对".loc, icon = RI.QrCodeScanner) { add = "scan" }
                DividerLine(16)
                Line("链接配对".loc, icon = RI.Link) { add = "link" }
                DividerLine(16)
                Line("手动安装网关".loc, icon = RI.Terminal) { add = "setup" }
            }
        }
        edit?.let { d ->
            EditDialog("主机别名".loc, d.label, "显示名称".loc, { edit = null }, max = 48) {
                m.rename(d.id, it)
                edit = null
            }
        }
        remove?.let { d ->
            AlertDialog(
                onDismissRequest = { remove = null },
                title = { Label("解除与「%s」的配对？".loc(d.label), 18, bold = true) },
                text = {
                    Column {
                        Label("通知电脑会同时从网关移除该设备。如果只从手机移除，仍需在电脑端管理页手动移除。".loc, 14, paint.sub)
                        TextButton(
                            onClick = {
                                remove = null
                                m.remove(d, false)
                            }
                        ) {
                            Text("仅从手机移除".loc, color = paint.red)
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
                        Text("通知电脑并移除".loc, color = paint.red)
                    }
                },
                dismissButton = { TextButton(onClick = { remove = null }) { Text("取消".loc) } },
            )
        }
        if (add.isNotBlank()) Pairing(m, { add = "" }, add)
    }
}
