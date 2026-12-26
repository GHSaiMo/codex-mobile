package page.modex.app

import java.io.File
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.emitAll
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * Stateful 100% in-memory offline gateway backing Modex Android Demo Mode.
 *
 * Guarantees:
 * - ZERO network calls (`Gateway` short-circuits directly to `DemoGateway` when `device.id == DEMO_DEVICE_ID`).
 * - ZERO `Vault` mutations (never touches encrypted host profiles).
 * - Full protocol parity with Modex Android `Snapshot`, `Timeline`, `checkReceipt`, `Quota`, `Archive`,
 *   `Library` (Skills/MCP/Plugins/Schedules/Terminals/Memory/Hooks), `Documents`, `Changes`,
 *   `PushSettings`, `ExternalPushChannels`, and `VoiceSettings`.
 */
object DemoGateway {
    const val DEMO_DEVICE_ID = "modex-demo-host"
    const val DEMO_HOST_NAME = "MacBook Pro · 离线演示"
    const val DEMO_PIN = "d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0d3a0"
    const val DEMO_TOKEN = "ModexOfflineDemoToken0000000000000000000000"
    private const val DEMO_LAN_IP = "10.255.255.1"
    private const val DEMO_PORT = 8443

    /** Streaming pacing delay; adjustable in unit tests for deterministic fast assertions. */
    @Volatile internal var streamDelayMs: Long = 140L

    private val lock = Any()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val seq = AtomicInteger(100)
    private data class DemoStoredAttachment(
        val meta: UploadedAttachment,
        val bytes: ByteArray,
    )

    private val eventBus = ConcurrentHashMap<String, MutableSharedFlow<Obj>>()
    private val activeJobs = ConcurrentHashMap<String, Job>()
    private val demoAttachments = ConcurrentHashMap<String, DemoStoredAttachment>()

    private var seededLang: L10n.AppLang? = null
    private var hasUserMutation: Boolean = false
    private var seed: DemoSeedData? = null
    private var grantCounter: Int = 1
    private var activeAccountIdx: Int = 0
    private var memoryFeature: String = "true"
    private var memoryUse: String = "true"
    private var memoryGenerate: String = "inherit"
    private var memoryVersion: String = "mem-v1"
    private var pushSettings: ModexPushSettings = ModexPushSettings.DEFAULT
    private var voiceBaseUrl: String = "http://127.0.0.1:8000/v1"
    private var voiceModel: String = "FunAudioLLM/SenseVoiceSmall"
    private var voiceLanguage: String = "zh"
    private var voicePrompt: String = "Codex, Modex, E2EE, KaTeX, Mermaid"
    private var voiceTrailingPunctuation: Boolean = false
    private var voiceHasApiKey: Boolean = true
    private var voiceMaskedKey: String = "sk-demo••••••9f2a"
    private var realtimeVoice: String = "alloy"

    fun isDemoDevice(deviceId: String?): Boolean = deviceId == DEMO_DEVICE_ID

    fun createDemoDevice(): Device =
        Device(
            id = DEMO_DEVICE_ID,
            host = Host(addresses = listOf(DEMO_LAN_IP), port = DEMO_PORT, pin = DEMO_PIN),
            token = DEMO_TOKEN,
            name = "MacBook Pro · 离线演示".loc,
        )

    fun demoTransport(): ActiveTransport =
        ActiveTransport(
            kind = ActiveTransport.Kind.LAN,
            endpoint = "local-demo",
            rttMs = 1,
        )

    fun reset() {
        activeJobs.values.forEach { it.cancel() }
        activeJobs.clear()
        eventBus.clear()
        demoAttachments.clear()
        synchronized(lock) {
            seed = null
            seededLang = null
            hasUserMutation = false
            grantCounter = 1
            activeAccountIdx = 0
            memoryFeature = "true"
            memoryUse = "true"
            memoryGenerate = "inherit"
            memoryVersion = "mem-v1"
            pushSettings = ModexPushSettings.DEFAULT
            voiceBaseUrl = "http://127.0.0.1:8000/v1"
            voiceModel = "FunAudioLLM/SenseVoiceSmall"
            voiceLanguage = "zh"
            voicePrompt = "Codex, Modex, E2EE, KaTeX, Mermaid"
            voiceTrailingPunctuation = false
            voiceHasApiKey = true
            voiceMaskedKey = "sk-demo••••••9f2a"
            realtimeVoice = "alloy"
            ensureSeededLocked()
        }
    }

    private fun ensureSeededLocked(): DemoSeedData {
        val lang = L10n.currentLang
        val existing = seed
        if (existing != null && (seededLang == lang || hasUserMutation)) {
            return existing
        }
        val fresh = DemoContent.buildSeed(nowSec())
        seed = fresh
        seededLang = lang
        return fresh
    }

    private fun nowSec(): Long = System.currentTimeMillis() / 1000L

    private fun currentGrantVersionLocked(): String = "demo-grant-v$grantCounter"

    private fun busFor(threadId: String): MutableSharedFlow<Obj> =
        eventBus.computeIfAbsent(threadId) {
            MutableSharedFlow(extraBufferCapacity = 64)
        }

    private fun emitEvent(threadId: String, event: Obj) {
        busFor(threadId).tryEmit(event)
    }

    // --- Snapshot (/v1/state) ---

    fun snapshot(): Snapshot =
        synchronized(lock) {
            val data = ensureSeededLocked()
            val activeChats =
                data.threads.values
                    .filterNot { it.archived }
                    .sortedByDescending { it.updatedSec }
                    .map { it.summaryObj() }
            val archivedCount = data.threads.values.count { it.archived }
            val pendingAttention =
                data.threads.values.count {
                    !it.archived && (it.state == "approval" || it.state == "question")
                }
            val pairs = mutableListOf<Pair<String, Any?>>(
                "connected" to true,
                "host" to "MacBook Pro · 离线演示".loc,
                "platform" to "darwin",
                "gatewayVersion" to "0.3.0-demo",
                "scope" to "*",
                "grantVersion" to currentGrantVersionLocked(),
                "accountChanged" to false,
                "cursor" to "",
                "projectsPartial" to false,
                "archivedCount" to archivedCount,
                "activeTerminals" to data.terminals.size,
                "pendingAttention" to pendingAttention,
                "pushReady" to true,
                "voiceReady" to true,
                "attachments" to true,
                "maxUploadMB" to 200,
                "relayMaxUploadMB" to 64,
                "projects" to
                    data.projects.map { p ->
                        fields("id" to p.id, "name" to p.name, "path" to p.path, "branch" to p.branch)
                    },
                "sections" to
                    data.sections.map { s ->
                        fields("id" to s.id, "name" to s.name, "color" to s.color, "icon" to s.icon)
                    },
                "chats" to activeChats,
            )
            Access.allFlags.forEach { flagKey -> pairs.add(flagKey to true) }
            Snapshot(fields(*pairs.toTypedArray()))
        }

    // --- Event Stream (/v1/events) ---

    fun events(threadId: String): Flow<Obj> = flow {
        val initialEvents =
            synchronized(lock) {
                val data = ensureSeededLocked()
                val thread = data.threads[threadId] ?: fail(Fault.REJECTED)
                buildList {
                    add(buildThreadSnapshotEventLocked(thread))
                    if (thread.usage.isNotEmpty()) {
                        add(thread.usage)
                    }
                    val currentTurnId = thread.turns.lastOrNull()?.id.orEmpty()
                    thread.steps[currentTurnId]?.let { stepList ->
                        add(
                            fields(
                                "kind" to "plan",
                                "turnId" to currentTurnId,
                                "steps" to stepList,
                            )
                        )
                    }
                    thread.reviews.forEach { rev ->
                        add(fields("kind" to "review", "review" to rev))
                    }
                }
            }
        initialEvents.forEach { emit(it) }
        emitAll(busFor(threadId))
    }

