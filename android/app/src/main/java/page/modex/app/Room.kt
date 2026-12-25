package page.modex.app

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.util.Base64
import androidx.compose.runtime.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.core.graphics.scale
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collect

internal fun composeMessage(text: String, quotes: List<String>): String =
    (quotes.map { value -> value.lines().joinToString("\n") { "> $it" } } + text.trim())
        .joinToString("\n\n")

/** The picker configures the next manual start. An in-flight steer still uses the desktop model. */
internal data class MessageModels(val desktop: Choice?, val nextStart: Choice?) {
    val display
        get() = nextStart ?: desktop

    fun input(live: Boolean) = if (live) desktop else display

    fun overrideFor(op: String) = nextStart.takeIf { op == "start" }
}

class Photo(val jpeg: String, val thumbnail: Bitmap) {
    companion object {
        fun load(context: Context, uri: Uri): Photo {
            val bitmap = boundedBitmap(context, uri, 1600)
            for (quality in listOf(85, 65, 45)) {
                val bytes = ByteArrayOutputStream()
                if (
                    bitmap.compress(Bitmap.CompressFormat.JPEG, quality, bytes) &&
                        bytes.size() <= 1536 * 1024
                ) {
                    val scale = 170f / maxOf(bitmap.width, bitmap.height)
                    return Photo(
                        Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP),
                        bitmap.scale(
                            (bitmap.width * scale).toInt().coerceAtLeast(1),
                            (bitmap.height * scale).toInt().coerceAtLeast(1),
                            true,
                        ),
                    )
                }
            }
            fail(Fault.REJECTED)
        }
    }
}

class Room(val s: Session, val row: Obj) {
    val id = row.id
    val local = row.flag("local")
    val current
        get() = s.active && s.room === this

    var timeline by mutableStateOf(Timeline(online = local))
        private set

    var error by mutableStateOf<String?>(null)
    var queue by mutableStateOf(Empty)
    var details by mutableStateOf(Empty)
    var paging by mutableStateOf(false)
    var earlier by mutableStateOf<List<Obj>?>(null)
        private set

    var pinnedTurn by mutableStateOf<String?>(null)
    val total
        get() = (earlier?.size ?: 0) + timeline.turns.size

    val knownTotal
        get() = timeline.cursor.isEmpty() || earlier != null

    fun turnAt(index: Int): String? {
        val more = earlier.orEmpty()
        return if (index < more.size) more.getOrNull(index)?.id
        else timeline.turns.getOrNull(index - more.size)?.id
    }

    var page by mutableStateOf("")
    var compactSent by mutableStateOf<String?>(null)
    var input by mutableStateOf(TextFieldValue())
    var draft: String
        get() = input.text
        set(value) {
            input = TextFieldValue(value, TextRange(value.length))
        }

    var quotes by mutableStateOf<List<String>>(emptyList())
    var expanded by mutableStateOf(false)

    fun quote(text: String) {
        val value = text.trim()
        if (value.isBlank() || !current) return
        if (value in quotes) {
            s.notify("已引用此内容。")
            return
        }
        if (quotes.size >= 6 || composeMessage("", quotes + value).toByteArray().size > 48000) {
            s.notify("最多保留六段引用，内容过长时可先选取片段。")
            return
        }
        quotes = quotes + value
    }

    var photos by mutableStateOf<List<Photo>>(emptyList())

    internal fun unsent() =
        MessageDraft(draft, quotes, photos, skills, checkPermission = permissionDraft != PermissionDraft.Inherit)

    internal fun restore(value: MessageDraft) {
        draft = value.text
        quotes = value.quotes
        photos = value.photos
        skills = value.skills
        permissionDraft =
            if (value.checkPermission) PermissionDraft.Expired else PermissionDraft.Inherit
    }

    var importing by mutableStateOf(false)
    var skills by mutableStateOf<List<Obj>>(emptyList())
    var model by mutableStateOf<Choice?>(null)
        private set

    var mode by mutableStateOf("")
    var speed by mutableStateOf("")
    internal var permissionDraft by mutableStateOf<PermissionDraft>(PermissionDraft.Inherit)
    var follow by mutableStateOf(true)
    var revision by mutableIntStateOf(0)
    var target by mutableStateOf<Document?>(null)
    private val models: MessageModels
        get() {
            val id = timeline.settings.str("model").ifEmpty { row.str("model") }
            val desktop = if (id.isNotBlank()) Choice(id, timeline.settings.str("effort")) else null
            return MessageModels(desktop, model ?: if (local) s.favorites.firstOrNull() else null)
        }

    val selected
        get() = models.display

    val inputModel
        get() = models.input(timeline.live)

    val allowsImages
        get() = s.models.none { it.id == inputModel?.model && it.str("images") == "false" }

    val ready
        get() = current && timeline.online && !s.busy && !importing

    val canSend
        get() = ready && permissionDraft != PermissionDraft.Expired && (draft.isNotBlank() || photos.isNotEmpty())

