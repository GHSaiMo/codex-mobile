package page.modex.app

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import java.io.File
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Immutable
internal data class DeviceNetworkSnapshot(
    val observed: Boolean = false,
    val connected: Boolean = true,
    val isWifi: Boolean = false,
    val isCellular: Boolean = false,
    val isEthernet: Boolean = false,
    val isVpn: Boolean = false,
) {
    fun displayLabel(): String {
        if (!observed) return "检测中…".loc
        if (!connected) return "无网络连接".loc
        val base =
            when {
                isWifi -> "Wi-Fi"
                isEthernet -> "有线网络".loc
                isCellular -> "蜂窝网络".loc
                isVpn -> "VPN"
                else -> "已联网".loc
            }
        return if (isVpn && base != "VPN") "$base (VPN)" else base
    }

    fun redactedSummary(): String {
        if (!observed) return "unknown"
        if (!connected) return "offline"
        val parts = buildList {
            if (isWifi) add("wifi")
            if (isEthernet) add("wired")
            if (isCellular) add("cellular")
            if (isEmpty() && !isVpn) add("other")
            if (isVpn) add("vpn")
        }
        return parts.joinToString("+")
    }
}

internal fun inspectCurrentNetwork(cm: ConnectivityManager?): DeviceNetworkSnapshot {
    if (cm == null) return DeviceNetworkSnapshot(observed = true, connected = false)
    val active = cm.activeNetwork
    val caps = active?.let { runCatching { cm.getNetworkCapabilities(it) }.getOrNull() }
    val vpnActive =
        runCatching {
                @Suppress("DEPRECATION")
                cm.allNetworks.any { net ->
                    cm.getNetworkCapabilities(net)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ==
                        true
                }
            }
            .getOrDefault(false) ||
            (caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true)

    if (caps == null) {
        return DeviceNetworkSnapshot(observed = true, connected = false, isVpn = vpnActive)
    }
    val hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    return DeviceNetworkSnapshot(
        observed = true,
        connected = hasInternet,
        isWifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI),
        isCellular = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR),
        isEthernet = caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET),
        isVpn = vpnActive,
    )
}

internal fun isVpnActive(context: Context): Boolean {
    val cm =
        runCatching { context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager }
            .getOrNull()
    return inspectCurrentNetwork(cm).isVpn
}

internal fun vpnLanDiagnosticHint(
    network: DeviceNetworkSnapshot,
    hasLanEndpoints: Boolean,
): String? {
    if (!network.observed || !network.isVpn || !hasLanEndpoints) return null
    return "检测到本机已开启 VPN：局域网直连仅绕过系统 HTTP 代理，VPN 虚拟网卡仍可能接管局域网流量并造成高延迟或断连。建议在 VPN 中开启「绕过局域网」或将 Modex 加入直连白名单。".loc
}

internal fun platformDisplayName(raw: String?): String =
    when (raw?.trim()?.lowercase()) {
        "darwin", "macos", "mac" -> "macOS"
        "windows", "win" -> "Windows"
        "linux" -> "Linux"
        else -> "未知".loc
    }

internal fun latestDeviceFor(device: Device): Device {
    val (mergedHost, mergedKey) = ModexE2EE.latestState(device.id, device.host, device.e2eeKey)
    return Device(
        id = device.id,
        host = mergedHost,
        token = device.token,
        name = device.name,
        alias = device.alias,
        e2eeKey = mergedKey ?: device.e2eeKey,
    )
}

internal fun hasDeviceE2EEKey(device: Device): Boolean {
    val (_, mergedKey) = ModexE2EE.latestState(device.id, device.host, device.e2eeKey)
    return mergedKey?.let { ModexE2EE.decodeBase64Flexible(it)?.size == 32 } == true
}

/**
 * Generates a strictly redacted Markdown diagnostic report containing ZERO tokens, hostnames,
 * aliases, device IDs, LAN IPs, relay domains, certificate pins, or conversation titles.
 */