    fun realtimeEvents(sessionId: String): Flow<Obj> = flow {
        if (sessionId.isBlank()) fail(Fault.DENIED)
        emit(
            fields(
                "type" to "session.ready",
                "session" to sessionId,
                "voice" to realtimeVoice,
            )
        )
    }

    private fun buildThreadSnapshotEventLocked(thread: DemoThreadState): Obj =
        fields(
            "kind" to "snapshot",
            "title" to thread.title,
            "forkParentId" to thread.forkParentId,
            "settings" to thread.settingsObj(),
            "canCompact" to true,
            "canReadWorkspace" to true,
            "canReadDocuments" to true,
            "canSearchFiles" to true,
            "canReadChanges" to true,
            "canFork" to true,
            "canSwitchMode" to true,
            "isFork" to thread.forkParentId.isNotBlank(),
            "history" to
                fields(
                    "cursor" to "",
                    "turns" to thread.turns.map { it.toObj() },
                    "forkParentId" to thread.forkParentId,
                ),
        )

    // --- GET Read Endpoints (/v1/...) ---

    fun read(path: String, params: Map<String, String>): Value =
        synchronized(lock) {
            val data = ensureSeededLocked()
            when (normalizeGatewayPath(path)) {
                "state" -> snapshot().raw
                "threads" -> handleThreadsQueryLocked(data, params)
                "history" -> handleHistoryQueryLocked(data, params)
                "outline" -> handleOutlineQueryLocked(data, params)
                "queue" -> handleQueueQueryLocked(data, params)
                "details" -> handleDetailsQueryLocked(data, params)
                "changes" -> handleChangesQueryLocked(data, params)
                "files" -> handleFilesQueryLocked(data, params)
                "workspace" -> handleWorkspaceQueryLocked(data, params)
                "library" -> handleLibraryQueryLocked(data, params)
                "image" -> fields("image" to "")
                else -> Empty
            }
        }

    private fun handleThreadsQueryLocked(data: DemoSeedData, params: Map<String, String>): Obj {
        val archived = params["archived"] == "1"
        val query = params["search"].orEmpty().trim()
        val sort = params["sort"].orEmpty()
        val matched =
            data.threads.values
                .filter { it.archived == archived }
                .filter { t ->
                    if (query.isEmpty()) true
                    else {
                        val projName =
                            data.projects.firstOrNull { it.id == t.projectId }?.name.orEmpty()
                        t.title.contains(query, ignoreCase = true) ||
                            projName.contains(query, ignoreCase = true)
                    }
                }
                .let { list ->
                    if (sort == "created_at") list.sortedByDescending { it.createdSec }
                    else list.sortedByDescending { it.updatedSec }
                }
                .map { it.summaryObj() }
        return fields("chats" to matched, "cursor" to "")
    }

    private fun handleHistoryQueryLocked(data: DemoSeedData, params: Map<String, String>): Obj {
        val tid = params["thread"].orEmpty()
        val thread = data.threads[tid] ?: fail(Fault.REJECTED)
        return fields(
            "cursor" to "",
            "turns" to thread.turns.map { it.toObj() },
            "forkParentId" to thread.forkParentId,
        )
    }

    private fun handleOutlineQueryLocked(data: DemoSeedData, params: Map<String, String>): Obj {
        val tid = params["thread"].orEmpty()
        val thread = data.threads[tid] ?: return fields("items" to emptyList<Obj>(), "cursor" to "")
        val items =
            thread.turns.asReversed().map { t ->
                val prompt =
                    t.items.firstOrNull { it.str("role") == "user" }?.str("text").orEmpty()
                val reply =
                    t.items
                        .lastOrNull { it.str("role") in setOf("assistant", "plan") }
                        ?.str("text")
                        .orEmpty()
                fields(
                    "id" to t.id,
                    "prompt" to prompt.take(120),
                    "reply" to reply.take(120),
                    "status" to t.status,
                    "startedAt" to t.startedAt,
                    "plan" to t.items.any { it.str("role") == "plan" },
                )
            }
        return fields("items" to items, "cursor" to "")
    }

    private fun handleQueueQueryLocked(data: DemoSeedData, params: Map<String, String>): Obj {
        val tid = params["thread"].orEmpty()
        val thread = data.threads[tid] ?: return fields("order" to "1", "items" to emptyList<Obj>())
        return fields(
            "order" to thread.queueOrder.toString(),
            "items" to thread.queue.map { it.toObj() },
        )
    }

    private fun handleDetailsQueryLocked(data: DemoSeedData, params: Map<String, String>): Obj {
        val tid = params["thread"].orEmpty()
        val thread = data.threads[tid]
        val tasks = data.terminals.filter { it.threadId == tid }.map { it.toObj() }
        return fields(
            "tasks" to tasks,
            "moreTerminals" to false,
            "goalsEnabled" to true,
            "goalVersion" to (thread?.goalVersion ?: "demo-goal-v1"),
            "goal" to thread?.goal,
        )
    }

    private fun handleChangesQueryLocked(data: DemoSeedData, params: Map<String, String>): Obj {
        val tid = params["thread"].orEmpty()
        val thread = data.threads[tid] ?: return fields("items" to emptyList<Obj>(), "cursor" to "")
        val itemId = params["item"].orEmpty()
        if (itemId.isNotEmpty()) {
            val files = thread.changesByItem[itemId].orEmpty()
            return fields(
                "status" to "completed",
                "omitted" to 0L,
                "version" to "0".repeat(64),
                "files" to files,
            )
        }
        val items =
            thread.changesByItem.flatMap { (chgItem, files) ->
                val turnId =
                    thread.turns
                        .firstOrNull { t -> t.items.any { it.id == chgItem } }
                        ?.id
                        .orEmpty()
                files.map { f ->
                    fields(
                        "id" to f.str("key"),
                        "turn" to turnId,
                        "item" to chgItem,
                        "name" to f.str("name"),
                        "added" to (f.int("added") ?: 0L),
                        "removed" to (f.int("removed") ?: 0L),
                        "truncated" to f.flag("truncated"),
                    )
                }
            }
        return fields("items" to items, "cursor" to "", "partial" to false)
    }

    private fun handleFilesQueryLocked(data: DemoSeedData, params: Map<String, String>): Value {
        val q = params["q"].orEmpty().trim()
        val names =
            data.documents.keys.filter { q.isEmpty() || it.contains(q, ignoreCase = true) }
        return JsonArray(names.map { JsonPrimitive(it) })
    }

    private fun handleWorkspaceQueryLocked(data: DemoSeedData, params: Map<String, String>): Obj {
        val kind = params["kind"].orEmpty()
        val q = params["q"].orEmpty().trim()
        val entry = params["entry"].orEmpty().trim()
        return when (kind) {
            "document" -> {
                val matchedKey =
                    data.documents.keys.firstOrNull {
                        it.equals(q, ignoreCase = true) ||
                            it.substringAfterLast('/').equals(q.substringAfterLast('/'), true)
                    } ?: fail(Fault.REJECTED)
                val content = data.documents.getValue(matchedKey)
                val b64 = Base64.getEncoder().encodeToString(content.toByteArray(Charsets.UTF_8))
                fields("name" to matchedKey.substringAfterLast('/'), "data" to b64)
            }
            "resolve" -> {
                val matched =
                    data.documents.keys.filter {
                        it.equals(q, ignoreCase = true) ||
                            it.substringAfterLast('/').equals(q.substringAfterLast('/'), true)
                    }
                fields(
                    "items" to
                        matched.map { path ->
                            fields("uri" to "demo://$path", "relativePath" to path)
                        }
                )
            }
            "preview" -> {
                val path = entry.removePrefix("demo://")
                val content = data.documents[path] ?: fail(Fault.REJECTED)
                fields("relativePath" to path, "content" to content)
            }
            "code" -> {
                val exactCase = params["case"] == "1"
                val hits = mutableListOf<Obj>()
                data.documents.forEach { (path, content) ->
                    content.lines().forEachIndexed { idx, line ->
                        if (q.isNotEmpty() && line.contains(q, ignoreCase = !exactCase)) {
                            hits.add(
                                fields(
                                    "uri" to "demo://$path",
                                    "relativePath" to path,
                                    "lineNumber" to (idx + 1).toLong(),
                                    "snippet" to line.trim(),
                                )
                            )
                        }
                    }
                }
                fields("items" to hits.take(30), "partial" to false)
            }
            else -> {
                val items =
                    data.documents.keys
                        .filter { q.isEmpty() || it.contains(q, ignoreCase = true) }
                        .map { path -> fields("uri" to "demo://$path", "relativePath" to path) }
                fields("items" to items, "partial" to false)
            }
        }
    }

