package page.modex.app

import android.app.Application
import android.content.SharedPreferences
import android.os.Build
import androidx.compose.runtime.*
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

typealias Prefs = Preferences

class Preferences(private val disk: SharedPreferences) {
    private val keyRevisions = ConcurrentHashMap<String, MutableIntState>()

    private fun revisionState(key: String): MutableIntState =
        keyRevisions.computeIfAbsent(key) { mutableIntStateOf(0) }

    internal fun keyRevision(key: String): Int = revisionState(key).intValue

    fun text(key: String, default: String = ""): String {
        revisionState(key).intValue
        return disk.getString(key, default) ?: default
    }

    fun bool(key: String, default: Boolean = false) = text(key, default.toString()) == "true"

    fun int(key: String, default: Int): Int = text(key, default.toString()).toIntOrNull() ?: default

    fun set(key: String, value: Any) {
        val next = value.toString()
        if (disk.getString(key, null) == next) return
        disk.edit { putString(key, next) }
        val state = revisionState(key)
        state.intValue = state.intValue + 1
    }

    fun list(key: String): List<String> = text(key).split('\u001e').filter { it.isNotBlank() }

    fun save(key: String, values: List<String>) = set(key, values.distinct().joinToString("\u001e"))

    fun toggle(key: String, id: String) {
        val before = list(key)
        save(key, if (id in before) before - id else listOf(id) + before)
    }

    fun clearHost(id: String) {
        val prefix = "$id/"
        val matching = disk.all.keys.filter { it.startsWith(prefix) }
        if (matching.isEmpty()) return
        disk.edit { matching.forEach { remove(it) } }
        matching.forEach { key ->
            keyRevisions[key]?.let { it.intValue = it.intValue + 1 }
        }
    }

    // --- Typed persisted preference holders aligned with Modex iOS `b5fd4bb` ---

    var hostTitle: Boolean
        get() = bool("hostTitle", false)
        set(value) = set("hostTitle", value)

    var fontSizeScale: String
        get() = text("fontSizeScale", "standard")
        set(value) = set("fontSizeScale", FontSizeScale.fromKey(value).key)

    val fontScaleMultiplier: Float
        get() = FontSizeScale.fromKey(fontSizeScale).multiplier

    var paceCursor: Boolean
        get() = bool("paceCursor", true)
        set(value) = set("paceCursor", value)

    var sortOrder: String
        get() = text("sortOrder", "updated")
        set(value) = set("sortOrder", value)

    var floatingNewChat: Boolean
        get() = bool("floatingNewChat", false)
        set(value) = set("floatingNewChat", value)

    var defaultNewTarget: String
        get() = text("defaultNewTarget", "ask")
        set(value) = set("defaultNewTarget", value)

    var lastProjectId: String
        get() = text("lastProjectId", "")
        set(value) = set("lastProjectId", value)

    var quotaWindow: String
        get() = text("quotaWindow", "auto")
        set(value) = set("quotaWindow", value)

    var userBubbleStyle: String
        get() = text("userBubbleStyle", "indigo")
        set(value) = set("userBubbleStyle", UserBubbleStyle.fromKey(value).key)

    var launchpad: Boolean
        get() = bool("launchpad", true)
        set(value) = set("launchpad", value)

    var showContext: Boolean
        get() = bool("showContext", true)
        set(value) = set("showContext", value)

    var confirmBeforeStop: Boolean
        get() = bool("confirmBeforeStop", false)
        set(value) = set("confirmBeforeStop", value)

    var glassAttachmentPopover: Boolean
        get() = bool("glassAttachmentPopover", false)
        set(value) = set("glassAttachmentPopover", value)

    var floatingComposer: Boolean
        get() = bool("floatingComposer", true)
        set(value) = set("floatingComposer", value)

    var autofocus: Boolean
        get() = bool("autofocus", true)
        set(value) = set("autofocus", value)

    var slash: Boolean
        get() = bool("slash", true)
        set(value) = set("slash", value)

    var voiceEnabled: Boolean
        get() = bool("voiceEnabled", false)
        set(value) = set("voiceEnabled", value)

    var wechatHoldToTalk: Boolean
        get() = bool("wechatHoldToTalk", false)
        set(value) = set("wechatHoldToTalk", value)

    var autoSendOnRelease: Boolean
        get() = bool("autoSendOnRelease", false)
        set(value) = set("autoSendOnRelease", value)

    var codexRealtimeEnabled: Boolean
        get() = bool("codexRealtimeEnabled", false)
        set(value) = set("codexRealtimeEnabled", value)

    var voiceTrailingPunctuation: Boolean
        get() = bool("voiceTrailingPunctuation", false)
        set(value) = set("voiceTrailingPunctuation", value)

    var cacheRetentionDays: Int
        get() = int("cacheRetentionDays", ModexCache.DEFAULT_RETENTION_DAYS).coerceIn(1, 365)
        set(value) {
            val clamped = value.coerceIn(1, 365)
            set("cacheRetentionDays", clamped)
            ModexCache.updatePolicy(retentionDays = clamped)
        }

    var cacheMediaLimitMB: Int
        get() = int("cacheMediaLimitMB", ModexCache.DEFAULT_MEDIA_LIMIT_MB).coerceIn(32, 4096)
        set(value) {
            val clamped = value.coerceIn(32, 4096)
            set("cacheMediaLimitMB", clamped)
            ModexCache.updatePolicy(mediaLimitMB = clamped)
        }