internal fun buildRedactedDiagnosticMarkdown(
    device: Device,
    snapshot: Snapshot?,
    transport: ActiveTransport?,
    measuredRttMs: Int?,
    lastProbeBucket: String,
    network: DeviceNetworkSnapshot,
    appVersionName: String = BuildConfig.VERSION_NAME,
    appVersionCode: Int = BuildConfig.VERSION_CODE,
    stateSyncMs: Int? = null,
): String {
    val latest = latestDeviceFor(device)
    val timestamp = Instant.now().toString()
    val lanCount = latest.host.addresses.count(Host::lan)
    val relayUrl = latest.host.relayUrl.orEmpty()
    val hasRelay = relayUrl.isNotBlank()
    val isOfficialRelay = hasRelay && RelayPoolResolver.isOfficialRelayHost(relayUrl)
    val hasE2EE = hasDeviceE2EEKey(latest)
    val hasPin = latest.host.pin.length == 64

    val transportKind =
        when (transport?.kind) {
            ActiveTransport.Kind.LAN -> "lan_tls_1_3"
            ActiveTransport.Kind.RELAY -> "e2ee_relay"
            null -> "none"
        }
    val effectiveRtt = measuredRttMs ?: transport?.rttMs?.takeIf { it > 0 }
    val rttField = effectiveRtt?.let { "${it.coerceAtLeast(1)} ms" } ?: "n/a"

    val scopeBucket =
        when {
            snapshot == null -> "unknown"
            snapshot.access.changed -> "paused"
            snapshot.access.full -> "full"
            snapshot.access.scope.isBlank() -> "overview"
            else -> "single_thread"
        }

    val totalFlags = Access.allFlags.size
    val grantedCount =
        if (snapshot == null) 0 else Access.allFlags.count { snapshot.access.allows(it) }
    val hostPlatform = snapshot?.platform?.takeIf { it.isNotBlank() } ?: "unknown"
    val gwVer = snapshot?.gatewayVersion?.takeIf { it.isNotBlank() } ?: "unknown"
    val desktopConnected = snapshot?.connected?.toString() ?: "unknown"
    val accountPaused = (snapshot?.access?.changed == true).toString()

    return buildString {
        appendLine("# Modex Network Diagnostic Report (Redacted)")
        appendLine()
        appendLine("- **Generated (UTC)**: `$timestamp`")
        appendLine(
            "- **Client**: `Modex Android $appVersionName ($appVersionCode)` · `Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})`"
        )
        appendLine(
            "- **Redaction Policy**: Tokens, hostnames, aliases, device IDs, LAN IPs, relay domains, certificate pins, and conversation titles are strictly excluded."
        )
        appendLine()
        appendLine("## Device Network")
        appendLine("- **Network Reachable**: `${network.connected}`")
        appendLine("- **Interface Summary**: `${network.redactedSummary()}`")
        appendLine("- **VPN Active**: `${network.isVpn}`")
        if (network.isVpn && lanCount > 0) {
            appendLine(
                "- **VPN LAN Bypass Note**: `lan_direct_bypasses_http_proxy_only_vpn_tun_may_still_intercept`"
            )
        }
        appendLine()
        appendLine("## Transport & Security")
        appendLine("- **Active Transport**: `$transportKind`")
        appendLine("- **Measured RTT**: `$rttField`")
        if (stateSyncMs != null) {
            appendLine("- **Desktop State Sync**: `${stateSyncMs.coerceAtLeast(1)} ms`")
        }
        appendLine("- **Last Active Probe**: `$lastProbeBucket`")
        appendLine("- **Configured LAN Endpoints**: `$lanCount`")
        appendLine("- **Relay Configured**: `$hasRelay` (`official_modex_pool=$isOfficialRelay`)")
        appendLine("- **E2EE Device Key Present**: `$hasE2EE`")
        appendLine("- **TLS Leaf SHA-256 Pin Present**: `$hasPin`")
        appendLine()
        appendLine("## Gateway Status")
        appendLine("- **Desktop Connected**: `$desktopConnected`")
        appendLine("- **Account Changed / Paused**: `$accountPaused`")
        appendLine("- **Host Platform**: `$hostPlatform`")
        appendLine("- **Gateway Version**: `$gwVer`")
        appendLine("- **Access Scope Class**: `$scopeBucket`")
        appendLine("- **Granted Capabilities**: `$grantedCount/$totalFlags`")
    }
}

private fun redactedErrorBucket(error: Throwable): String {
    val fault = (error as? GatewayException)?.fault ?: return "network_error"
    return when (fault) {
        Fault.OFFLINE -> "offline"
        Fault.REVOKED -> "revoked"
        Fault.DENIED -> "denied"
        Fault.CERTIFICATE -> "certificate"
        Fault.REJECTED -> "rejected"
        Fault.SERVICE -> "service_unavailable"
        else -> "link_failure"
    }
}