    private fun handleLibraryQueryLocked(data: DemoSeedData, params: Map<String, String>): Value {
        val now = nowSec()
        return when (params["kind"].orEmpty()) {
            "models" -> JsonArray(DemoContent.buildModels())
            "limits" -> data.accounts[activeAccountIdx].limitsObj(now)
            "sessions" -> {
                val rows =
                    data.accounts.mapIndexed { idx, acc ->
                        fields(
                            "number" to (idx + 1),
                            "label" to acc.email,
                            "workspace" to acc.workspace,
                            "kind" to acc.kind,
                            "current" to (idx == activeAccountIdx),
                            "switchHandle" to acc.switchHandle,
                        )
                    }
                fields("supported" to true, "sessions" to rows)
            }
            "cockpit" -> {
                val cur = data.accounts[activeAccountIdx]
                val backups =
                    data.accounts.mapIndexed { idx, acc ->
                        val base = acc.limitsObj(now)
                        Obj(
                            base +
                                fields(
                                    "number" to (idx + 1),
                                    "label" to acc.email,
                                    "switchHandle" to acc.switchHandle,
                                )
                        )
                    }
                fields(
                    "status" to "available",
                    "currentLabel" to cur.email,
                    "backups" to backups,
                    "refreshAfter" to 0L,
                )
            }
            "usage" -> DemoContent.buildUsageHistory()
            "skills" -> JsonArray(data.skills.map { it.toObj() })
            "mcp" -> JsonArray(data.mcps.map { it.toObj() })
            "plugins" -> JsonArray(data.plugins.filter { it.installed }.map { it.toObj() })
            "market" -> JsonArray(data.plugins.map { it.toObj() })
            "scheduling" -> {
                val threadFilter = params["thread"].orEmpty()
                val items =
                    data.schedules
                        .filter { threadFilter.isEmpty() || it.threadId == threadFilter }
                        .map { sch ->
                            val chat =
                                data.threads[sch.threadId]?.summaryObj()
                                    ?: fields("id" to sch.threadId, "title" to sch.name)
                            fields(
                                "id" to sch.id,
                                "name" to sch.name,
                                "prompt" to sch.prompt,
                                "active" to sch.active,
                                "muted" to sch.muted,
                                "timing" to sch.timing,
                                "version" to sch.version,
                                "chat" to chat,
                            )
                        }
                fields(
                    "read" to true,
                    "available" to true,
                    "create" to true,
                    "partial" to false,
                    "offset" to 28_800L,
                    "items" to items,
                )
            }
            "terminals" -> {
                val threadFilter = params["thread"].orEmpty()
                val grouped =
                    data.terminals
                        .filter { threadFilter.isEmpty() || it.threadId == threadFilter }
                        .groupBy { it.threadId }
                        .map { (tid, tasks) ->
                            val chat =
                                data.threads[tid]?.summaryObj()
                                    ?: fields("id" to tid, "title" to "codex-mobile")
                            fields("chat" to chat, "tasks" to tasks.map { it.toObj() })
                        }
                fields("sections" to grouped, "partial" to false)
            }
            "memory" ->
                JsonArray(
                    listOf(
                        fields(
                            "id" to "memory",
                            "version" to memoryVersion,
                            "memory" to
                                fields(
                                    "ready" to "true",
                                    "count" to 18L,
                                    "effective" to
                                        fields(
                                            "feature" to (memoryFeature != "false").toString(),
                                            "use" to (memoryUse != "false").toString(),
                                            "generate" to (memoryGenerate == "true").toString(),
                                        ),
                                    "user" to
                                        fields(
                                            "feature" to memoryFeature,
                                            "use" to memoryUse,
                                            "generate" to memoryGenerate,
                                        ),
                                ),
                        )
                    )
                )
            "hooks" -> JsonArray(data.hooks.toList())
            else -> Empty
        }
    }

    // --- POST Action Mutations (/v1/action) ---