    var appLanguage: String
        get() = text("appLanguage", "system")
        set(value) {
            val normalized = L10n.AppLang.fromPref(value).prefCode
            set("appLanguage", normalized)
            L10n.setLanguagePreference(normalized)
        }

    var usageExportTheme: String
        get() = text("usageExportTheme", "midnight")
        set(value) = set("usageExportTheme", value)
}

data class Choice(val model: String, val effort: String = "") {
    val key
        get() = model + "\u001f" + effort

    val label
        get() =
            model.replaceFirst(Regex("^gpt-"), "GPT-") +
                if (effort.isBlank()) "" else " · " + effortName(effort)
}

fun effortName(value: String) =
    when (value.lowercase()) {
        "" -> "默认".loc
        "xhigh" -> "XHigh"
        "persistent" -> "Persistent"
        else -> value.replaceFirstChar { it.uppercase() }
    }

fun Obj.variants(): List<Choice> {
    val order = listOf("none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent")
    return order
        .filter { it in strings("options") }
        .ifEmpty { listOf(str("preferred").takeIf { it in order }.orEmpty()) }
        .map { Choice(id, it) }
}

fun Obj.preferred() = variants().firstOrNull { it.effort == str("preferred") } ?: variants().first()

data class SnapshotUpdate(
    val deviceId: String,
    val deviceName: String,
    val snapshot: Snapshot,
    val activeThreadId: String?,
)

internal fun shouldAllowExternalDemoIntent(
    isDebugBuild: Boolean,
    hasPairedHosts: Boolean,
): Boolean = isDebugBuild || !hasPairedHosts

internal suspend fun <T> commitLockedHostChange(
    lock: Mutex,
    readCurrent: () -> Hosts,
    writeCurrent: (Hosts) -> Unit,
    replaceInVault: suspend (before: Hosts, after: Hosts) -> Unit,
    prepare: suspend (Hosts) -> T,
    commit: (latest: Hosts, prepared: T) -> Hosts,
): Pair<T, Boolean> {
    val snapshot = lock.withLock { readCurrent() }
    val prepared = prepare(snapshot)
    val activeChanged =
        lock.withLock {
            val latest = readCurrent()
            val after = commit(latest, prepared)
            replaceInVault(latest, after)
            writeCurrent(after)
            latest.active != after.active
        }
    return prepared to activeChanged
}

class Mobile(app: Application) : AndroidViewModel(app) {
    private val vault = Vault(app)
    val prefs = Preferences(app.getSharedPreferences("interface", 0))
    var hosts by mutableStateOf(Hosts())
        private set

    var ready by mutableStateOf(false)
        private set

    var foreground by mutableStateOf(false)
    var loading by mutableStateOf(false)
        private set

    var pairing by mutableStateOf(false)
        private set

    var issue by mutableStateOf<String?>(null)
    var issueFault by mutableStateOf<Fault?>(null)
        private set
    var alert by mutableStateOf<String?>(null)
    var switchBannerText by mutableStateOf<String?>(null)
    var session by mutableStateOf<Session?>(null)
        private set

    var revoked by mutableStateOf(false)
        private set

    var isDemoMode by mutableStateOf(false)
        private set

    private var demoDevice: Device? = null
    private var pendingDemoLaunch: Boolean = false
    private var pendingExternalDemoLaunch: Boolean = false
    private var pendingExternalDemoAllowWhenPaired: Boolean = false

    private val _snapshotUpdates = MutableSharedFlow<SnapshotUpdate>(extraBufferCapacity = 16)
    val snapshotUpdates: SharedFlow<SnapshotUpdate> = _snapshotUpdates.asSharedFlow()

    private var api: Gateway? = null
    private var polling: Job? = null
    private var bannerJob: Job? = null
    private var pendingOpenThread: Pair<String?, String>? = null
    private val pollDebouncer = OfflinePollDebouncer()
    private val lock = Mutex()
    val active: Device?
        get() = if (isDemoMode) demoDevice else hosts.current

    /**
     * Enters ephemeral in-memory Offline Demo Mode without writing to `Vault` or altering any
     * real paired host profiles.
     */
    fun enterDemoMode() {
        if (pairing) return
        if (!ready) {
            pendingDemoLaunch = true
            return
        }
        pendingDemoLaunch = false
        pendingExternalDemoLaunch = false
        pendingExternalDemoAllowWhenPaired = false
        DemoGateway.reset()
        demoDevice = DemoGateway.createDemoDevice()
        isDemoMode = true
        reset()
        // Immediately load initial demo snapshot even before onStart/foreground settles
        refreshNow()
    }

    /**
     * Handles external `EXTRA_DEMO_MODE` launch intents: permitted in debug builds or when no
     * real paired host profiles exist; ignored when paired in release builds.
     */
    fun enterDemoModeFromIntent(allowWhenPaired: Boolean = BuildConfig.DEBUG) {
        if (pairing) return
        if (!ready) {
            pendingExternalDemoLaunch = true
            pendingExternalDemoAllowWhenPaired = allowWhenPaired
            return
        }
        if (
            !shouldAllowExternalDemoIntent(
                isDebugBuild = allowWhenPaired,
                hasPairedHosts = hosts.devices.isNotEmpty(),
            )
        ) {
            return
        }
        enterDemoMode()
    }