    val speeds
        get() =
            s.models
                .find { it.id == selected?.model }
                ?.strings("speeds")
                .orEmpty()
                .filter { it in setOf("priority", "ultrafast") }

    val full
        get() = s.access.full

    val effectiveMode
        get() = mode.ifBlank { timeline.settings.str("mode") }

    fun feature(flag: String) = timeline.online && flag in timeline.features

    fun choose(choice: Choice) {
        if (!ready || !full || choice !in s.choices) return
        if (choice.model != selected?.model) speed = ""
        model = choice.takeUnless { !local && it == models.desktop }
    }

    fun resetModel() {
        if (ready) {
            model = null
            speed = ""
        }
    }

    fun cycleModel() {
        val options = s.favorites
        if (options.size < 2) {
            page = "模型"
            return
        }
        choose(if (options.first() == selected) options[1] else options.first())
    }

    fun changeMode() {
        val original = timeline.settings.str("mode")
        if (
            !ready ||
                timeline.live ||
                original !in listOf("default", "plan") ||
                !feature("canSwitchMode")
        )
            return
        val next = if (effectiveMode == "plan") "default" else "plan"
        mode = if (next == original) "" else next
    }

    private fun update(event: Obj) {
        val old = timeline
        timeline = old.receive(event)
        if (
            event.str("kind") == "snapshot" &&
                (timeline.cursor != old.cursor ||
                    timeline.turns.firstOrNull()?.id != old.turns.firstOrNull()?.id)
        )
            earlier = null
        if (
            timeline.current != old.current ||
                timeline.live ||
                old.settings.str("permission") != timeline.settings.str("permission")
        ) permissionDraft = permissionDraft.invalidate()
        if (event.str("kind") in listOf("snapshot", "settings")) {
            if (timeline.settings.str("mode") == mode) mode = ""
            if (
                timeline.settings.str("model") == model?.model &&
                    timeline.settings.str("effort") == model?.effort
            )
                model = null
        }
        if (
            timeline.current != old.current ||
                timeline.live ||
                old.settings.str("model") != timeline.settings.str("model")
        ) {
            speed = ""
        }
    }