    fun write(change: Obj): Obj {
        val kind = change.str("kind")
        val tid = change.str("thread")
        val reqTurn = change.str("turn")
        val text = appendDemoAttachments(change.str("text"), change.strings("attachments"))

        return synchronized(lock) {
            val data = ensureSeededLocked()
            hasUserMutation = true
            when (kind) {
                "create",
                "standalone" -> {
                    val newTid = "demo-chat-${seq.incrementAndGet()}"
                    val newTurnId = "turn-${seq.incrementAndGet()}"
                    val projId = if (kind == "create") change.str("project") else ""
                    val model = change.str("model").ifBlank { "gpt-6.3-astra" }
                    val effort = change.str("effort").ifBlank { "high" }
                    val now = nowSec()
                    val title =
                        text.replace("\n", " ").trim().take(46).ifBlank { "新建会话".loc }
                    val branch =
                        data.projects.firstOrNull { it.id == projId }?.branch ?: "main"
                    val userItem =
                        fields(
                            "id" to "u-${seq.incrementAndGet()}",
                            "role" to "user",
                            "text" to text,
                        )
                    val turn =
                        DemoTurnState(
                            id = newTurnId,
                            status = "inProgress",
                            startedAt = now,
                            items = mutableListOf(userItem),
                        )
                    val created =
                        DemoThreadState(
                            id = newTid,
                            title = title,
                            projectId = projId,
                            branch = branch,
                            model = model,
                            effort = effort,
                            createdSec = now,
                            updatedSec = now,
                            active = true,
                            turns = mutableListOf(turn),
                        )
                    data.threads[newTid] = created
                    launchStreamingReply(newTid, newTurnId, text)
                    fields("thread" to newTid, "turn" to newTurnId)
                }

                "start" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val newTurnId = "turn-${seq.incrementAndGet()}"
                    val now = nowSec()
                    change.str("model").takeIf { it.isNotBlank() }?.let { thread.model = it }
                    change.str("effort").takeIf { it.isNotBlank() }?.let { thread.effort = it }
                    change["mode"].obj().str("to").takeIf { it.isNotBlank() }?.let {
                        thread.mode = it
                    }
                    val userItem =
                        fields(
                            "id" to "u-${seq.incrementAndGet()}",
                            "role" to "user",
                            "text" to text,
                        )
                    val turn =
                        DemoTurnState(
                            id = newTurnId,
                            status = "inProgress",
                            startedAt = now,
                            items = mutableListOf(userItem),
                        )
                    thread.turns.add(turn)
                    thread.active = true
                    thread.state = ""
                    thread.updatedSec = now
                    emitEvent(tid, fields("kind" to "turn", "turn" to turn.toObj()))
                    launchStreamingReply(tid, newTurnId, text)
                    fields("thread" to tid, "turn" to newTurnId)
                }

                "steer" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val current =
                        thread.turns.lastOrNull { it.id == reqTurn }
                            ?: thread.turns.lastOrNull()
                            ?: fail(Fault.CHANGED)
                    val steerItem =
                        fields(
                            "id" to "u-${seq.incrementAndGet()}",
                            "role" to "user",
                            "text" to text,
                        )
                    current.items.add(steerItem)
                    thread.updatedSec = nowSec()
                    emitEvent(
                        tid,
                        fields("kind" to "item", "turnId" to current.id, "item" to steerItem),
                    )
                    launchStreamingReply(tid, current.id, text)
                    fields("thread" to tid, "turn" to current.id)
                }

                "interrupt" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    activeJobs.remove(tid)?.cancel()
                    val current =
                        thread.turns.lastOrNull { it.id == reqTurn } ?: thread.turns.lastOrNull()
                    if (current != null && current.status == "inProgress") {
                        current.status = "interrupted"
                        thread.active = false
                        thread.state = ""
                        thread.reviews.clear()
                        emitEvent(tid, fields("kind" to "turn", "turn" to current.toObj()))
                    }
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "review" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val reply = change["reply"].obj()
                    val reviewId = reply.id
                    val decision = reply.str("decision")
                    val removed = thread.reviews.removeAll { it.id == reviewId }
                    if (!removed) fail(Fault.CHANGED)
                    thread.state = ""
                    thread.updatedSec = nowSec()
                    emitEvent(tid, fields("kind" to "resolved", "reviewID" to reviewId))
                    launchApprovalResolution(tid, reqTurn, decision)
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "enqueue" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val item =
                        DemoQueuedItem(
                            id = "q-${seq.incrementAndGet()}",
                            text = text,
                            version = "qv-${seq.incrementAndGet()}",
                        )
                    thread.queue.add(item)
                    thread.queueOrder++
                    emitEvent(tid, fields("kind" to "queue"))
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "editQueued" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val entryId = change.str("entry")
                    val item = thread.queue.firstOrNull { it.id == entryId } ?: fail(Fault.CHANGED)
                    item.text = text
                    item.version = "qv-${seq.incrementAndGet()}"
                    thread.queueOrder++
                    emitEvent(tid, fields("kind" to "queue"))
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "deleteQueued" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val entryId = change.str("entry")
                    thread.queue.removeAll { it.id == entryId }
                    thread.queueOrder++
                    emitEvent(tid, fields("kind" to "queue"))
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "moveQueuedUp",
                "moveQueuedDown" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val entryId = change.str("entry")
                    val idx = thread.queue.indexOfFirst { it.id == entryId }
                    val targetIdx = if (kind == "moveQueuedUp") idx - 1 else idx + 1
                    if (idx >= 0 && targetIdx in thread.queue.indices) {
                        val moved = thread.queue.removeAt(idx)
                        thread.queue.add(targetIdx, moved)
                        thread.queueOrder++
                        emitEvent(tid, fields("kind" to "queue"))
                    }
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "startQueued" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val entryId = change.str("entry")
                    val queued = thread.queue.firstOrNull { it.id == entryId } ?: fail(Fault.CHANGED)
                    thread.queue.remove(queued)
                    thread.queueOrder++
                    emitEvent(tid, fields("kind" to "queue"))
                    val newTurnId = "turn-${seq.incrementAndGet()}"
                    val now = nowSec()
                    val userItem =
                        fields(
                            "id" to "u-${seq.incrementAndGet()}",
                            "role" to "user",
                            "text" to queued.text,
                        )
                    val turn =
                        DemoTurnState(
                            id = newTurnId,
                            status = "inProgress",
                            startedAt = now,
                            items = mutableListOf(userItem),
                        )
                    thread.turns.add(turn)
                    thread.active = true
                    thread.updatedSec = now
                    emitEvent(tid, fields("kind" to "turn", "turn" to turn.toObj()))
                    launchStreamingReply(tid, newTurnId, queued.text)
                    fields("thread" to tid, "turn" to newTurnId)
                }

                "markRead" -> {
                    data.threads[tid]?.unread = false
                    fields("thread" to tid, "turn" to "")
                }

                "markUnread" -> {
                    data.threads[tid]?.unread = true
                    fields("thread" to tid, "turn" to "")
                }

