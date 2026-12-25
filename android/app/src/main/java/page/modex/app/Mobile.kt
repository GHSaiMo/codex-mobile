package page.modex.app

import android.app.Application
import android.content.SharedPreferences
import android.os.Build
import androidx.compose.runtime.*
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

class Preferences(private val disk: SharedPreferences) {
    private var revision by mutableIntStateOf(0)

    fun text(key: String, default: String = ""): String {
        revision
        return disk.getString(key, default) ?: default
    }

    fun bool(key: String, default: Boolean = false) = text(key, default.toString()) == "true"

    fun set(key: String, value: Any) {
        disk.edit { putString(key, value.toString()) }
        revision++
    }

    fun list(key: String): List<String> = text(key).split('\u001e').filter { it.isNotBlank() }

    fun save(key: String, values: List<String>) = set(key, values.distinct().joinToString("\u001e"))

    fun toggle(key: String, id: String) {
        val before = list(key)
        save(key, if (id in before) before - id else listOf(id) + before)
    }

    fun clearHost(id: String) {
        disk.edit { disk.all.keys.filter { it.startsWith("$id/") }.forEach { remove(it) } }
        revision++
    }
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
        "" -> "默认"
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
    var alert by mutableStateOf<String?>(null)
    var session by mutableStateOf<Session?>(null)
        private set

    var revoked by mutableStateOf(false)
        private set

    private var api: Gateway? = null
    private var polling: Job? = null
    private val lock = Mutex()
    val active
        get() = hosts.current

    internal var pendingCopy: PendingCopy? = null