    suspend fun watch(): Unit = coroutineScope {
        if (local || !current) return@coroutineScope
        var retry = 0
        var reconcile: Job? = null
        try {
            while (isActive && current) {
                try {
                    s.api.events(id, s.access.version).collect { event ->
                        ensureActive()
                        if (!current) throw CancellationException()
                        update(event)
                        if (timeline.online) {
                            retry = 0
                            error = null
                        }
                        if (
                            event.str("kind") == "turn" &&
                                event["turn"].obj().str("status") != "inProgress"
                        ) {
                            reconcile?.cancel()
                            reconcile = launch {
                                delay(280)
                                try {
                                    val page =
                                        s.read("history", "thread" to id, "cursor" to "").obj()
                                    if (timeline.online && current)
                                        timeline = timeline.reconcile(page)
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (_: Exception) {}
                            }
                        }
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    val fault = (e as? GatewayException)?.fault
                    if (fault == Fault.DENIED || fault == Fault.REVOKED) {
                        timeline = Timeline()
                        draft = ""
                        quotes = emptyList()
                        expanded = false
                        photos = emptyList()
                        skills = emptyList()
                        if (current) {
                            s.notify(fault.note)
                            s.mobile.invalidate(s, fault)
                        }
                        return@coroutineScope
                    }
                    error = if (fault == Fault.CERTIFICATE) fault.note else "连接中断，正在恢复…"
                }
                reconcile?.cancel()
                permissionDraft = permissionDraft.invalidate()
                timeline = timeline.disconnected()
                retry = (retry + 1).coerceAtMost(5)
                delay(1000L * retry)
            }
        } finally {
            permissionDraft = permissionDraft.invalidate()
            reconcile?.cancel()
            timeline = timeline.disconnected()
        }
    }

    // Outline pages are summaries. Fetch full turns only when someone jumps.
    suspend fun indexEarlier() {
        if (!current || !timeline.online || timeline.cursor.isEmpty() || earlier != null) return
        val anchor = timeline.turns.firstOrNull()?.id ?: return
        val token = timeline.cursor
        try {
            val entries =
                collectOutline(token) { cursor ->
                    s.read("outline", "thread" to id, "cursor" to cursor).obj()
                } ?: return
            if (
                current &&
                    timeline.online &&
                    token == timeline.cursor &&
                    anchor == timeline.turns.firstOrNull()?.id
            ) {
                val loaded = timeline.turns.mapTo(HashSet()) { it.id }
                earlier = entries.filterNot { it.id in loaded }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            /* The history button remains usable with older gateways. */
        }
    }

    suspend fun older() {
        val cursor = timeline.cursor
        if (cursor.isEmpty() || paging || !timeline.online) return
        paging = true
        try {
            val page = s.read("history", "thread" to id, "cursor" to cursor).obj()
            if (current && timeline.online) {
                timeline = timeline.older(page, cursor)
                val loaded = timeline.turns.mapTo(HashSet()) { it.id }
                earlier =
                    if (timeline.cursor.isEmpty()) null else earlier?.filterNot { it.id in loaded }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            s.notify(e.notice())
        } finally {
            paging = false
        }
    }

    suspend fun reload(kind: String) {
        if (!current || !timeline.online || local) return
        try {
            val data = s.read(kind, "thread" to id).obj()
            if (current && timeline.online) {
                if (kind == "queue") queue = data else details = data
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            if (kind == "queue") queue = Empty else details = Empty
        }
    }

    fun valid(kind: String, expected: String): Boolean {
        if (!ready) return false
        try {
            timeline.validate(kind, expected)
        } catch (e: GatewayException) {
            s.notify(e.notice())
            return false
        }
        return true
    }

    fun submit(op: String, expected: String) {
        if (!valid(op, expected)) return
        val start = op == "start"
        val kind =
            if (local && start) {
                if (row.str("project").isBlank()) "standalone" else "create"
            } else op
        val stop = op == "interrupt"
        val pending = op == "enqueue"
        if (!stop && !canSend) return
        if (pending && (queue.isEmpty() || photos.isNotEmpty() || draft.isBlank())) {
            s.notify("当前队列只接收文字和技能。")
            return
        }
        if (!stop && photos.isNotEmpty() && !allowsImages) {
            s.notify("当前模型不支持图片，请移除图片或切换模型。")
            return
        }
        val text = if (stop) "" else composeMessage(draft, quotes)
        if (text.toByteArray().size > 64000) {
            s.notify("消息过长，请缩短后再发送。")
            return
        }
        val choice = models.overrideFor(op)
        val modeChange =
            if (start && mode.isNotBlank() && !local) {
                if (!feature("canSwitchMode")) {
                    s.notify(Fault.CHANGED.note)
                    return
                }
                fields("from" to timeline.settings.str("mode"), "to" to mode)
            } else null
        val tier =
            if (start && speed.isNotBlank()) {
                if (
                    selected == null ||
                        !s.access.allows("turnSpeed") ||
                        speed !in (speeds + "default")
                ) {
                    s.notify(Fault.CHANGED.note)
                    return
                }
                fields("tier" to speed, "model" to selected?.model)
            } else null
        val changePermission =
            try {
                permissionDraft.change?.forMessage(kind, s.access)
            } catch (e: GatewayException) {
                s.notify(e.notice())
                return
            }
        val msg = draft
        val selectedPhotos = photos
        val selectedSkills = skills
        val oldQuotes = quotes
        val change =
            action(
                kind,
                "thread" to id,
                "turn" to expected,
                "text" to text,
                "project" to row.str("project").takeIf { local },
                "model" to choice?.model,
                "effort" to choice?.effort,
                "mode" to modeChange,
                "speed" to tier,
                "permission" to changePermission,
                "skills" to
                    selectedSkills.map { it.id }.takeIf { !stop && !local && it.isNotEmpty() },
                "images" to selectedPhotos.map { it.jpeg }.takeIf { !stop && it.isNotEmpty() },
            )
        if (start) {
            speed = ""
            permissionDraft = permissionDraft.invalidate()
        }
        s.post(change) { result ->
            if (!current) return@post
            if (changePermission != null) permissionDraft = PermissionDraft.Inherit
            if (local) {
                restore(MessageDraft())
                s.chat =
                    fields(
                        "id" to result.str("thread"),
                        "title" to text.take(46).ifBlank { "图片" },
                        "project" to row.str("project"),
                        "active" to true,
                        "model" to choice?.model,
                    )
            } else if (!stop) {
                if (draft == msg) draft = ""
                quotes = quotes - oldQuotes.toSet()
                if (draft.isBlank()) expanded = false
                photos = photos - selectedPhotos.toSet()
                skills = skills - selectedSkills.toSet()
                if (start) {
                    mode = ""
                    if (timeline.current == expected && !timeline.live) {
                        update(
                            fields(
                                "kind" to "turn",
                                "turn" to
                                    fields("id" to result.str("turn"), "status" to "inProgress"),
                            )
                        )
                    }
                }
                follow = true
            }
        }
    }

    fun respond(prompt: Obj, decision: String, answers: Obj? = null, patchVersion: String? = null) {
        val turn = prompt.str("turn")
        if (!valid("review", turn) || prompt !in timeline.reviews) return
        if ((prompt.str("kind") == "patch") != (patchVersion != null)) return
        val reply =
            fields(
                "id" to prompt.id,
                "version" to prompt.str("version"),
                "decision" to decision,
                "answers" to answers,
                "patchVersion" to patchVersion,
            )
        s.post(action("review", "thread" to id, "turn" to turn, "reply" to reply)) {
            if (current) update(fields("kind" to "resolved", "reviewID" to prompt.id))
        }
    }
}

data class Document(
    val path: String,
    val turn: String,
    val item: String,
    val source: Obj? = null,
    val line: Int? = null,
)