@Composable
fun NetworkDiagnosticsSheet(
    s: Session,
    onTransportUpdated: () -> Unit = {},
    close: () -> Unit,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var network by remember { mutableStateOf(DeviceNetworkSnapshot()) }
    var transport by remember(s.device.id) { mutableStateOf(s.api.lastActiveTransport()) }
    var probedSnapshot by remember(s.device.id) { mutableStateOf<Snapshot?>(null) }
    var probing by remember { mutableStateOf(false) }
    var lastMeasuredMs by remember(s.device.id) { mutableStateOf<Int?>(null) }
    var lastStateSyncMs by remember(s.device.id) { mutableStateOf<Int?>(null) }
    var probeError by remember(s.device.id) { mutableStateOf<String?>(null) }
    var lastProbeKind by remember(s.device.id) { mutableStateOf("idle") }
    var pinExpanded by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }

    LaunchedEffect(s.device.id) {
        val pingMs = runCatching { s.api.ping() }.getOrNull()
        if (pingMs != null) {
            lastMeasuredMs = pingMs
            transport = s.api.lastActiveTransport()
        }
    }

    DisposableEffect(context) {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        network = inspectCurrentNetwork(cm)
        val callback =
            object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(n: Network) {
                    network = inspectCurrentNetwork(cm)
                }

                override fun onLost(n: Network) {
                    network = inspectCurrentNetwork(cm)
                }

                override fun onCapabilitiesChanged(n: Network, caps: NetworkCapabilities) {
                    network = inspectCurrentNetwork(cm)
                }
            }
        val registered =
            cm != null && runCatching { cm.registerDefaultNetworkCallback(callback) }.isSuccess
        onDispose {
            if (registered) {
                runCatching { cm?.unregisterNetworkCallback(callback) }
            }
        }
    }

    val latestDev = latestDeviceFor(s.device)
    val effectiveSnapshot = probedSnapshot ?: s.snapshot
    val lanAddresses = latestDev.host.addresses.filter(Host::lan)
    val hasE2EE = hasDeviceE2EEKey(latestDev)
    val hasRelay = !latestDev.host.relayUrl.isNullOrBlank()
    val effectiveLatencyMs = lastMeasuredMs ?: transport?.rttMs?.takeIf { it > 0 }

    val statusDotColor =
        when {
            effectiveSnapshot.access.changed -> paint.orange
            effectiveSnapshot.connected -> paint.green
            probeError != null -> paint.red
            else -> paint.sub
        }
    val statusHeadline =
        when {
            effectiveSnapshot.access.changed -> "账号已切换".loc
            effectiveSnapshot.connected -> "已连接电脑网关".loc
            probeError != null -> "连接异常".loc
            else -> "等待连接".loc
        }
    val activeTransportLabel =
        when (transport?.kind) {
            ActiveTransport.Kind.LAN -> "局域网 TLS 1.3 直连".loc
            ActiveTransport.Kind.RELAY -> "E2EE 端到端加密中继".loc
            null -> "待探测".loc
        }
    val desktopStatusText =
        when {
            effectiveSnapshot.access.changed -> "账号已切换".loc
            effectiveSnapshot.connected -> "已就绪".loc
            probeError != null -> "未连接".loc
            else -> "未就绪（请确认桌面端 Codex 已打开）".loc
        }
    val desktopStatusColor =
        when {
            effectiveSnapshot.access.changed -> paint.orange
            effectiveSnapshot.connected -> paint.green
            probeError != null -> paint.red
            else -> paint.orange
        }

    fun reconnectAndProbe() {
        if (probing) return
        scope.launch {
            probing = true
            probeError = null
            try {
                s.api.clearRouteCache()
                Gateway.clearAllRouteCaches()
                s.mobile.reconnectNow()
                val pingMs = s.api.ping()
                val startedNs = System.nanoTime()
                val fresh = s.api.state()
                val syncMs = ((System.nanoTime() - startedNs) / 1_000_000L).toInt().coerceAtLeast(1)
                probedSnapshot = fresh
                lastStateSyncMs = syncMs
                lastMeasuredMs = pingMs ?: syncMs
                lastProbeKind = "ok"
                transport = s.api.lastActiveTransport()
                onTransportUpdated()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                lastMeasuredMs = null
                lastStateSyncMs = null
                lastProbeKind = redactedErrorBucket(e)
                probeError = e.notice().loc
                transport = s.api.lastActiveTransport()
                onTransportUpdated()
            } finally {
                probing = false
            }
        }
    }

    fun exportDiagnosticMarkdown() {
        if (exporting) return
        exporting = true
        scope.launch {
            try {
                val report =
                    buildRedactedDiagnosticMarkdown(
                        device = latestDev,
                        snapshot = effectiveSnapshot,
                        transport = transport,
                        measuredRttMs = lastMeasuredMs,
                        lastProbeBucket = lastProbeKind,
                        network = network,
                        stateSyncMs = lastStateSyncMs,
                    )
                val uri =
                    withContext(Dispatchers.IO) {
                        val dir = File(context.cacheDir, "exports").apply { mkdirs() }
                        val target =
                            File(dir, "${UUID.randomUUID()}-Modex-Diagnostics.md")
                        target.writeBytes(report.encodeToByteArray())
                        FileProvider.getUriForFile(
                            context,
                            "${context.packageName}.exports",
                            target,
                            "Modex-Diagnostics.md",
                        )
                    }
                val share =
                    Intent(Intent.ACTION_SEND).apply {
                        type = "text/markdown"
                        clipData = ClipData.newRawUri("Modex-Diagnostics.md", uri)
                        putExtra(Intent.EXTRA_STREAM, uri)
                        putExtra(Intent.EXTRA_SUBJECT, "Modex-Diagnostics.md")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                context.startActivity(Intent.createChooser(share, "导出诊断报告 (.md)".loc))
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                Toast.makeText(context, "无法准备诊断报告".loc, Toast.LENGTH_SHORT).show()
            } finally {
                exporting = false
            }
        }
    }

    Sheet("网络连接与诊断".loc, close) {
        ScrollBody {
            Heading("实时链路状态".loc)
            Panel {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(Modifier.size(9.dp).clip(CircleShape).background(statusDotColor))
                    Label(statusHeadline, 15, bold = true, modifier = Modifier.weight(1f))
                    if (probing) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    }
                }
                DividerLine(16)
                Line(
                    "当前链路".loc,
                    activeTransportLabel,
                    detailTint = if (transport?.isLan == true) paint.green else paint.sub,
                )
                val endpoint = transport?.displayEndpoint.orEmpty()
                if (endpoint.isNotBlank()) {
                    DividerLine(16)
                    Line(
                        "当前节点".loc,
                        end = {
                            Label(
                                endpoint,
                                13,
                                paint.sub,
                                mono = true,
                                lines = 1,
                                modifier = Modifier.widthIn(max = 200.dp),
                            )
                        },
                    )
                }
                DividerLine(16)
                Line(
                    "探活延迟".loc,
                    end = {
                        if (effectiveLatencyMs != null) {
                            val msColor =
                                when {
                                    effectiveLatencyMs < 120 -> paint.green
                                    effectiveLatencyMs < 350 -> paint.orange
                                    else -> paint.red
                                }
                            Label("${effectiveLatencyMs.coerceAtLeast(1)} ms", 13, msColor, mono = true)
                        } else {
                            Label("—", 14, paint.sub)
                        }
                    },
                )
                DividerLine(16)
                Line(
                    "本机网络".loc,
                    network.displayLabel(),
                    detailTint = if (network.connected) paint.sub else paint.red,
                )
                DividerLine(16)
                Line("电脑端状态".loc, desktopStatusText, detailTint = desktopStatusColor)
                DividerLine(16)
                Line("宿主机系统".loc, platformDisplayName(effectiveSnapshot.platform))
                if (effectiveSnapshot.gatewayVersion.isNotBlank()) {
                    DividerLine(16)
                    Line(
                        "网关版本".loc,
                        end = { Label(effectiveSnapshot.gatewayVersion, 13, paint.sub, mono = true) },
                    )
                }
                if (!probeError.isNullOrBlank()) {
                    DividerLine(16)
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Glyph(RI.Warning, paint.orange, 16)
                        Label(probeError.orEmpty(), 12, paint.sub)
                    }
                }
            }

            Solid(
                text = if (probing) "测速重连中…".loc else "重新测速并重连".loc,
                modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                icon = RI.Refresh,
                enabled = !probing,
                color = paint.accent,
                filled = false,
            ) {
                reconnectAndProbe()
            }
            Foot("点击「重新测速并重连」会清空局域网路由缓存，重新探测最优通道并刷新主机状态。".loc)

            Heading("配置路由".loc)
            Panel {
                if (lanAddresses.isEmpty()) {
                    Line("局域网地址".loc, "未配置（仅远程中继）".loc)
                } else {
                    lanAddresses.forEachIndexed { idx, ip ->
                        if (idx > 0) DividerLine(16)
                        val isActiveIp = transport?.isLan == true && transport?.endpoint == ip
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Column(
                                Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Label("局域网直连".loc, 15)
                                    if (isActiveIp) {
                                        RouteActiveBadge("当前生效".loc, paint.accent)
                                    }
                                }
                                Label("$ip:${latestDev.host.port}", 12, paint.sub, mono = true)
                            }
                            Label("TLS 1.3", 11, paint.sub, mono = true)
                        }
                    }
                }
                DividerLine(16)
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Column(
                        Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Label("云端中继".loc, 15)
                            if (transport?.isRelay == true) {
                                RouteActiveBadge("当前生效".loc, paint.teal)
                            }
                        }
                        Label(
                            latestDev.host.relayHost ?: "未配置".loc,
                            12,
                            paint.sub,
                            mono = true,
                            lines = 1,
                        )
                    }
                    if (hasRelay) {
                        Label(
                            if (hasE2EE) "E2EE" else "未配密钥".loc,
                            11,
                            if (hasE2EE) paint.teal else paint.orange,
                            mono = true,
                        )
                    }
                }
            }
            val vpnHint = vpnLanDiagnosticHint(network, lanAddresses.isNotEmpty())
            Foot(
                if (vpnHint != null) {
                    "请求会优先尝试局域网地址；若超时或离开局域网，会自动回退至 E2EE 云端中继。".loc +
                        "\n" +
                        vpnHint
                } else {
                    "请求会优先尝试局域网地址；若超时或离开局域网，会自动回退至 E2EE 云端中继。".loc
                }
            )

            Heading("安全校验".loc)
            Panel {
                val pinValid = latestDev.host.pin.length == 64
                Line(
                    "TLS 证书锁定".loc,
                    if (pinValid) "SHA-256 已锁定".loc else "未锁定".loc,
                    detailTint = if (pinValid) paint.green else paint.orange,
                )
                DividerLine(16)
                Line(
                    "端到端加密 (E2EE)".loc,
                    if (hasE2EE) "P-256 + AES-256-GCM" else "仅局域网模式".loc,
                    detailTint = if (hasE2EE) paint.teal else paint.sub,
                )
                DividerLine(16)
                Column(Modifier.fillMaxWidth()) {
                    Line(
                        "证书指纹摘要".loc,
                        end = {
                            Glyph(if (pinExpanded) RI.ExpandLess else RI.ExpandMore, paint.muted, 18)
                        },
                    ) {
                        pinExpanded = !pinExpanded
                    }
                    if (pinExpanded) {
                        SelectionContainer {
                            Label(
                                latestDev.host.pin,
                                12,
                                paint.sub,
                                mono = true,
                                modifier =
                                    Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp),
                            )
                        }
                    }
                }
            }

            Heading("脱敏诊断报告".loc)
            Panel {
                Row(
                    Modifier.fillMaxWidth()
                        .clickable(enabled = !exporting) { exportDiagnosticMarkdown() }
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Glyph(RI.IosShare, paint.accent, 18)
                    Label(
                        "导出诊断报告 (.md)".loc,
                        15,
                        paint.accent,
                        bold = true,
                        modifier = Modifier.weight(1f),
                    )
                    if (exporting) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    }
                }
            }
            Foot("导出的 Markdown 报告仅包含网络类型、链路模式、延迟、版本与脱敏状态，严格剔除 Token、主机名、局域网 IP、中继域名、证书指纹与任何对话标题。".loc)
        }
    }
}

@Composable
private fun RouteActiveBadge(text: String, color: Color) {
    Box(
        Modifier.clip(CircleShape)
            .background(color.copy(alpha = 0.13f))
            .padding(horizontal = 7.dp, vertical = 2.dp)
    ) {
        Label(text, 10, color, bold = true, lines = 1)
    }
}