    /**
     * Exits Offline Demo Mode, clears ephemeral demo caches/state, and restores real paired hosts
     * (or returns cleanly to Onboarding if no real host is paired).
     */
    fun exitDemoMode() {
        if (!isDemoMode) return
        pendingDemoLaunch = false
        pendingExternalDemoLaunch = false
        pendingExternalDemoAllowWhenPaired = false
        polling?.cancel()
        pollDebouncer.reset()
        session?.close()
        session = null
        api = null
        issue = null
        issueFault = null
        revoked = false
        isDemoMode = false
        demoDevice = null
        DemoGateway.reset()
        ModexCache.clearDevice(DemoGateway.DEMO_DEVICE_ID)
        ModexDraftStore.clearDevice(getApplication(), DemoGateway.DEMO_DEVICE_ID)
        HostSummaryCache.clear()
        if (hosts.current != null) {
            reset()
        }
    }

    internal var pendingCopy: PendingCopy? = null

    fun showSwitchBanner(text: String, durationMs: Long = 1800L) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        switchBannerText = clean
        bannerJob?.cancel()
        bannerJob =
            viewModelScope.launch {
                delay(durationMs)
                if (switchBannerText == clean) switchBannerText = null
            }
    }

    fun openThreadFromNotification(threadId: String, deviceId: String? = null) {
        val cleanThread = threadId.trim()
        val cleanDevice = deviceId?.trim()?.takeIf { it.isNotEmpty() }
        if (cleanThread.isEmpty() || pairing) return
        if (!ready) {
            pendingOpenThread = cleanDevice to cleanThread
            return
        }
        if (cleanDevice != null && active?.id != cleanDevice) {
            if (hosts.devices.none { it.id == cleanDevice }) return
            pendingOpenThread = cleanDevice to cleanThread
            select(cleanDevice)
            return
        }
        val currentSession = session
        val currentDevice = active
        if (currentSession != null && currentDevice != null) {
            val matched = currentSession.snapshot.chats.firstOrNull { it.id == cleanThread }
            if (matched != null && currentSession.access.permits(matched.id)) {
                pendingOpenThread = null
                if (currentSession.room?.id != matched.id) {
                    currentSession.open(matched)
                }
                return
            }
        }
        pendingOpenThread = (cleanDevice ?: currentDevice?.id) to cleanThread
        refreshNow()
    }

    internal fun completeCopy(uri: android.net.Uri?) {
        val pending = pendingCopy
        pendingCopy = null
        if (uri == null) return
        if (pending == null || !pending.session.active) {
            alert = "原会话状态已变化，文件未写入。请重新检查后再保存。".loc
            return
        }
        viewModelScope.launch {
            val app = getApplication<Application>()
            try {
                withContext(Dispatchers.IO) {
                    requireNotNull(app.contentResolver.openOutputStream(uri, "wt")).use {
                        it.write(pending.bytes)
                    }
                }
                android.widget.Toast.makeText(app, "已保存".loc, android.widget.Toast.LENGTH_SHORT).show()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                alert = "文件未能写入，请检查所选位置和剩余空间。".loc
            }
        }
    }

    private val relayPersistHandler: (String, ModexE2EE.RuntimeRelayState) -> Unit =
        { deviceId, state ->
            viewModelScope.launch { persistRelayState(deviceId, state) }
        }

    init {
        L10n.setLanguagePreference(prefs.appLanguage)
        ModexCache.updatePolicy(
            retentionDays = prefs.cacheRetentionDays,
            mediaLimitMB = prefs.cacheMediaLimitMB,
        )
        ModexE2EE.setPersistHandler(relayPersistHandler)
        unlock()
    }

    override fun onCleared() {
        ModexE2EE.clearPersistHandlerIfMatches(relayPersistHandler)
        ModexNotificationManager.detach(this)
        polling?.cancel()
        bannerJob?.cancel()
        session?.close()
        session = null
        super.onCleared()
    }

    private suspend fun persistRelayState(deviceId: String, state: ModexE2EE.RuntimeRelayState) {
        if (!ready || DemoGateway.isDemoDevice(deviceId)) return
        lock.withLock {
            val before = hosts
            var changed = false
            val updated =
                before.devices.map { d ->
                    if (d.id == deviceId && d.host.pin == state.pin) {
                        val next = d.withRelayState(state)
                        if (next.encode() != d.encode()) changed = true
                        next
                    } else d
                }
            if (!changed) return
            val after = before.copy(devices = updated)
            try {
                withContext(Dispatchers.IO) { vault.replace(before, after) }
                hosts = after
            } catch (_: Exception) {
            }
        }
    }

    fun unlock() {
        if (ready || loading) return
        viewModelScope.launch {
            loading = true
            try {
                var loaded = withContext(Dispatchers.IO) { vault.read() }
                val targetDeviceId = pendingOpenThread?.first
                if (
                    targetDeviceId != null &&
                        loaded.active != targetDeviceId &&
                        loaded.devices.any { it.id == targetDeviceId }
                ) {
                    val switched = loaded.copy(active = targetDeviceId)
                    runCatching { withContext(Dispatchers.IO) { vault.replace(loaded, switched) } }
                    loaded = switched
                }
                hosts = loaded
                ready = true
                val allowExternalDemo =
                    pendingExternalDemoLaunch &&
                        shouldAllowExternalDemoIntent(
                            isDebugBuild = pendingExternalDemoAllowWhenPaired,
                            hasPairedHosts = loaded.devices.isNotEmpty(),
                        )
                val launchDemo = pendingDemoLaunch || allowExternalDemo
                pendingDemoLaunch = false
                pendingExternalDemoLaunch = false
                pendingExternalDemoAllowWhenPaired = false
                if (launchDemo) {
                    DemoGateway.reset()
                    demoDevice = DemoGateway.createDemoDevice()
                    isDemoMode = true
                }
                reset()
                if (isDemoMode) refreshNow()
            } catch (e: Exception) {
                issueFault = (e as? GatewayException)?.fault
                issue = e.notice().loc
            } finally {
                loading = false
            }
        }
    }

    private fun reset() {
        polling?.cancel()
        pollDebouncer.reset()
        session?.close()
        session = null
        issue = null
        issueFault = null
        revoked = false
        api = active?.let(::Gateway)
        poll()
    }

    fun visible(now: Boolean) {
        foreground = now
        if (now) {
            api?.clearRouteCache()
            pollDebouncer.reset()
            poll()
        } else {
            polling?.cancel()
        }
    }

    private fun poll() {
        polling?.cancel()
        if (!foreground || !ready || active == null || revoked) return
        polling =
            viewModelScope.launch {
                while (isActive && !revoked) {
                    refresh()
                    delay(pollDebouncer.nextPollDelayMs(hasIssue = issue != null))
                }
            }
    }

    fun refreshNow(userInitiated: Boolean = false) {
        viewModelScope.launch { refresh(manual = true, userInitiated = userInitiated) }
    }

    fun reconnectNow() {
        pollDebouncer.reset()
        api?.clearRouteCache()
        Gateway.clearAllRouteCaches()
        refreshNow(userInitiated = true)
    }

    suspend fun refresh(manual: Boolean = false, userInitiated: Boolean = false) =
        lock.withLock {
            val link = api ?: return@withLock
            val activeDevice = active ?: return@withLock
            if (revoked) return@withLock
            loading = true
            try {
                val rawNext = link.state()
                currentCoroutineContext().ensureActive()
                if (link !== api) return@withLock
                pollDebouncer.recordSuccess()
                AttachmentRules.setConfiguredMaxUploadMB(rawNext.maxUploadMB)
                val isOfficialRelay =
                    activeDevice.host.relayUrl?.let { RelayPoolResolver.isOfficialRelayHost(it) } == true
                AttachmentRules.setConfiguredRelayMaxUploadMB(
                    rawNext.relayMaxUploadMB,
                    officialHost = isOfficialRelay,
                )
                val previous = session
                issue =
                    when {
                        rawNext.access.changed -> "电脑上的账号已变更，请下拉刷新或更新电脑端网关。".loc
                        !rawNext.connected -> "网关在线，正在等待电脑端 Codex。".loc
                        else -> null
                    }
                issueFault =
                    when {
                        rawNext.access.changed -> Fault.CHANGED
                        !rawNext.connected -> Fault.SERVICE
                        else -> null
                    }
                val canReuseInPlace =
                    previous != null &&
                        (previous.access == rawNext.access ||
                            previous.canAdoptGrantInPlace(rawNext.access))
                val current =
                    if (canReuseInPlace) {
                        val reconciled = previous!!.reconcileSnapshot(rawNext)
                        previous.adoptSnapshotInPlace(reconciled)
                        previous
                    } else {
                        previous?.close()
                        Session(this@Mobile, viewModelScope, link, rawNext).also { session = it }
                    }
                val fresh = !canReuseInPlace
                if (rawNext.connected && current.access.full) {
                    current.updateLibrary(fresh || manual)
                }
                _snapshotUpdates.tryEmit(
                    SnapshotUpdate(
                        deviceId = activeDevice.id,
                        deviceName = activeDevice.label,
                        snapshot = current.snapshot,
                        activeThreadId = current.room?.id?.takeIf { it.isNotBlank() },
                    )
                )
                val pending = pendingOpenThread
                if (
                    pending != null &&
                        (pending.first == null || pending.first == activeDevice.id) &&
                        current.access.permits(pending.second)
                ) {
                    val matched = current.snapshot.chats.firstOrNull { it.id == pending.second }
                    if (matched != null) {
                        pendingOpenThread = null
                        if (current.room?.id != matched.id) {
                            current.open(matched)
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (link === api) {
                    val fault = (e as? GatewayException)?.fault
                    if (fault in setOf(Fault.DENIED, Fault.REVOKED)) {
                        pollDebouncer.reset()
                        session?.close()
                        session = null
                        revoked = fault == Fault.REVOKED
                        if (fault == Fault.REVOKED) {
                            ModexDraftStore.clearDevice(getApplication(), activeDevice.id)
                        }
                        issueFault = fault
                        issue = e.notice().loc
                    } else {
                        val shouldSurface =
                            pollDebouncer.recordFailure(
                                isTransientOffline = fault == Fault.OFFLINE,
                                hasActiveSession = session != null,
                                currentlyShowingIssue = issue != null,
                                manual = userInitiated,
                            )
                        if (shouldSurface) {
                            issueFault = fault
                            issue = e.notice().loc
                        }
                    }
                }
            } finally {
                loading = false
            }
        }

    fun invalidate(s: Session, fault: Fault) {
        if (s !== session) return
        pollDebouncer.reset()
        session?.close()
        session = null
        issueFault = fault
        issue = fault.note.loc
        if (fault == Fault.REVOKED) {
            revoked = true
            ModexDraftStore.clearDevice(getApplication(), s.device.id)
        } else {
            refreshNow()
        }
    }

    private fun change(operation: (Hosts) -> Hosts, done: () -> Unit) =
        change(prepare = { Unit }, commit = { latest, _ -> operation(latest) }, done = { done() })

    private fun <T> change(
        prepare: suspend (Hosts) -> T,
        commit: (latest: Hosts, prepared: T) -> Hosts,
        done: (T) -> Unit,
    ) {
        if (!ready || pairing || session?.busy == true) return
        pairing = true
        viewModelScope.launch {
            try {
                val (prepared, activeChanged) =
                    commitLockedHostChange(
                        lock = lock,
                        readCurrent = { hosts },
                        writeCurrent = { hosts = it },
                        replaceInVault = { before, after ->
                            withContext(Dispatchers.IO) { vault.replace(before, after) }
                        },
                        prepare = prepare,
                        commit = commit,
                    )
                val exitedDemo = isDemoMode
                if (exitedDemo) {
                    isDemoMode = false
                    demoDevice = null
                    DemoGateway.reset()
                    ModexCache.clearDevice(DemoGateway.DEMO_DEVICE_ID)
                    ModexDraftStore.clearDevice(getApplication(), DemoGateway.DEMO_DEVICE_ID)
                }
                if (exitedDemo || activeChanged) reset()
                done(prepared)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                alert = e.notice().loc
            } finally {
                pairing = false
            }
        }
    }

    private sealed class PairOutcome {
        data class Added(val device: Device) : PairOutcome()
        data class Refreshed(
            val deviceId: String,
            val invite: Invitation,
            val verified: Gateway.Companion.LanVerifyResult,
            val newLan: List<String>,
            val previousHost: Host,
        ) : PairOutcome()
    }

    fun pair(text: String, done: () -> Unit) {
        var committedRefreshed: Device? = null
        change(
            prepare = { snapshot ->
                val invite = Invitation.parse(text)
                val existing = snapshot.devices.firstOrNull { it.host.pin == invite.host.pin }
                if (existing != null) {
                    val latestExisting = latestDeviceFor(existing)
                    val newLan = invite.host.addresses.filter(Host::lan).distinct().take(6)
                    if (newLan.isEmpty()) fail(Fault.DUPLICATE)
                    val verified =
                        Gateway.verifyLanAddresses(
                            Host(newLan, invite.host.port, existing.host.pin),
                            existing.token,
                        )
                    PairOutcome.Refreshed(
                        deviceId = latestExisting.id,
                        invite = invite,
                        verified = verified,
                        newLan = newLan,
                        previousHost = latestExisting.host,
                    )
                } else {
                    val name =
                        ("Android · " + Build.MODEL).replace(Regex("[\\p{Cntrl}]"), " ").take(45)
                    PairOutcome.Added(Gateway.pair(invite, name))
                }
            },
            commit = { latest, prepared ->
                when (prepared) {
                    is PairOutcome.Added -> latest.add(prepared.device)
                    is PairOutcome.Refreshed -> {
                        val current =
                            latest.devices.firstOrNull { it.id == prepared.deviceId }
                                ?: fail(Fault.REVOKED)
                        val latestExisting = latestDeviceFor(current)
                        val refreshedAddrs =
                            (listOf(prepared.verified.verifiedIp) +
                                    prepared.verified.syncedAddresses +
                                    prepared.newLan)
                                .filter(Host::lan)
                                .distinct()
                                .take(6)
                        val nextRelay =
                            prepared.verified.relayUrl
                                ?: prepared.invite.host.relayUrl?.takeIf {
                                    it.isNotBlank() && RelayPoolResolver.isValidRelayUrl(it)
                                }
                                ?: latestExisting.host.relayUrl
                        val refreshedHost =
                            latestExisting.host.copy(
                                addresses = refreshedAddrs,
                                port = prepared.invite.host.port,
                                relayUrl = nextRelay,
                                e2eePub = latestExisting.host.e2eePub ?: prepared.invite.host.e2eePub,
                                gatewayId =
                                    latestExisting.host.gatewayId ?: prepared.invite.host.gatewayId,
                            )
                        val refreshed =
                            Device(
                                id = latestExisting.id,
                                host = refreshedHost,
                                token = latestExisting.token,
                                name = latestExisting.name,
                                alias = latestExisting.alias,
                                e2eeKey = latestExisting.e2eeKey,
                            )
                        committedRefreshed = refreshed
                        latest.copy(
                            devices =
                                latest.devices.map { if (it.id == refreshed.id) refreshed else it }
                        )
                    }
                }
            },
            done = { prepared ->
                val updated = committedRefreshed
                if (prepared is PairOutcome.Refreshed && updated != null) {
                    ModexRouteCache.invalidateLan(prepared.previousHost)
                    ModexRouteCache.invalidateLan(updated.host)
                    ModexE2EE.updateState(
                        updated.id,
                        ModexE2EE.RuntimeRelayState(
                            pin = updated.host.pin,
                            relayUrl = updated.host.relayUrl,
                            e2eePub = updated.host.e2eePub,
                            gatewayId = updated.host.gatewayId,
                            e2eeKey = updated.e2eeKey,
                            addresses = updated.host.addresses,
                            port = updated.host.port,
                        ),
                    )
                    api?.clearRouteCache()
                    Gateway.clearAllRouteCaches()
                    showSwitchBanner("已更新主机局域网地址".loc, 2200L)
                    if (updated.id == hosts.active) {
                        refreshNow(userInitiated = true)
                    }
                }
                done()
            },
        )
    }

    fun select(id: String, done: () -> Unit = {}) = change({ it.copy(active = id) }, done)

    fun rename(id: String, text: String) =
        change(
            { h -> h.copy(devices = h.devices.map { if (it.id == id) it.rename(text) else it }) },
            {},
        )

    fun remove(device: Device, remote: Boolean) =
        change(
            prepare = {
                if (remote) {
                    try {
                        Gateway(device).revoke()
                    } catch (e: GatewayException) {
                        if (e.fault != Fault.REVOKED) throw e
                    }
                }
            },
            commit = { latest, _ ->
                ModexE2EE.forgetDevice(device.id)
                ModexE2EE.clearCapabilities(device.host.relayUrl, device.host.expectedGatewayId)
                Gateway.invalidatePin(device.host.pin)
                ModexCache.clearDevice(device.id)
                ModexDraftStore.clearDevice(getApplication(), device.id)
                latest.remove(device.id)
            },
            done = { prefs.clearHost(device.id) },
        )
}

/** All screens showing protected data are keyed by this object, including sheets. */
class Session(
    val mobile: Mobile,
    private val scope: CoroutineScope,
    val api: Gateway,
    initial: Snapshot,
) {
    val device = requireNotNull(mobile.active)
    var access by mutableStateOf(initial.access)
        private set

    val prefs
        get() = mobile.prefs

    val active
        get() = mobile.session === this

    val isDemo: Boolean
        get() = DemoGateway.isDemoDevice(device.id)

    val host
        get() =
            if (isDemo) "MacBook Pro · 离线演示".loc
            else (mobile.active?.label ?: device.label)

    fun key(name: String) = device.id + "/" + name

    var snapshot by mutableStateOf(initial)
    var busy by mutableStateOf(false)
        private set

    var limits by mutableStateOf(Empty)
    var quotaProblem by mutableStateOf<String?>(null)
    var models by mutableStateOf<List<Obj>>(emptyList())
    var modelProblem by mutableStateOf<String?>(null)

    var recentlyReturnedId by mutableStateOf<String?>(null)
        private set

    private var recentlyReturnedJob: Job? = null
    internal var expectedGrantVersion: String? = null
        private set

    private val pendingMarkRead = LinkedHashSet<String>()
    private val recentMarkReadMonoMs = HashMap<String, Long>()
    private val optimisticRenames = HashMap<String, String>()

    // Activity recreation must preserve drafts without writing message bodies
    // to saved instance state, preferences or the Android backup transport.
    internal val drafts = Drafts()
    var room by mutableStateOf<Room?>(null)
        private set

    var chat: Obj?
        get() = room?.row
        set(value) {
            if (
                value != null &&
                    value.id == room?.id &&
                    value.str("project") == room?.row?.str("project") &&
                    value.isArchived == room?.row?.isArchived
            )
                return
            room?.let {
                drafts.save(it.row, it.unsent())
                it.close()
            }
            room = value?.let { next -> Room(this, next).apply { restore(drafts.take(next)) } }
        }

    fun close() {
        recentlyReturnedJob?.cancel()
        recentlyReturnedJob = null
        quotaJob?.cancel()
        quotaJob = null
        modelJob?.cancel()
        modelJob = null
        room?.close()
        room = null
    }

    var revision by mutableIntStateOf(0)
    var modal by mutableStateOf("")
    private var quotaJob: Job? = null
    private var modelJob: Job? = null
    private var lastQuota = 0L
    private var lastModels = 0L
    val choices
        get() = models.flatMap { it.variants() }

    val favorites: List<Choice>
        get() {
            val options = choices
            return (prefs.list(key("favorites")).mapNotNull { saved ->
                    options.find { it.key == saved }
                } +
                    models.sortedByDescending { it.flag("enabled") }.map { it.preferred() } +
                    options)
                .distinct()
                .take(2)
        }

    fun favorite(slot: Int, choice: Choice) {
        val other = favorites.getOrNull(1 - slot)
        val first = if (slot == 0) listOfNotNull(choice, other) else listOfNotNull(other, choice)
        prefs.save(key("favorites"), (first + favorites).distinct().take(2).map { it.key })
    }

    fun notify(text: String) {
        if (active) mobile.alert = text
    }

    fun markRecentlyReturned(threadId: String, durationMs: Long = 2400L) {
        val clean = threadId.trim()
        if (clean.isEmpty()) return
        recentlyReturnedId = clean
        recentlyReturnedJob?.cancel()
        recentlyReturnedJob =
            scope.launch {
                delay(durationMs)
                if (recentlyReturnedId == clean) recentlyReturnedId = null
            }
    }

    fun leaveRoom() {
        if (busy || room?.importing == true) {
            notify("正在处理，请稍后返回。".loc)
            return
        }
        val leavingId = room?.id?.takeIf { it.isNotBlank() && room?.local != true }
        chat = null
        if (leavingId != null) markRecentlyReturned(leavingId)
        if (isDemo) mobile.refreshNow()
    }

    fun open(row: Obj) {
        if (room?.importing == true) return
        if (!active || busy || !access.permits(row.id)) {
            if (!busy) notify(Fault.DENIED.note.loc)
            return
        }
        if (!row.flag("local") && !row.isArchived && row.flag("unread")) {
            markThreadRead(row.id, force = true)
        }
        modal = ""
        chat = row
    }

    fun openArchived(chat: Obj) {
        if (room?.importing == true) return
        if (!active || busy || !access.permits(chat.id)) {
            if (!busy) notify(Fault.DENIED.note.loc)
            return
        }
        val archivedRow = if (chat.isArchived) chat else Obj(chat + fields("isArchived" to true))
        modal = ""
        this.chat = archivedRow
    }

    fun draft(project: String) {
        if (!access.full || !active || busy || room?.importing == true) return
        modal = ""
        chat = fields("id" to "", "project" to project, "title" to "新建会话".loc, "local" to true)
    }

    fun switchDraftProject(projectId: String) {
        val prev = room ?: return
        if (!active || busy || !access.full || !prev.local || prev.importing) return
        if (prev.row.str("project") == projectId) return
        val unsent = prev.unsent()
        val prevModel = prev.selected
        val prevSpeed = prev.speed
        val prevMode = prev.mode
        drafts.forget(prev.row)
        val nextRow =
            fields("id" to "", "project" to projectId, "title" to "新建会话".loc, "local" to true)
        val nextRoom = Room(this, nextRow)
        room = nextRoom
        nextRoom.restore(unsent)
        if (prevModel != null) nextRoom.choose(prevModel)
        nextRoom.speed = prevSpeed
        nextRoom.mode = prevMode
    }

    fun markThreadRead(threadId: String, force: Boolean = false) {
        val clean = threadId.trim()
        if (clean.isEmpty() || !active || !access.full) return
        patchSnapshotChat(clean) { row ->
            if (!row.flag("unread")) row else Obj(row + fields("unread" to false))
        }
        if (clean in pendingMarkRead) return
        val nowMono = System.nanoTime() / 1_000_000L
        val last = recentMarkReadMonoMs[clean]
        if (!force && last != null && nowMono - last < 2_000L) return
        pendingMarkRead.add(clean)
        recentMarkReadMonoMs[clean] = nowMono
        scope.launch {
            try {
                api.write(access.version, action("markRead", "thread" to clean))
                if (active && room == null) mobile.refreshNow()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                recentMarkReadMonoMs.remove(clean)
            } finally {
                pendingMarkRead.remove(clean)
            }
        }
    }

    fun beginOptimisticRename(threadId: String, title: String) {
        val cleanId = threadId.trim()
        val cleanTitle = title.replace("\r", " ").replace("\n", " ").trim()
        if (cleanId.isEmpty() || cleanTitle.isEmpty()) return
        optimisticRenames[cleanId] = cleanTitle
        patchSnapshotChat(cleanId) { row -> Obj(row + fields("title" to cleanTitle)) }
    }

    fun commitOptimisticRename(threadId: String) {
        optimisticRenames.remove(threadId.trim())
        revision++
    }

    fun revertOptimisticRename(threadId: String, originalTitle: String) {
        val cleanId = threadId.trim()
        optimisticRenames.remove(cleanId)
        patchSnapshotChat(cleanId) { row -> Obj(row + fields("title" to originalTitle)) }
    }

    fun optimisticTitleFor(threadId: String): String? = optimisticRenames[threadId]

    fun applyGrantVersion(grantVersion: String) {
        val clean = grantVersion.trim()
        if (clean.isEmpty() || !active) return
        expectedGrantVersion = clean
        access = access.copy(version = clean, changed = false)
        if (room != null) chat = null
        lastQuota = 0L
        lastModels = 0L
        revision++
    }

    internal fun canAdoptGrantInPlace(nextAccess: Access): Boolean {
        val expected = expectedGrantVersion ?: return false
        if (nextAccess.changed) return false
        if (nextAccess.scope != access.scope || nextAccess.permissions != access.permissions) {
            return false
        }
        return nextAccess.version == expected
    }

    internal fun adoptSnapshotInPlace(next: Snapshot) {
        val expected = expectedGrantVersion
        snapshot = next
        if (expected != null && next.access.version == expected) {
            access = next.access
            expectedGrantVersion = null
        } else if (expected == null) {
            access = next.access
        }
    }

    internal fun reconcileSnapshot(rawNext: Snapshot): Snapshot {
        if (pendingMarkRead.isEmpty() && optimisticRenames.isEmpty() && recentMarkReadMonoMs.isEmpty()) {
            return rawNext
        }
        var changed = false
        val patchedChats =
            rawNext.raw["chats"].rows().map { row ->
                val tid = row.id
                var updated = row
                if (tid in pendingMarkRead) {
                    if (updated.flag("unread")) {
                        updated = Obj(updated + fields("unread" to false))
                        changed = true
                    }
                } else if (updated.flag("unread")) {
                    recentMarkReadMonoMs.remove(tid)
                }
                val pendingTitle = optimisticRenames[tid]
                if (pendingTitle != null && updated.str("title") != pendingTitle) {
                    updated = Obj(updated + fields("title" to pendingTitle))
                    changed = true
                }
                updated
            }
        return if (!changed) rawNext
        else Snapshot(Obj(rawNext.raw + fields("chats" to patchedChats)))
    }

    private fun patchSnapshotChat(threadId: String, transform: (Obj) -> Obj) {
        val currentRaw = snapshot.raw
        val rows = currentRaw["chats"].rows()
        var mutated = false
        val nextRows =
            rows.map { row ->
                if (row.id != threadId) row
                else {
                    val updated = transform(row)
                    if (updated != row) mutated = true
                    updated
                }
            }
        if (mutated) {
            snapshot = Snapshot(Obj(currentRaw + fields("chats" to nextRows)))
        }
    }

    private suspend fun <T> guardedCall(block: suspend (String) -> T): T {
        if (!active || access.scope.isBlank()) fail(Fault.DENIED)
        val result =
            try {
                block(access.version)
            } catch (e: GatewayException) {
                if (e.fault == Fault.REVOKED) mobile.invalidate(this, e.fault)
                if (e.fault == Fault.DENIED && active) mobile.refreshNow()
                throw e
            }
        currentCoroutineContext().ensureActive()
        if (!active) fail(Fault.DENIED)
        return result
    }

    suspend fun requestRaw(
        path: String,
        method: String = "GET",
        params: Map<String, String> = emptyMap(),
        body: ByteArray? = null,
        contentType: String = "application/json",
        timeoutSec: Long? = null,
    ): ByteArray = guardedCall { grant ->
        api.requestRaw(grant, path, method, params, body, contentType, timeoutSec)
    }

    suspend fun requestJson(
        path: String,
        method: String = "GET",
        params: Map<String, String> = emptyMap(),
        body: Obj? = null,
        timeoutSec: Long? = null,
    ): Value = guardedCall { grant ->
        api.requestJson(grant, path, method, params, body, timeoutSec)
    }

    suspend fun read(
        path: String,
        params: Map<String, String>,
        timeoutSec: Long? = null,
    ): Value = guardedCall { grant -> api.read(grant, path, params, timeoutSec) }

    suspend fun read(path: String, vararg params: Pair<String, String>): Value =
        read(path, params.toMap(), timeoutSec = null)

    suspend fun library(
        kind: String,
        thread: String = "",
        extra: Map<String, String> = emptyMap(),
        timeoutSec: Long? = null,
    ): Value {
        if (!access.full) fail(Fault.DENIED)
        val params =
            buildMap<String, String> {
                put("kind", kind)
                put("thread", thread)
                putAll(extra)
            }
        return read("library", params, timeoutSec = timeoutSec)
    }

    /**
     * Executes a gateway mutation directly without acquiring the global `Session.busy` lock.
     * Supports custom timeouts (e.g. 45s for Cockpit `switchAccount`) and seamlessly adopts any
     * returned `grantVersion` on account switch without tearing down open sheets.
     */
    suspend fun postDirect(change: Obj, timeoutSec: Long? = null): Obj {
        if (!active || access.scope.isBlank() || !access.permits(change.str("thread"))) {
            fail(Fault.DENIED)
        }
        val result =
            guardedCall { grant -> api.write(grant, change, timeoutSec = timeoutSec) }
        if (change.str("kind") == "switchAccount") {
            result.grantVersion?.let { applyGrantVersion(it) }
        }
        revision++
        return result
    }

    fun updateLibrary(force: Boolean) {
        if (!active || !access.full) return
        val now = android.os.SystemClock.elapsedRealtime()
        if ((force || now - lastQuota > 60_000 || lastQuota == 0L) && quotaJob?.isActive != true) {
            lastQuota = now
            quotaJob =
                scope.launch {
                    try {
                        limits = library("limits").obj()
                        quotaProblem = null
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        quotaProblem = e.notice().loc
                    }
                }
        }
        if (
            (force || now - lastModels > 300_000 || lastModels == 0L) && modelJob?.isActive != true
        ) {
            lastModels = now
            modelJob =
                scope.launch {
                    try {
                        models =
                            library("models")
                                .rows()
                                .filter { it.id.isNotBlank() }
                                .distinctBy { it.id }
                        modelProblem = if (models.isEmpty()) "电脑未报告可用模型".loc else null
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        modelProblem = e.notice().loc
                    }
                }
        }
    }

    fun post(change: Obj, finished: (Obj) -> Unit = {}) {
        if (!active || busy || mobile.pairing || !mobile.foreground) return
        if (access.scope.isBlank() || !access.permits(change.str("thread"))) {
            notify(Fault.DENIED.note.loc)
            return
        }
        busy = true
        scope.launch {
            try {
                val result = api.write(access.version, change)
                if (active) {
                    if (change.str("kind") == "switchAccount") {
                        result.grantVersion?.let { applyGrantVersion(it) }
                    }
                    revision++
                    finished(result)
                    mobile.refreshNow()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (active) {
                    notify(e.notice().loc)
                    if (e is GatewayException && e.fault == Fault.REVOKED)
                        mobile.invalidate(this@Session, e.fault)
                    else {
                        revision++
                        mobile.refreshNow()
                    }
                }
            } finally {
                busy = false
            }
        }
    }
}