    internal fun completeCopy(uri: android.net.Uri?) {
        val pending = pendingCopy
        pendingCopy = null
        if (uri == null) return
        if (pending == null || !pending.session.active) {
            alert = "原会话授权已变化，文件未写入。请重新检查后再保存。"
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
                android.widget.Toast.makeText(app, "已保存", android.widget.Toast.LENGTH_SHORT).show()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                alert = "文件未能写入，请检查所选位置和剩余空间。"
            }
        }
    }

    init {
        ModexE2EE.setPersistHandler { deviceId, state ->
            viewModelScope.launch { persistRelayState(deviceId, state) }
        }
        unlock()
    }

    private suspend fun persistRelayState(deviceId: String, state: ModexE2EE.RuntimeRelayState) {
        if (!ready) return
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
                hosts = withContext(Dispatchers.IO) { vault.read() }
                ready = true
                reset()
            } catch (e: Exception) {
                issue = e.notice()
            } finally {
                loading = false
            }
        }
    }

    private fun reset() {
        polling?.cancel()
        session = null
        issue = null
        revoked = false
        api = active?.let(::Gateway)
        poll()
    }

    fun visible(now: Boolean) {
        foreground = now
        if (now) poll() else polling?.cancel()
    }

    private fun poll() {
        polling?.cancel()
        if (!foreground || !ready || active == null || revoked) return
        polling =
            viewModelScope.launch {
                while (isActive && !revoked) {
                    refresh()
                    delay(if (issue != null) 3800L else 10000L)
                }
            }
    }

    fun refreshNow() {
        viewModelScope.launch { refresh(true) }
    }

    suspend fun refresh(manual: Boolean = false) =
        lock.withLock {
            val link = api ?: return@withLock
            if (revoked) return@withLock
            loading = true
            try {
                val next = link.state()
                currentCoroutineContext().ensureActive()
                if (link !== api) return@withLock
                val previous = session
                issue =
                    when {
                        next.access.changed -> "电脑上的账号已变更，请在网关重新授权。"
                        !next.connected -> "网关在线，正在等待电脑端 Codex。"
                        else -> null
                    }
                val fresh = previous == null || previous.access != next.access
                val current =
                    if (!fresh) previous.apply { snapshot = next }
                    else Session(this@Mobile, viewModelScope, link, next).also { session = it }
                if (next.connected && next.access.full) current.updateLibrary(fresh || manual)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (link === api) {
                    if ((e as? GatewayException)?.fault in setOf(Fault.DENIED, Fault.REVOKED)) {
                        session = null
                        revoked = e is GatewayException && e.fault == Fault.REVOKED
                    }
                    issue = e.notice()
                }
            } finally {
                loading = false
            }
        }

    fun invalidate(s: Session, fault: Fault) {
        if (s !== session) return
        session = null
        issue = fault.note
        if (fault == Fault.REVOKED) revoked = true else refreshNow()
    }

    private fun change(operation: suspend (Hosts) -> Hosts, done: () -> Unit) {
        if (!ready || pairing || session?.busy == true) return
        val before = hosts
        pairing = true
        viewModelScope.launch {
            try {
                val after = operation(before)
                withContext(Dispatchers.IO) { vault.replace(before, after) }
                hosts = after
                if (before.active != after.active) reset()
                done()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                alert = e.notice()
            } finally {
                pairing = false
            }
        }
    }

    fun pair(text: String, done: () -> Unit) =
        change(
            { before ->
                val invite = Invitation.parse(text)
                if (before.devices.any { it.host.pin == invite.host.pin }) fail(Fault.DUPLICATE)
                val name = ("Android · " + Build.MODEL).replace(Regex("[\\p{Cntrl}]"), " ").take(45)
                before.add(Gateway.pair(invite, name))
            },
            done,
        )

    fun select(id: String, done: () -> Unit = {}) = change({ it.copy(active = id) }, done)

    fun rename(id: String, text: String) =
        change(
            { h -> h.copy(devices = h.devices.map { if (it.id == id) it.rename(text) else it }) },
            {},
        )

    fun remove(device: Device, remote: Boolean) =
        change(
            { h ->
                if (remote) {
                    try {
                        Gateway(device).revoke()
                    } catch (e: GatewayException) {
                        if (e.fault != Fault.REVOKED) throw e
                    }
                }
                ModexE2EE.forgetDevice(device.id)
                h.remove(device.id)
            },
            { prefs.clearHost(device.id) },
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
    val access = initial.access
    val prefs
        get() = mobile.prefs

    val active
        get() = mobile.session === this

    val host
        get() = mobile.active?.label ?: device.label

    fun key(name: String) = device.id + "/" + name

    var snapshot by mutableStateOf(initial)
    var busy by mutableStateOf(false)
        private set

    var limits by mutableStateOf(Empty)
    var quotaProblem by mutableStateOf<String?>(null)
    var models by mutableStateOf<List<Obj>>(emptyList())
    var modelProblem by mutableStateOf<String?>(null)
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
                    value.str("project") == room?.row?.str("project")
            )
                return
            room?.let { drafts.save(it.row, it.unsent()) }
            room = value?.let { next -> Room(this, next).apply { restore(drafts.take(next)) } }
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

    fun leaveRoom() {
        if (busy || room?.importing == true) {
            notify("正在处理，请稍后返回。")
            return
        }
        chat = null
    }

    fun open(row: Obj) {
        if (room?.importing == true) return
        if (!active || busy || !access.permits(row.id)) {
            if (!busy) notify(Fault.DENIED.note)
            return
        }
        modal = ""
        chat = row
    }

    fun draft(project: String) {
        if (!access.full || !active || busy || room?.importing == true) return
        modal = ""
        chat = fields("id" to "", "project" to project, "title" to "新建会话", "local" to true)
    }

    suspend fun read(path: String, vararg params: Pair<String, String>): Value {
        if (!active || access.scope.isBlank()) fail(Fault.DENIED)
        val result =
            try {
                api.read(access.version, path, params.toMap())
            } catch (e: GatewayException) {
                if (e.fault == Fault.REVOKED) mobile.invalidate(this, e.fault)
                if (e.fault == Fault.DENIED && active) mobile.refreshNow()
                throw e
            }
        currentCoroutineContext().ensureActive()
        if (!active) fail(Fault.DENIED)
        return result
    }

    suspend fun library(kind: String, thread: String = ""): Value {
        if (!access.full) fail(Fault.DENIED)
        return read("library", "kind" to kind, "thread" to thread)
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
                        quotaProblem = e.notice()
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
                        modelProblem = if (models.isEmpty()) "电脑未报告可用模型" else null
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        modelProblem = e.notice()
                    }
                }
        }
    }

    fun post(change: Obj, finished: (Obj) -> Unit = {}) {
        if (!active || busy || mobile.pairing || !mobile.foreground) return
        if (access.scope.isBlank() || !access.permits(change.str("thread"))) {
            notify(Fault.DENIED.note)
            return
        }
        busy = true
        scope.launch {
            try {
                val result = api.write(access.version, change)
                if (active) {
                    revision++
                    finished(result)
                    mobile.refreshNow()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (active) {
                    notify(e.notice())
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