                "pinThread" -> {
                    data.threads[tid]?.let {
                        it.pinned = true
                        it.sectionId = PINNED_SECTION_ID
                        it.sectionPosition = 0
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "unpinThread" -> {
                    data.threads[tid]?.let {
                        it.pinned = false
                        if (it.sectionId == PINNED_SECTION_ID) it.sectionId = null
                        it.sectionPosition = null
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "moveSection" -> {
                    val targetSection = change.str("entry").ifBlank { null }
                    data.threads[tid]?.let {
                        it.sectionId = targetSection
                        it.pinned = targetSection == PINNED_SECTION_ID
                        it.sectionPosition = if (it.pinned) 0 else null
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "createSection" -> {
                    val id = "sec-${seq.incrementAndGet()}"
                    data.sections.add(
                        DemoSectionState(
                            id = id,
                            name = text.ifBlank { "新建分区".loc },
                            color = "blue",
                            icon = "label",
                        )
                    )
                    fields("thread" to "", "turn" to "", "outcome" to id)
                }

                "updateSection" -> {
                    val targetId = change.str("entry")
                    data.sections.firstOrNull { it.id == targetId }?.let { sec ->
                        if (text.isNotBlank()) sec.name = text
                    }
                    fields("thread" to "", "turn" to "")
                }

                "deleteSection" -> {
                    val targetId = change.str("entry")
                    if (targetId != PINNED_SECTION_ID) {
                        data.sections.removeAll { it.id == targetId }
                        data.threads.values.forEach {
                            if (it.sectionId == targetId) it.sectionId = null
                        }
                    }
                    fields("thread" to "", "turn" to "")
                }

                "rename" -> {
                    data.threads[tid]?.let { t ->
                        t.title = text.trim().ifBlank { t.title }
                        t.updatedSec = nowSec()
                        emitEvent(tid, fields("kind" to "changed", "title" to t.title))
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "archive" -> {
                    data.threads[tid]?.let {
                        it.archived = true
                        it.pinned = false
                        it.active = false
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "unarchive" -> {
                    data.threads[tid]?.let {
                        it.archived = false
                        it.updatedSec = nowSec()
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "delete" -> {
                    activeJobs.remove(tid)?.cancel()
                    data.threads.remove(tid)
                    fields("thread" to tid, "turn" to "")
                }

                "revert" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val idx = thread.turns.indexOfFirst { it.id == reqTurn }
                    if (idx >= 0) {
                        val kept = thread.turns.take(idx).toMutableList()
                        thread.turns.clear()
                        thread.turns.addAll(kept)
                        thread.reviews.clear()
                        thread.state = ""
                        thread.active = false
                        thread.updatedSec = nowSec()
                    }
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "fork" -> {
                    val src = data.threads[tid] ?: fail(Fault.REJECTED)
                    val idx = src.turns.indexOfFirst { it.id == reqTurn }
                    val copiedTurns =
                        (if (idx >= 0) src.turns.take(idx + 1) else src.turns)
                            .map { t ->
                                DemoTurnState(
                                    id = t.id,
                                    status = "completed",
                                    startedAt = t.startedAt,
                                    items = t.items.toMutableList(),
                                )
                            }
                            .toMutableList()
                    val newTid = "demo-fork-${seq.incrementAndGet()}"
                    val now = nowSec()
                    data.threads[newTid] =
                        DemoThreadState(
                            id = newTid,
                            title = "分叉自「%s」".loc(src.title),
                            projectId = src.projectId,
                            branch = src.branch,
                            model = src.model,
                            effort = src.effort,
                            createdSec = now,
                            updatedSec = now,
                            forkParentId = src.id,
                            turns = copiedTurns,
                            usage = src.usage,
                        )
                    fields("thread" to newTid, "turn" to reqTurn)
                }

                "compact" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val last = thread.turns.lastOrNull()
                    if (last != null) {
                        val compItem =
                            fields(
                                "id" to "comp-${seq.incrementAndGet()}",
                                "role" to "compaction",
                                "text" to "上下文已压缩".loc,
                            )
                        last.items.add(compItem)
                        thread.usage =
                            fields(
                                "kind" to "usage",
                                "turnId" to last.id,
                                "tokens" to 14_200L,
                                "window" to 200_000L,
                                "total" to (thread.usage.int("total") ?: 80_000L),
                                "input" to 11_400L,
                                "cached" to 9_100L,
                                "output" to 2_800L,
                            )
                        emitEvent(tid, buildThreadSnapshotEventLocked(thread))
                        emitEvent(tid, thread.usage)
                    }
                    fields("thread" to tid, "turn" to reqTurn)
                }

                "renameProject" -> {
                    val projId = change.str("project")
                    data.projects.firstOrNull { it.id == projId }?.let { p ->
                        if (text.isNotBlank()) p.name = text
                    }
                    fields("thread" to "", "turn" to "")
                }

                "deleteProject" -> {
                    val projId = change.str("project")
                    data.projects.removeAll { it.id == projId }
                    fields("thread" to "", "turn" to "")
                }

                "reorderProject" -> fields("thread" to "", "turn" to "")

                "consumeResetCredit" -> {
                    val acc = data.accounts[activeAccountIdx]
                    val outcome =
                        when {
                            acc.resetsCount <= 0 -> "noCredit"
                            acc.primaryUsedPercent == 0 && acc.secondaryUsedPercent == 0 ->
                                "nothingToReset"
                            else -> {
                                acc.resetsCount -= 1
                                acc.primaryUsedPercent = 0
                                acc.secondaryUsedPercent = 0
                                "reset"
                            }
                        }
                    fields("thread" to "", "turn" to "", "outcome" to outcome)
                }

                "switchAccount" -> {
                    val handle = change.str("entry")
                    val targetIdx =
                        data.accounts.indexOfFirst { it.switchHandle == handle }
                            .takeIf { it >= 0 } ?: fail(Fault.REJECTED)
                    activeAccountIdx = targetIdx
                    grantCounter++
                    fields(
                        "thread" to "",
                        "turn" to "",
                        "grantVersion" to currentGrantVersionLocked(),
                    )
                }

                "enableSkill",
                "disableSkill" -> {
                    val entry = change.str("entry")
                    data.skills.firstOrNull { it.id == entry }?.let {
                        it.enabled = kind == "enableSkill"
                        it.version = "v${seq.incrementAndGet()}"
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "enableMCP",
                "disableMCP" -> {
                    val entry = change.str("entry")
                    val enable = kind == "enableMCP"
                    data.mcps.firstOrNull { it.id == entry }?.let {
                        it.configured = enable
                        it.state = if (enable) "connected" else "disabled"
                        it.version = "v${seq.incrementAndGet()}"
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "reloadMCP" -> {
                    data.mcps.forEach {
                        if (it.configured) it.state = "connected"
                    }
                    fields("thread" to "", "turn" to "")
                }

                "enablePlugin",
                "disablePlugin",
                "installPlugin",
                "uninstallPlugin" -> {
                    val entry = change.str("entry")
                    data.plugins.firstOrNull { it.id == entry }?.let {
                        when (kind) {
                            "enablePlugin" -> it.enabled = true
                            "disablePlugin" -> it.enabled = false
                            "installPlugin" -> {
                                it.installed = true
                                it.enabled = true
                            }
                            "uninstallPlugin" -> {
                                it.installed = false
                                it.enabled = false
                            }
                        }
                        it.version = "v${seq.incrementAndGet()}"
                    }
                    fields("thread" to tid, "turn" to "")
                }

                "enableMemory",
                "disableMemory",
                "inheritMemory" -> {
                    val entry = change.str("entry")
                    val nextVal =
                        when (kind) {
                            "enableMemory" -> "true"
                            "disableMemory" -> "false"
                            else -> "inherit"
                        }
                    when (entry) {
                        "feature" -> memoryFeature = nextVal
                        "use" -> memoryUse = nextVal
                        "generate" -> memoryGenerate = nextVal
                    }
                    memoryVersion = "mem-v${seq.incrementAndGet()}"
                    fields("thread" to "", "turn" to "")
                }

                "pauseSchedule",
                "resumeSchedule",
                "muteSchedule",
                "unmuteSchedule",
                "editSchedule" -> {
                    val entry = change.str("entry")
                    val sch = data.schedules.firstOrNull { it.id == entry } ?: fail(Fault.CHANGED)
                    when (kind) {
                        "pauseSchedule" -> sch.active = false
                        "resumeSchedule" -> sch.active = true
                        "muteSchedule" -> sch.muted = true
                        "unmuteSchedule" -> sch.muted = false
                        "editSchedule" -> {
                            val sObj = change["schedule"].obj()
                            sch.name = sObj.str("name").ifBlank { sch.name }
                            sch.prompt = text.ifBlank { sch.prompt }
                            sch.timing =
                                fields(
                                    "frequency" to sObj.str("frequency"),
                                    "hour" to sObj.str("hour"),
                                    "minute" to sObj.str("minute"),
                                    "weekday" to sObj.str("weekday"),
                                    "interval" to sObj.str("interval"),
                                )
                        }
                    }
                    sch.version = nextHex64()
                    fields("thread" to tid, "turn" to "")
                }

                "createSchedule",
                "schedule" -> {
                    val sObj = change["schedule"].obj()
                    data.schedules.add(
                        DemoScheduleState(
                            id = nextHex64(),
                            name = sObj.str("name").ifBlank { "新建定时任务".loc },
                            prompt = text,
                            threadId = tid.ifBlank { DEMO_THREAD_E2EE },
                            active = false,
                            muted = false,
                            timing =
                                fields(
                                    "frequency" to sObj.str("frequency").ifBlank { "weekdays" },
                                    "hour" to sObj.str("hour").ifBlank { "9" },
                                    "minute" to sObj.str("minute").ifBlank { "0" },
                                    "weekday" to sObj.str("weekday").ifBlank { "1" },
                                    "interval" to sObj.str("interval").ifBlank { "1" },
                                ),
                            version = nextHex64(),
                        )
                    )
                    fields("thread" to tid, "turn" to "")
                }

                "stopTerminal" -> {
                    val entry = change.str("entry")
                    data.terminals.removeAll { it.id == entry }
                    fields("thread" to tid, "turn" to "")
                }

                "goal" -> {
                    val thread = data.threads[tid] ?: fail(Fault.REJECTED)
                    val g = change["goal"].obj()
                    when (g.str("operation")) {
                        "save" -> {
                            thread.goal =
                                fields(
                                    "status" to "paused",
                                    "objective" to g.str("objective"),
                                    "tokenBudget" to g.int("budget"),
                                    "tokensUsed" to 0L,
                                    "timeUsedSeconds" to 0L,
                                )
                        }
                        "activate" -> {
                            thread.goal =
                                thread.goal?.let { Obj(it + fields("status" to "active")) }
                        }
                        "pause" -> {
                            thread.goal =
                                thread.goal?.let { Obj(it + fields("status" to "paused")) }
                        }
                        "clear" -> thread.goal = null
                    }
                    thread.goalVersion = "demo-goal-v${seq.incrementAndGet()}"
                    emitEvent(tid, fields("kind" to "goal"))
                    fields("thread" to tid, "turn" to "")
                }

                else -> fields("thread" to tid, "turn" to reqTurn)
            }
        }
    }

    // --- REST JSON & Raw Endpoints (Push, Channels, Voice, Realtime) ---

    fun requestJson(
        path: String,
        method: String,
        @Suppress("UNUSED_PARAMETER") params: Map<String, String>,
        body: Obj?,
    ): Value =
        synchronized(lock) {
            val data = ensureSeededLocked()
            val clean = normalizeGatewayPath(path)
            val upper = method.uppercase()
            when {
                clean == "push/register" ->
                    fields("ok" to true, "delivery_mode" to "local")

                clean == "push/settings" && upper == "GET" -> pushSettings.toObj()

                clean == "push/settings" && upper == "PUT" -> {
                    val patch = body ?: Empty
                    val merged = LinkedHashMap<String, Value>(pushSettings.toObj())
                    patch.forEach { (k, v) -> merged[k] = v }
                    pushSettings = ModexPushSettings.fromObj(Obj(merged))
                    pushSettings.toObj()
                }

                clean == "push/test" -> fields("ok" to true)

                clean == "push/channels" && upper == "GET" ->
                    fields("channels" to data.channels.toList())

                clean == "push/channels" && upper == "POST" -> {
                    val incoming = body ?: Empty
                    val created = buildStoredChannelObj("demo-ch-${seq.incrementAndGet()}", incoming, null)
                    data.channels.add(created)
                    fields("channel" to created)
                }

                clean == "push/channels/test" && upper == "POST" -> fields("ok" to true)

                clean.startsWith("push/channels/") && clean.endsWith("/test") && upper == "POST" ->
                    fields("ok" to true)

                clean.startsWith("push/channels/") && upper == "PUT" -> {
                    val id = clean.removePrefix("push/channels/")
                    val idx = data.channels.indexOfFirst { it.id == id }
                    if (idx < 0) fail(Fault.REJECTED)
                    val updated = buildStoredChannelObj(id, body ?: Empty, data.channels[idx])
                    data.channels[idx] = updated
                    fields("channel" to updated)
                }

                clean.startsWith("push/channels/") && upper == "DELETE" -> {
                    val id = clean.removePrefix("push/channels/")
                    data.channels.removeAll { it.id == id }
                    fields("ok" to true)
                }

                clean == "voice/settings" && upper == "GET" -> buildVoiceSettingsObj(testOk = null)

                clean == "voice/settings" && upper == "PUT" -> {
                    val patch = body ?: Empty
                    patch.str("baseUrl").takeIf { it.isNotBlank() }?.let { voiceBaseUrl = it }
                    patch.str("model").takeIf { it.isNotBlank() }?.let { voiceModel = it }
                    if ("language" in patch) voiceLanguage = patch.str("language")
                    if ("prompt" in patch) voicePrompt = patch.str("prompt")
                    if ("trailingPunctuation" in patch) {
                        val raw = (patch["trailingPunctuation"] as? JsonPrimitive)?.contentOrNull
                        voiceTrailingPunctuation = raw.equals("keep", ignoreCase = true)
                    }
                    if (patch.flag("clearApiKey")) {
                        voiceHasApiKey = false
                        voiceMaskedKey = ""
                    } else {
                        val newKey = patch.str("apiKey").trim()
                        if (newKey.isNotEmpty()) {
                            voiceHasApiKey = true
                            voiceMaskedKey =
                                if (newKey.length > 6) "${newKey.take(3)}••••${newKey.takeLast(4)}"
                                else "••••••"
                        }
                    }
                    val testing = patch.flag("testConnection")
                    buildVoiceSettingsObj(testOk = if (testing) true else null)
                }

                clean == "realtime/voices" && upper == "GET" ->
                    fields(
                        "supported" to true,
                        "voice" to realtimeVoice,
                        "voices" to
                            listOf(
                                fields("id" to "alloy", "name" to "Alloy"),
                                fields("id" to "ash", "name" to "Ash"),
                                fields("id" to "coral", "name" to "Coral"),
                                fields("id" to "sage", "name" to "Sage"),
                                fields("id" to "verse", "name" to "Verse"),
                            ),
                    )

                clean == "realtime/voice" && upper == "PUT" -> {
                    val chosen = body?.str("voice")?.trim().orEmpty()
                    if (chosen.isNotEmpty()) realtimeVoice = chosen
                    fields("voice" to realtimeVoice)
                }

                clean == "realtime/start" ->
                    fields("session" to "demo-rt-${seq.incrementAndGet()}", "voice" to realtimeVoice)

                clean == "realtime/audio" || clean == "realtime/stop" -> fields("ok" to true)

                clean.startsWith("attachments/") && clean.endsWith("/wechat-archive") && upper == "GET" -> {
                    val id = clean.removePrefix("attachments/").removeSuffix("/wechat-archive")
                    val stored = demoAttachments[id] ?: fail(Fault.REJECTED)
                    val isWeChat = AttachmentRules.isWeChatChatArchive(stored.meta.name)
                    fields(
                        "is_wechat_archive" to isWeChat,
                        "title" to
                            if (isWeChat) stored.meta.name.removeSuffix(".zip").removeSuffix(".ZIP")
                            else stored.meta.name,
                        "date_range" to "2026-12-26",
                        "is_multi_day" to false,
                        "file_name" to stored.meta.name,
                        "message_count" to if (isWeChat) 2 else 0,
                        "messages" to
                            if (isWeChat) {
                                listOf(
                                    fields(
                                        "id" to 1,
                                        "sender" to demoText("演示成员 A", "演示成員 A", "Demo User A", "デモユーザー A"),
                                        "sender_initial" to "A",
                                        "color_index" to 0,
                                        "timestamp" to "2026-12-26 10:12:00",
                                        "display_time" to "10:12",
                                        "kind" to "text",
                                        "text" to
                                            demoText(
                                                "这是离线演示模式下的微信聊天记录压缩包预览。",
                                                "這是離線演示模式下的微信聊天記錄壓縮包預覽。",
                                                "Offline demo preview of an exported WeChat chat archive.",
                                                "オフラインデモでの WeChat チャット履歴アーカイブプレビューです。",
                                            ),
                                    ),
                                    fields(
                                        "id" to 2,
                                        "sender" to demoText("演示成员 B", "演示成員 B", "Demo User B", "デモユーザー B"),
                                        "sender_initial" to "B",
                                        "color_index" to 1,
                                        "timestamp" to "2026-12-26 10:14:30",
                                        "display_time" to "10:14",
                                        "kind" to "text",
                                        "text" to
                                            demoText(
                                                "连接真实电脑端网关后，可直接解析真实聊天记录、图片与附件。",
                                                "連線真實電腦端閘道後，可直接解析真實聊天記錄、圖片與附件。",
                                                "Connect to a live host gateway to inspect real WeChat messages and embedded media.",
                                                "実ゲートウェイに接続すると実際のチャット履歴やメディアを閲覧できます。",
                                            ),
                                    ),
                                )
                            } else emptyList<Obj>(),
                        "entries" to
                            listOf(
                                fields(
                                    "path" to stored.meta.name,
                                    "name" to stored.meta.name,
                                    "size" to stored.meta.size,
                                )
                            ),
                    )
                }

                else -> read(clean, params)
            }
        }

    fun uploadAttachment(file: File, displayName: String): UploadedAttachment {
        val bytes = file.readBytes()
        val digest =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val id = digest.take(16)
        val cleanName = ShareInbox.sanitizeSharedFileName(displayName)
        val ext = cleanName.substringAfterLast('.', "").lowercase()
        val path = "~/Modex/Inbox/demo/$id-$cleanName"
        val kind = if (AttachmentRules.isZipName(cleanName)) "archive" else "document"
        val line = "- $path (${ext.ifBlank { kind }}, ${AttachmentRules.formatFileSize(bytes.size.toLong())})"
        val meta =
            UploadedAttachment(
                id = id,
                path = path,
                name = cleanName,
                size = bytes.size.toLong(),
                mime = "application/octet-stream",
                sha256 = digest,
                kind = kind,
                line = line,
                estimatedTokens = AttachmentRules.estimateLocalTokens(cleanName, bytes.size.toLong()),
            )
        demoAttachments[id] = DemoStoredAttachment(meta, bytes)
        return meta
    }

    private fun appendDemoAttachments(text: String, ids: List<String>): String {
        if (ids.isEmpty()) return text
        val lines = ids.mapNotNull { demoAttachments[it]?.meta?.line }
        if (lines.isEmpty()) return text
        val block = AttachmentRules.localizedBlockHeader() + "\n" + lines.joinToString("\n")
        val trimmed = text.trim()
        return if (trimmed.isEmpty()) block else "$trimmed\n\n$block"
    }

    fun requestRaw(
        path: String,
        method: String,
        params: Map<String, String>,
        @Suppress("UNUSED_PARAMETER") body: ByteArray?,
        @Suppress("UNUSED_PARAMETER") contentType: String,
    ): ByteArray {
        val clean = normalizeGatewayPath(path)
        if (clean.startsWith("attachments/") && method.equals("GET", ignoreCase = true)) {
            val rest = clean.removePrefix("attachments/")
            val id = rest.substringBefore('/')
            val stored = demoAttachments[id] ?: fail(Fault.REJECTED)
            return stored.bytes
        }
        if (clean == "audio/dictate") {
            val sample =
                demoText(
                    zh = "离线演示语音识别：请帮我总结当前会话的改动。",
                    zhHant = "離線演示語音辨識：請幫我總結目前會話的改動。",
                    en = "Offline demo dictation: summarize the changes in this thread.",
                    ja = "オフラインデモ音声入力：このスレッドの変更点を要約して。",
                )
            return fields("text" to sample).toString().encodeToByteArray()
        }
        return requestJson(clean, method, params, null).toString().encodeToByteArray()
    }

    // --- Asynchronous Offline Streaming Simulation ---

    private fun launchStreamingReply(threadId: String, turnId: String, prompt: String) {
        activeJobs.remove(threadId)?.cancel()
        val job =
            scope.launch {
                val (reasoningText, replyText) = DemoContent.generateInteractiveReply(prompt)
                val stepDelay = streamDelayMs.coerceAtLeast(1L)
                val reasonId = "rs-${seq.incrementAndGet()}"
                val actId = "act-${seq.incrementAndGet()}"
                val msgId = "msg-${seq.incrementAndGet()}"

                try {
                    // 1. Stream reasoning deltas
                    delay(stepDelay)
                    val reasonChunks = chunkText(reasoningText, 28)
                    for ((idx, chunk) in reasonChunks.withIndex()) {
                        if (!isActive) return@launch
                        val event =
                            if (idx == 0) {
                                fields(
                                    "kind" to "item",
                                    "turnId" to turnId,
                                    "item" to
                                        fields("id" to reasonId, "role" to "reasoning", "text" to chunk),
                                )
                            } else {
                                fields(
                                    "kind" to "delta",
                                    "turnId" to turnId,
                                    "item" to
                                        fields("id" to reasonId, "role" to "reasoning", "text" to chunk),
                                )
                            }
                        appendOrUpdateTurnItem(threadId, turnId, reasonId, "reasoning", chunk, idx > 0)
                        emitEvent(threadId, event)
                        delay(stepDelay / 2)
                    }

                    // 2. Emit brief workspace activity
                    val actStart =
                        fields(
                            "id" to actId,
                            "role" to "activity",
                            "text" to "搜索代码",
                            "toolKind" to "search",
                            "toolDetail" to "codex-mobile (offline demo)",
                            "status" to "inProgress",
                        )
                    replaceTurnItem(threadId, turnId, actStart)
                    emitEvent(
                        threadId,
                        fields("kind" to "item", "turnId" to turnId, "item" to actStart),
                    )
                    delay(stepDelay)

                    val actDone =
                        fields(
                            "id" to actId,
                            "role" to "activity",
                            "text" to "搜索代码",
                            "toolKind" to "search",
                            "toolDetail" to "codex-mobile (offline demo)",
                            "status" to "completed",
                            "toolDurationMs" to 128L,
                        )
                    replaceTurnItem(threadId, turnId, actDone)
                    emitEvent(
                        threadId,
                        fields("kind" to "item", "turnId" to turnId, "item" to actDone),
                    )

                    // 3. Stream assistant Markdown deltas
                    val chunks = chunkText(replyText, 48)
                    for ((idx, chunk) in chunks.withIndex()) {
                        if (!isActive) return@launch
                        appendOrUpdateTurnItem(threadId, turnId, msgId, "assistant", chunk, idx > 0)
                        emitEvent(
                            threadId,
                            fields(
                                "kind" to if (idx == 0) "item" else "delta",
                                "turnId" to turnId,
                                "item" to
                                    fields("id" to msgId, "role" to "assistant", "text" to chunk),
                            ),
                        )
                        delay(stepDelay / 2)
                    }

                    // 4. Mark turn completed & update usage
                    val (completedTurn, usageEvent) =
                        synchronized(lock) {
                            val data = ensureSeededLocked()
                            val thread = data.threads[threadId] ?: return@launch
                            val turn = thread.turns.firstOrNull { it.id == turnId } ?: return@launch
                            turn.status = "completed"
                            thread.active = false
                            thread.state = ""
                            thread.updatedSec = nowSec()
                            val prevTotal = thread.usage.int("total") ?: 42_000L
                            val prevTokens = thread.usage.int("tokens") ?: 18_000L
                            val nextUsage =
                                fields(
                                    "kind" to "usage",
                                    "turnId" to turnId,
                                    "tokens" to (prevTokens + 1_850L),
                                    "window" to 200_000L,
                                    "total" to (prevTotal + 1_850L),
                                    "input" to 14_200L,
                                    "cached" to 11_600L,
                                    "output" to 1_850L,
                                    "reasoning" to 320L,
                                )
                            thread.usage = nextUsage
                            turn.toObj() to nextUsage
                        }
                    emitEvent(threadId, usageEvent)
                    emitEvent(threadId, fields("kind" to "turn", "turn" to completedTurn))
                } catch (_: CancellationException) {
                    // Handled by interrupt
                } finally {
                    activeJobs.remove(threadId, coroutineContext[Job])
                }
            }
        activeJobs[threadId] = job
    }

    private fun launchApprovalResolution(threadId: String, turnId: String, decision: String) {
        activeJobs.remove(threadId)?.cancel()
        val job =
            scope.launch {
                val stepDelay = streamDelayMs.coerceAtLeast(1L)
                val actId = "act-race-${seq.incrementAndGet()}"
                val msgId = "msg-race-${seq.incrementAndGet()}"
                try {
                    if (decision == "accept") {
                        val runningAct =
                            fields(
                                "id" to actId,
                                "role" to "activity",
                                "text" to "运行命令",
                                "toolKind" to "command",
                                "toolDetail" to "go test -race ./...",
                                "status" to "inProgress",
                            )
                        replaceTurnItem(threadId, turnId, runningAct)
                        emitEvent(
                            threadId,
                            fields("kind" to "item", "turnId" to turnId, "item" to runningAct),
                        )
                        delay(stepDelay * 2)

                        val doneAct =
                            fields(
                                "id" to actId,
                                "role" to "activity",
                                "text" to "运行命令",
                                "toolKind" to "command",
                                "toolDetail" to "go test -race ./...",
                                "toolExitCode" to 0L,
                                "toolDurationMs" to 2840L,
                                "status" to "completed",
                                "toolOutput" to
                                    "ok  \tgithub.com/GHSaiMo/codex-mobile/host/gateway\t0.92s\nok  \tgithub.com/GHSaiMo/codex-mobile/host/relay\t1.34s\nok  \tgithub.com/GHSaiMo/codex-mobile/host/e2ee\t0.58s",
                            )
                        replaceTurnItem(threadId, turnId, doneAct)
                        emitEvent(
                            threadId,
                            fields("kind" to "item", "turnId" to turnId, "item" to doneAct),
                        )
                        delay(stepDelay)

                        val summary =
                            demoText(
                                zh = "`go test -race ./...` 全部通过（**0 数据竞争**，总耗时 `2.84s`）。重连心跳状态机已可安全合入主分支。",
                                zhHant = "`go test -race ./...` 全部通過（**0 資料競爭**，總耗時 `2.84s`）。可安全合入主分支。",
                                en = "`go test -race ./...` passed cleanly (**0 data races**, `2.84s` total). The heartbeat & reconnect state machine is ready to merge.",
                                ja = "`go test -race ./...` が全件合格しました（**データ競合 0 件**、`2.84s`）。マージ可能です。",
                            )
                        appendOrUpdateTurnItem(threadId, turnId, msgId, "assistant", summary, false)
                        emitEvent(
                            threadId,
                            fields(
                                "kind" to "item",
                                "turnId" to turnId,
                                "item" to
                                    fields("id" to msgId, "role" to "assistant", "text" to summary),
                            ),
                        )
                    } else if (decision == "decline") {
                        val declinedAct =
                            fields(
                                "id" to actId,
                                "role" to "activity",
                                "text" to "运行命令",
                                "toolKind" to "command",
                                "toolDetail" to "go test -race ./...",
                                "status" to "declined",
                            )
                        replaceTurnItem(threadId, turnId, declinedAct)
                        emitEvent(
                            threadId,
                            fields("kind" to "item", "turnId" to turnId, "item" to declinedAct),
                        )
                        val note =
                            demoText(
                                zh = "已跳过 `go test -race ./...` 执行。你可以随时在本地终端运行验证，或直接发送新的指令。",
                                zhHant = "已略過 `go test -race ./...` 執行。你可隨時發送新的指令。",
                                en = "Skipped running `go test -race ./...` per your decision. Send a new prompt whenever you're ready.",
                            )
                        appendOrUpdateTurnItem(threadId, turnId, msgId, "assistant", note, false)
                        emitEvent(
                            threadId,
                            fields(
                                "kind" to "item",
                                "turnId" to turnId,
                                "item" to
                                    fields("id" to msgId, "role" to "assistant", "text" to note),
                            ),
                        )
                    }

                    val completedTurn =
                        synchronized(lock) {
                            val data = ensureSeededLocked()
                            val thread = data.threads[threadId] ?: return@launch
                            val turn = thread.turns.firstOrNull { it.id == turnId } ?: return@launch
                            turn.status = if (decision == "cancel") "interrupted" else "completed"
                            thread.active = false
                            thread.state = ""
                            thread.updatedSec = nowSec()
                            turn.toObj()
                        }
                    emitEvent(threadId, fields("kind" to "turn", "turn" to completedTurn))
                } catch (_: CancellationException) {
                    // Cancelled
                } finally {
                    activeJobs.remove(threadId, coroutineContext[Job])
                }
            }
        activeJobs[threadId] = job
    }

    private fun replaceTurnItem(threadId: String, turnId: String, item: Obj) {
        synchronized(lock) {
            val thread = seed?.threads?.get(threadId) ?: return
            val turn = thread.turns.firstOrNull { it.id == turnId } ?: return
            val idx = turn.items.indexOfFirst { it.id == item.id }
            if (idx >= 0) turn.items[idx] = item else turn.items.add(item)
        }
    }

    private fun appendOrUpdateTurnItem(
        threadId: String,
        turnId: String,
        itemId: String,
        role: String,
        chunk: String,
        append: Boolean,
    ) {
        synchronized(lock) {
            val thread = seed?.threads?.get(threadId) ?: return
            val turn = thread.turns.firstOrNull { it.id == turnId } ?: return
            val idx = turn.items.indexOfFirst { it.id == itemId }
            if (idx >= 0 && append) {
                val prior = turn.items[idx]
                turn.items[idx] = Obj(prior + fields("text" to (prior.str("text") + chunk)))
            } else if (idx >= 0) {
                turn.items[idx] = fields("id" to itemId, "role" to role, "text" to chunk)
            } else {
                turn.items.add(fields("id" to itemId, "role" to role, "text" to chunk))
            }
        }
    }

    private fun chunkText(text: String, chunkSize: Int): List<String> {
        if (text.length <= chunkSize) return listOf(text)
        val out = ArrayList<String>((text.length / chunkSize) + 1)
        var pos = 0
        while (pos < text.length) {
            val end = (pos + chunkSize).coerceAtMost(text.length)
            out.add(text.substring(pos, end))
            pos = end
        }
        return out
    }

    private fun nextHex64(): String {
        val raw =
            (UUID.randomUUID().toString() + UUID.randomUUID().toString())
                .replace("-", "")
                .lowercase()
        return raw.take(64).padEnd(64, '0')
    }

    private fun buildVoiceSettingsObj(testOk: Boolean?): Obj =
        fields(
            "configured" to true,
            "ready" to true,
            "baseUrl" to voiceBaseUrl,
            "model" to voiceModel,
            "language" to voiceLanguage,
            "prompt" to voicePrompt,
            "trailingPunctuation" to if (voiceTrailingPunctuation) "keep" else "strip",
            "hasApiKey" to voiceHasApiKey,
            "maskedApiKey" to voiceMaskedKey,
            "displayName" to "Local SenseVoice (Demo)",
            "realtimeSupported" to true,
            "testOk" to testOk,
            "testLatencyMs" to if (testOk == true) 18L else null,
            "testMessage" to
                if (testOk == true) {
                    demoText(
                        zh = "离线演示 STT 连通性测试通过（模拟 18 ms）",
                        zhHant = "離線演示 STT 連通性測試通過（模擬 18 ms）",
                        en = "Offline demo STT check passed (simulated 18 ms)",
                        ja = "オフラインデモ STT 接続テスト成功（18 ms）",
                    )
                } else null,
        )

    private fun buildStoredChannelObj(id: String, body: Obj, prior: Obj?): Obj {
        val merged = LinkedHashMap<String, Value>()
        if (prior != null) merged.putAll(prior)
        merged["id"] = valueOf(id)
        if ("type" in body) merged["type"] = body.getValue("type")
        else if ("type" !in merged) merged["type"] = valueOf("bark")
        if ("name" in body) merged["name"] = body.getValue("name")
        if ("enabled" in body) merged["enabled"] = body.getValue("enabled")
        else if ("enabled" !in merged) merged["enabled"] = valueOf(true)
        merged["source"] = valueOf(prior?.str("source")?.ifBlank { "store" } ?: "store")
        if ("lang" in body) merged["lang"] = body.getValue("lang")
        if ("events" in body) merged["events"] = body.getValue("events")
        val rawUrl = body.str("url").trim()
        if (rawUrl.isNotEmpty()) {
            merged["has_url"] = valueOf(true)
            merged["url_masked"] = valueOf(maskUrl(rawUrl))
        }
        if (body.str("secret").isNotBlank()) merged["has_secret"] = valueOf(true)
        if (body.str("bot_token").isNotBlank()) merged["has_bot_token"] = valueOf(true)
        if ("chat_id" in body) merged["chat_id"] = body.getValue("chat_id")
        if (body.str("encryption_key").isNotBlank()) merged["has_encryption_key"] = valueOf(true)
        if ("group" in body) merged["group"] = body.getValue("group")
        if ("icon_url" in body) merged["icon_url"] = body.getValue("icon_url")
        if ("auto_recall" in body) merged["auto_recall"] = body.getValue("auto_recall")
        if ("click_mode" in body) merged["click_mode"] = body.getValue("click_mode")
        if ("web_base_url" in body) merged["web_base_url"] = body.getValue("web_base_url")
        return Obj(merged)
    }

    private fun maskUrl(url: String): String {
        if (url.length <= 24) return url
        return url.take(22) + "****" + url.takeLast(4)
    }
}
