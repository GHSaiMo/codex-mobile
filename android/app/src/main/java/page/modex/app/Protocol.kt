package page.modex.app

import java.io.IOException
import java.net.URI
import java.net.URLDecoder
import java.util.UUID
import kotlinx.serialization.json.*

typealias Obj = JsonObject

typealias Value = JsonElement

val Empty = JsonObject(emptyMap())

fun Value?.obj() = this as? JsonObject ?: Empty

fun Value?.rows() = (this as? JsonArray)?.filterIsInstance<JsonObject>().orEmpty()

fun Obj.str(key: String) = (this[key] as? JsonPrimitive)?.contentOrNull.orEmpty()

fun Obj.int(key: String) = (this[key] as? JsonPrimitive)?.longOrNull

fun Obj.flag(key: String) = (this[key] as? JsonPrimitive)?.booleanOrNull == true

fun Obj.strings(key: String) =
    (this[key] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()

val Obj.id
    get() = str("id")
val Obj.title
    get() = str("title").ifBlank { "未命名会话" }
val Obj.label
    get() = str("name").ifBlank { id }

fun valueOf(item: Any?): JsonElement =
    when (item) {
        null -> JsonNull
        is JsonElement -> item
        is Boolean -> JsonPrimitive(item)
        is Number -> JsonPrimitive(item)
        is String -> JsonPrimitive(item)
        is Iterable<*> -> JsonArray(item.map { valueOf(it) })
        else -> error("Unsupported request value")
    }

fun fields(vararg pairs: Pair<String, Any?>) = buildJsonObject {
    pairs.forEach { (key, v) -> if (v != null) put(key, valueOf(v)) }
}

enum class Fault(val note: String) {
    LINK("请扫描或粘贴 Modex 网关生成的完整配对码。"),
    DUPLICATE("这台主机已配对，请在主机列表中切换。"),
    EXPIRED("配对码已过期或已使用，请在电脑重新生成。"),
    REVOKED("这台设备的授权已撤销，请重新配对。"),
    DENIED("没有此项权限。请在电脑的 Modex 网关核对授权。"),
    CHANGED("电脑端状态已变化，请核对最新内容后再操作。"),
    MODEL("当前模型或选项已不可用，请重新选择。"),
    GIT("网关未找到 Git，请在电脑检查 Git 的安装位置。"),
    CERTIFICATE("无法验证电脑身份。请检查主机地址、时间和证书。"),
    OFFLINE("无法连接网关，请检查局域网或 Tailscale。"),
    SERVICE("电脑上的 Codex 暂不可用，正在等待共享桌面恢复。"),
    UNKNOWN("未确认操作结果，请先在电脑核对，避免重复操作。"),
    PAIR_UNKNOWN("未收到配对回执，请先在电脑核对已配对设备。"),
    STORE("无法安全读写设备授权，请先解锁手机。"),
    INVALID("网关响应不完整，请核对两端版本。"),
    REJECTED("电脑暂时无法完成这项操作，请检查服务和权限。"),
}

class GatewayException(val fault: Fault) : IOException(fault.note)

fun fail(fault: Fault): Nothing = throw GatewayException(fault)

fun Throwable.notice() = (this as? GatewayException)?.fault?.note ?: Fault.REJECTED.note

data class Host(val addresses: List<String>, val port: Int, val pin: String) {
    fun valid() =
        addresses.size in 1..6 &&
            addresses.all(::lan) &&
            port in 1024..65535 &&
            pin.matches(Regex("[0-9a-f]{64}"))

    companion object {
        fun lan(ip: String): Boolean {
            val parts = ip.split('.')
            if (parts.size != 4) return false
            val n =
                parts.map {
                    it.toIntOrNull()?.takeIf { v -> v in 0..255 && v.toString() == it }
                        ?: return false
                }
            return n[0] == 10 || (n[0] == 172 && n[1] in 16..31) || (n[0] == 192 && n[1] == 168)
        }
    }
}

class Invitation(val host: Host, val code: String) {
    companion object {
        fun parse(raw: String): Invitation {
            if (raw.toByteArray().size > 4096) fail(Fault.LINK)
            val line =
                raw.lineSequence()
                    .map { it.trim() }
                    .filter { "codexmobile://" in it }
                    .singleOrNull() ?: fail(Fault.LINK)
            if (
                line.toByteArray().size >= 1200 ||
                    !line.startsWith("codexmobile://pair?") ||
                    line.any { it.isWhitespace() || it == '#' }
            )
                fail(Fault.LINK)
            val pairs =
                try {
                    URI(line).rawQuery.split('&').map {
                        if ('=' !in it) fail(Fault.LINK)
                        URLDecoder.decode(it.substringBefore('='), "UTF-8") to
                            URLDecoder.decode(it.substringAfter('='), "UTF-8")
                    }
                } catch (_: Exception) {
                    fail(Fault.LINK)
                }
            val map = pairs.toMap()
            if (
                map.size != pairs.size ||
                    map.keys != setOf("v", "h", "fp", "p", "k") ||
                    map["v"] != "1"
            )
                fail(Fault.LINK)
            val host =
                Host(
                    map.getValue("h").split(','),
                    map.getValue("p").toIntOrNull() ?: 0,
                    map.getValue("fp"),
                )
            val key = map.getValue("k")
            if (
                !host.valid() ||
                    host.port.toString() != map["p"] ||
                    !key.matches(Regex("[A-Za-z0-9_-]{43}"))
            )
                fail(Fault.LINK)
            return Invitation(host, key)
        }
    }
}

// The grant revision belongs to an authenticated view, never to the credential store.
class Device(
    val id: String,
    val host: Host,
    val token: String,
    val name: String,
    val alias: String = "",
) {
    val label
        get() = alias.ifBlank { name }

    fun rename(text: String) = Device(id, host, token, name, text.trim().take(48))

    fun encode() =
        fields(
            "id" to id,
            "name" to name,
            "alias" to alias,
            "addresses" to host.addresses,
            "port" to host.port,
            "pin" to host.pin,
            "token" to token,
        )

    init {
        if (id.isBlank() || !host.valid() || !token.matches(Regex("[A-Za-z0-9_-]{43}")))
            fail(Fault.INVALID)
    }
}

data class Hosts(val devices: List<Device> = emptyList(), val active: String = "") {
    val current
        get() = devices.firstOrNull { it.id == active }

    init {
        if (
            (devices.isNotEmpty() && current == null) ||
                devices.map { it.id }.distinct().size != devices.size ||
                devices.map { it.host.pin }.distinct().size != devices.size
        )
            fail(Fault.STORE)
    }

    fun add(d: Device): Hosts {
        if (devices.any { it.host.pin == d.host.pin || it.id == d.id }) fail(Fault.DUPLICATE)
        return Hosts(devices + d, d.id)
    }

    fun remove(id: String): Hosts {
        val rest = devices.filterNot { it.id == id }
        return Hosts(rest, if (active == id) rest.firstOrNull()?.id.orEmpty() else active)
    }

    fun encode() = fields("active" to active, "devices" to devices.map { it.encode() }).toString()

    companion object {
        fun decode(text: String): Hosts {
            val root = Json.parseToJsonElement(text).jsonObject
            return Hosts(
                root.getValue("devices").jsonArray.map { v ->
                    val d = v.jsonObject
                    Device(
                        d.id,
                        Host(d.strings("addresses"), d.int("port")?.toInt() ?: 0, d.str("pin")),
                        d.str("token"),
                        d.str("name"),
                        d.str("alias"),
                    )
                },
                root.str("active"),
            )
        }
    }
}

data class Access(
    val scope: String,
    val version: String,
    val permissions: Set<String>,
    val changed: Boolean,
) {
    val full
        get() = !changed && scope == "*" && version.isNotEmpty()

    fun permits(thread: String) =
        !changed && version.isNotEmpty() && (full || (thread.isNotEmpty() && thread == scope))

    fun allows(key: String) =
        !changed && key in permissions && scope.isNotEmpty() && version.isNotEmpty()

    companion object {
        private val flags =
            listOf(
                "workspace",
                "documents",
                "patchApproval",
                "review",
                "changes",
                "goals",
                "files",
                "skillAdmin",
                "mcpDetails",
                "terminalCommands",
                "terminalStop",
                "mcpAdmin",
                "memoryAdmin",
                "schedules",
                "scheduleAdmin",
                "usageHistory",
                "cockpitQuotas",
                "turnSpeed",
                "pluginLifecycle",
                "pluginAdmin",
                "compact",
            )

        fun from(o: Obj): Access {
            val scope = o.str("scope")
            val version = o.str("grantVersion")
            if (scope.isNotEmpty() && version.isBlank()) fail(Fault.INVALID)
            return Access(scope, version, flags.filter(o::flag).toSet(), o.flag("accountChanged"))
        }
    }
}

class Snapshot(val raw: Obj) {
    val access = Access.from(raw)
    val projects = raw["projects"].rows()
    val chats = raw["chats"].rows().distinctBy { it.id }
    val connected = raw.flag("connected") && !access.changed
    val cursor = raw.str("cursor")

    fun projectName(id: String) =
        if (id.isEmpty()) "独立会话" else projects.firstOrNull { it.id == id }?.label ?: "其他项目"

    init {
        if ("connected" !in raw || "chats" !in raw || "projects" !in raw) fail(Fault.INVALID)
    }
}

fun action(kind: String, vararg params: Pair<String, Any?>) =
    fields("kind" to kind, "requestId" to UUID.randomUUID().toString(), *params)

fun checkReceipt(request: Obj, reply: Obj): Obj {
    val tid = request.str("thread")
    val rid = reply.str("thread")
    val turn = reply.str("turn")
    if ("thread" !in reply || "turn" !in reply) fail(Fault.UNKNOWN)
    when (request.str("kind")) {
        "create",
        "standalone" -> if (rid.isBlank() || rid == tid || turn.isBlank()) fail(Fault.UNKNOWN)
        "fork" ->
            if (rid.isBlank() || rid == tid || turn.isBlank() || turn != request.str("turn"))
                fail(Fault.UNKNOWN)
        "steer",
        "interrupt",
        "review" ->
            if (rid != tid || turn.isBlank() || turn != request.str("turn")) fail(Fault.UNKNOWN)
        "start",
        "startQueued" ->
            if (rid != tid || turn.isBlank() || turn == request.str("turn")) fail(Fault.UNKNOWN)
        "enqueue",
        "editQueued",
        "deleteQueued",
        "moveQueuedUp",
        "moveQueuedDown" -> if (rid != tid || turn != request.str("turn")) fail(Fault.UNKNOWN)
        else -> if (tid != rid) fail(Fault.UNKNOWN)
    }
    return reply
}
