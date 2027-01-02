package page.modex.app

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.os.SystemClock
import android.util.Base64
import androidx.compose.runtime.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.core.graphics.scale
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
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
        const val MAX_PHOTOS = 6

        fun fromBitmap(bitmap: Bitmap): Photo {
            val bounded =
                if (maxOf(bitmap.width, bitmap.height) > 1600) {
                    val scale = 1600f / maxOf(bitmap.width, bitmap.height)
                    bitmap.scale(
                        (bitmap.width * scale).toInt().coerceAtLeast(1),
                        (bitmap.height * scale).toInt().coerceAtLeast(1),
                        true,
                    )
                } else bitmap
            for (quality in listOf(85, 65, 45)) {
                val bytes = ByteArrayOutputStream()
                if (
                    bounded.compress(Bitmap.CompressFormat.JPEG, quality, bytes) &&
                        bytes.size() <= 1536 * 1024
                ) {
                    val scale = 170f / maxOf(bounded.width, bounded.height).coerceAtLeast(1)
                    return Photo(
                        Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP),
                        bounded.scale(
                            (bounded.width * scale).toInt().coerceAtLeast(1),
                            (bounded.height * scale).toInt().coerceAtLeast(1),
                            true,
                        ),
                    )
                }
            }
            fail(Fault.REJECTED)
        }

        fun load(context: Context, uri: Uri): Photo {
            val bitmap = boundedBitmap(context, uri, 1600)
            return fromBitmap(bitmap)
        }
    }
}

data class SendingPreview(
    val id: String = UUID.randomUUID().toString(),
    val text: String,
    val thumbnails: List<Bitmap>,
    val files: List<ParsedAttachmentFile> = emptyList(),
    val kind: String,
    val confirming: Boolean = false,
)

data class EditingQueueItem(
    val item: Obj,
    val expectedTurn: String,
)

data class GalleryItem(
    val title: String,
    val document: Document? = null,
    val bitmap: Bitmap? = null,
)

data class GalleryState(
    val items: List<GalleryItem>,
    val initialIndex: Int = 0,
)

internal const val STREAMING_DELTA_COALESCE_MS = 40L

/**
 * Coalesces rapid SSE `"delta"` events per `(turnId, itemId)` using [StringBuilder] accumulation
 * (eliminating O(N^2) per-token string concatenation & recomposition storms) while preserving
 * strict arrival order across distinct items and flushing immediately on any boundary event.
 */
internal class StreamingDeltaCoalescer {
    private class PendingDelta(
        val turnId: String,
        val itemId: String,
        val role: String,
        val baseItem: LinkedHashMap<String, Value>,
        val textBuf: StringBuilder,
        val toolOutputBuf: StringBuilder,
    )

    private val pending = LinkedHashMap<String, PendingDelta>()
    private var seq = 0

    val hasPending: Boolean
        get() = pending.isNotEmpty()

    fun enqueue(event: Obj) {
        val tid = event.str("turnId")
        val incoming = event["item"].obj()
        val itemId = incoming.id
        val role = incoming.str("role")
        if (tid.isBlank() || itemId.isBlank() || role.isBlank()) {
            val fallbackKey = "__raw_${seq++}"
            pending[fallbackKey] =
                PendingDelta(
                    turnId = tid,
                    itemId = itemId,
                    role = role,
                    baseItem = LinkedHashMap(incoming),
                    textBuf = StringBuilder(),
                    toolOutputBuf = StringBuilder(),
                )
            return
        }
        val key = "$tid\u0000$itemId\u0000$role"
        val existing = pending[key]
        if (existing == null) {
            val base = LinkedHashMap<String, Value>(incoming)
            val textBuf = StringBuilder(incoming.str("text"))
            val outBuf = StringBuilder(incoming.str("toolOutput"))
            pending[key] = PendingDelta(tid, itemId, role, base, textBuf, outBuf)
            return
        }
        if (role == "activity") {
            val chunkOut = incoming.str("toolOutput")
            if (chunkOut.isNotEmpty()) existing.toolOutputBuf.append(chunkOut)
            val incomingText = incoming.str("text")
            if (existing.textBuf.isEmpty() && incomingText.isNotEmpty()) {
                existing.textBuf.append(incomingText)
            }
            for (field in listOf("toolKind", "toolDetail", "toolQuery", "status")) {
                val v = incoming.str(field)
                if (v.isNotEmpty()) existing.baseItem[field] = valueOf(v)
            }
            incoming.int("toolExitCode")?.let { existing.baseItem["toolExitCode"] = valueOf(it) }
            incoming.int("toolDurationMs")?.let { existing.baseItem["toolDurationMs"] = valueOf(it) }
            if ("changes" in incoming) existing.baseItem["changes"] = incoming.getValue("changes")
        } else {
            val chunkText = incoming.str("text")
            if (chunkText.isNotEmpty()) existing.textBuf.append(chunkText)
        }
    }

    fun drain(): List<Obj> {
        if (pending.isEmpty()) return emptyList()
        val out = ArrayList<Obj>(pending.size)
        for (entry in pending.values) {
            val itemMap = LinkedHashMap<String, Value>(entry.baseItem)
            if (entry.textBuf.isNotEmpty()) {
                itemMap["text"] = valueOf(entry.textBuf.toString())
            }
            if (entry.toolOutputBuf.isNotEmpty()) {
                itemMap["toolOutput"] = valueOf(entry.toolOutputBuf.toString())
            }
            out.add(
                fields(
                    "kind" to "delta",
                    "turnId" to entry.turnId,
                    "item" to Obj(itemMap),
                )
            )
        }
        pending.clear()
        return out
    }
}

class Room(val s: Session, val row: Obj) {
    val id = row.id
    val local = row.flag("local")
    val archived = row.isArchived
    val current
        get() = s.active && s.room === this

    var timeline by mutableStateOf(Timeline(online = local, archived = archived))
        private set

    val displayTitle: String
        get() =
            timeline.liveTitle.ifBlank {
                s.optimisticTitleFor(id)?.takeIf { it.isNotBlank() }
                    ?: s.snapshot.chats.firstOrNull { it.id == id }?.title
                    ?: row.title
            }

    var error by mutableStateOf<String?>(null)
    var queue by mutableStateOf(Empty)
    var details by mutableStateOf(Empty)
    var paging by mutableStateOf(false)
    var loadingTurnItems by mutableStateOf<Set<String>>(emptySet())
        private set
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
    var sendingPreview by mutableStateOf<SendingPreview?>(null)
    var editingQueueItem by mutableStateOf<EditingQueueItem?>(null)
        private set
    private var savedDraftBeforeQueueEdit: String = ""

    var stopGuardUntilMs by mutableLongStateOf(0L)
    var galleryState by mutableStateOf<GalleryState?>(null)
    var liveDiffCount by mutableIntStateOf(0)
        private set
    var liveDiffAdded by mutableIntStateOf(0)
        private set
    var liveDiffRemoved by mutableIntStateOf(0)
        private set

    private val appContext: Context?
        get() = runCatching { s.mobile.getApplication<Application>() }.getOrNull()

    fun quote(text: String) {
        val value = text.trim()
        if (value.isBlank() || !current || archived) return
        if (value in quotes) {
            s.notify("已引用此内容。".loc)
            return
        }
        if (quotes.size >= 6 || composeMessage("", quotes + value).toByteArray().size > 48000) {
            s.notify("最多保留六段引用，内容过长时可先选取片段。".loc)
            return
        }
        quotes = quotes + value
    }

    var photos by mutableStateOf<List<Photo>>(emptyList())
    var files by mutableStateOf<List<AttachmentFile>>(emptyList())
    var attachmentNotice by mutableStateOf<String?>(null)
    var previewAttachment by mutableStateOf<ParsedAttachmentFile?>(null)
    private val uploadScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val uploadJobs = LinkedHashMap<String, Job>()

    val hasUploadingFiles: Boolean
        get() = files.any { it.state == UploadState.PENDING || it.state == UploadState.UPLOADING }

    val hasFailedFiles: Boolean
        get() = files.any { it.state == UploadState.FAILED }

    val uploadedAttachmentIds: List<String>
        get() = files.mapNotNull { if (it.state == UploadState.DONE) it.attachmentId else null }

    fun replacePhoto(index: Int, photo: Photo) {
        if (index !in photos.indices) return
        val next = photos.toMutableList()
        next[index] = photo
        photos = next
    }

    fun addAttachmentsFromUris(context: Context, uris: List<Uri>) {
        if (uris.isEmpty() || archived) return
        val appCtx = context.applicationContext
        val isRelay = s.api.isRelayUploadActive()
        val maxCopyBytes = AttachmentRules.configuredMaxUploadBytes
        uploadScope.launch {
            var firstError: String? = null
            val addedIds = mutableListOf<String>()
            for (uri in uris) {
                val mime = appCtx.contentResolver.getType(uri).orEmpty()
                val looksLikeImage = mime.startsWith("image/")
                if (looksLikeImage && allowsImages && photos.size < Photo.MAX_PHOTOS) {
                    val loadedPhoto =
                        withContext(Dispatchers.IO) {
                            runCatching { Photo.load(appCtx, uri) }.getOrNull()
                        }
                    if (loadedPhoto != null) {
                        photos = photos + loadedPhoto
                        continue
                    }
                }
                val copied =
                    withContext(Dispatchers.IO) {
                        DraftFileCache.copyFromUri(appCtx, uri, maxCopyBytes)
                    }
                if (copied == null) {
                    if (firstError == null) firstError = "无法读取所选文件".loc
                    continue
                }
                if (copied.isImage && allowsImages && photos.size < Photo.MAX_PHOTOS) {
                    val loadedPhoto =
                        withContext(Dispatchers.IO) {
                            runCatching {
                                    Photo.load(
                                        appCtx,
                                        Uri.fromFile(copied.localFile),
                                    )
                                }
                                .getOrNull()
                        }
                    if (loadedPhoto != null) {
                        DraftFileCache.deleteFile(copied.localFile.absolutePath)
                        photos = photos + loadedPhoto
                        continue
                    }
                }
                val reason =
                    AttachmentRules.validate(
                        copied.displayName,
                        copied.size,
                        files,
                        isRelay = isRelay,
                    )
                if (reason != null) {
                    DraftFileCache.deleteFile(copied.localFile.absolutePath)
                    if (firstError == null) firstError = reason
                    continue
                }
                val draftFile =
                    AttachmentFile(
                        name = copied.displayName,
                        size = copied.size,
                        localPath = copied.localFile.absolutePath,
                        state = UploadState.PENDING,
                    )
                files = files + draftFile
                addedIds.add(draftFile.id)
            }
            if (firstError != null) {
                attachmentNotice = firstError
            } else if (addedIds.isNotEmpty()) {
                attachmentNotice = null
            }
            addedIds.forEach { startFileUpload(it) }
        }
    }

    fun removeFile(fileId: String) {
        uploadJobs.remove(fileId)?.cancel()
        files.firstOrNull { it.id == fileId }?.let { DraftFileCache.deleteFile(it.localPath) }
        files = files.filterNot { it.id == fileId }
        if (files.isEmpty()) attachmentNotice = null
    }

    fun retryFile(fileId: String) {
        val idx = files.indexOfFirst { it.id == fileId }
        if (idx < 0) return
        val next = files.toMutableList()
        next[idx] = next[idx].copy(state = UploadState.PENDING, progress = 0f, error = null)
        files = next
        attachmentNotice = null
        startFileUpload(fileId)
    }

    fun clearDraftFiles() {
        uploadJobs.values.forEach { it.cancel() }
        uploadJobs.clear()
        files.forEach { DraftFileCache.deleteFile(it.localPath) }
        files = emptyList()
        attachmentNotice = null
    }

    fun close() {
        uploadJobs.values.forEach { it.cancel() }
        uploadJobs.clear()
        uploadScope.cancel()
    }

    private fun startFileUpload(fileId: String) {
        uploadJobs.remove(fileId)?.cancel()
        val idx = files.indexOfFirst { it.id == fileId }
        if (idx < 0) return
        val currentFile = files[idx]
        if (currentFile.isUploaded) return
        val localFile = File(currentFile.localPath)
        if (!localFile.isFile) {
            updateFile(fileId) {
                it.copy(
                    state = UploadState.FAILED,
                    progress = 0f,
                    error = "本地缓存文件已失效，请重新添加".loc,
                )
            }
            return
        }
        updateFile(fileId) { it.copy(state = UploadState.UPLOADING, progress = 0.02f, error = null) }
        val job =
            uploadScope.launch {
                try {
                    val uploaded =
                        s.api.uploadAttachment(
                            grant = s.access.version,
                            file = localFile,
                            displayName = currentFile.name,
                            onProgress = { frac ->
                                uploadScope.launch {
                                    updateFile(fileId) { f ->
                                        if (f.state == UploadState.UPLOADING && frac > f.progress)
                                            f.copy(progress = frac)
                                        else f
                                    }
                                }
                            },
                        )
                    updateFile(fileId) {
                        it.copy(
                            state = UploadState.DONE,
                            progress = 1f,
                            attachmentId = uploaded.id,
                            line = uploaded.line,
                            estimatedTokens = uploaded.estimatedTokens,
                            mimeType = uploaded.mime,
                            sha256 = uploaded.sha256,
                            gatewayPath = uploaded.path,
                            kind = uploaded.kind,
                            error = null,
                        )
                    }
                    DraftFileCache.deleteFile(currentFile.localPath)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    val msg = e.notice().loc
                    updateFile(fileId) {
                        it.copy(state = UploadState.FAILED, progress = 0f, error = msg)
                    }
                    attachmentNotice = msg
                } finally {
                    uploadJobs.remove(fileId)
                }
            }
        uploadJobs[fileId] = job
    }

    private fun updateFile(fileId: String, transform: (AttachmentFile) -> AttachmentFile) {
        val idx = files.indexOfFirst { it.id == fileId }
        if (idx < 0) return
        val next = files.toMutableList()
        next[idx] = transform(next[idx])
        files = next
    }

    internal fun unsent(): MessageDraft {
        val textToSave =
            if (editingQueueItem != null) savedDraftBeforeQueueEdit else draft
        return MessageDraft(
            textToSave, quotes, photos, files, skills,
            checkPermission = permissionDraft != PermissionDraft.Inherit,
        )
    }

    internal fun restore(value: MessageDraft) {
        val diskDraft =
            if (value.empty && !local && !archived && id.isNotBlank()) {
                appContext?.let { ModexDraftStore.load(it, s.device.id, id) }.orEmpty()
            } else ""
        draft = value.text.ifEmpty { diskDraft }
        val confirm =
            value.checkPermission ||
                (diskDraft.isNotEmpty() &&
                    appContext?.let { ModexDraftStore.needsConfirmation(it, s.device.id, id) } == true)
        permissionDraft = if (confirm) PermissionDraft.Expired else PermissionDraft.Inherit
        quotes = value.quotes
        photos = value.photos
        files = value.files
        skills = value.skills
        value.files
            .filter { it.state == UploadState.PENDING || it.state == UploadState.UPLOADING }
            .forEach { startFileUpload(it.id) }
    }

    fun persistDraftToDisk() {
        if (local || archived || id.isBlank() || editingQueueItem != null) return
        val ctx = appContext ?: return
        ModexDraftStore.save(ctx, s.device.id, id, draft, permissionDraft != PermissionDraft.Inherit)
    }

    fun clearDiskDraft() {
        if (local || id.isBlank()) return
        val ctx = appContext ?: return
        ModexDraftStore.clear(ctx, s.device.id, id)
    }

    fun beginEditingQueueItem(item: Obj, expectedTurn: String) {
        if (archived || !ready) return
        if (editingQueueItem == null) {
            savedDraftBeforeQueueEdit = draft
        }
        editingQueueItem = EditingQueueItem(item, expectedTurn)
        draft = item.str("text")
    }

    fun cancelEditingQueueItem() {
        if (editingQueueItem == null) return
        editingQueueItem = null
        draft = savedDraftBeforeQueueEdit
        savedDraftBeforeQueueEdit = ""
    }

    fun commitEditingQueueItem() {
        val editing = editingQueueItem ?: return
        val editedText = draft.trim()
        if (editedText.isEmpty()) {
            s.notify("待发消息内容不能为空。".loc)
            return
        }
        if (!valid("editQueued", editing.expectedTurn)) return
        try {
            val change =
                queueEdit(
                    queue,
                    id,
                    "editQueued",
                    editing.expectedTurn,
                    editing.item,
                    queue.str("order"),
                    editedText,
                )
            s.post(change) {
                if (!current) return@post
                editingQueueItem = null
                draft = savedDraftBeforeQueueEdit
                savedDraftBeforeQueueEdit = ""
            }
        } catch (e: GatewayException) {
            s.notify(e.notice().loc)
        }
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
        get() = current && timeline.online && !archived && !s.busy && !importing

    val canSend
        get() =
            ready && permissionDraft != PermissionDraft.Expired &&
                !hasUploadingFiles &&
                !hasFailedFiles &&
                (draft.isNotBlank() || photos.isNotEmpty() || files.isNotEmpty())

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

    val activeTaskCount: Int
        get() =
            if ("tasks" in details) details["tasks"].rows().size else 0

    fun feature(flag: String) = timeline.online && !archived && flag in timeline.features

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

    fun openNewSessionInWorkspace() {
        if (!full || archived) return
        s.draft(row.str("project"))
    }

    private fun update(event: Obj) {
        val old = timeline
        timeline = old.receive(event)
        if (sendingPreview != null) {
            val latest = timeline.turns.lastOrNull()
            val previewText = sendingPreview?.text?.trim().orEmpty()
            val matchedTurn =
                latest != null &&
                    (latest.items.any {
                        it.str("role") == "user" &&
                            (previewText.isEmpty() || it.str("text").trim() == previewText)
                    } || timeline.turns.size > old.turns.size)
            if (matchedTurn || event.str("kind") == "snapshot") {
                sendingPreview = null
            }
        }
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
        if (event.str("kind") in listOf("snapshot", "sync", "settings")) {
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

    private suspend fun loadArchivedHistory() {
        error = null
        try {
            val page =
                s.read(
                        "history",
                        mapOf("thread" to id, "cursor" to "", "archived" to "1"),
                    )
                    .obj()
            if (current) {
                timeline = timeline.archived(page)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (current) error = e.notice().loc
        }
    }

    internal fun currentSyncParams(): StreamSyncParams {
        val window = 200
        val totalItems = timeline.turns.sumOf { it.items.size }
        val rev = timeline.itemsRevision
        val lastTurn = timeline.turns.lastOrNull()
        if (rev.isBlank() || lastTurn == null || totalItems > 600 || lastTurn.hasPendingImageView) {
            return StreamSyncParams(itemWindow = window)
        }
        val anchorItem = lastTurn.items.lastOrNull { !it.id.endsWith("-error") }?.id
        return StreamSyncParams(
            itemWindow = window,
            sinceRev = rev,
            anchorTurn = lastTurn.id,
            anchorItem = anchorItem,
        )
    }

    private fun persistSessionCache(isStreaming: Boolean = timeline.live) {
        if (local || archived || id.isBlank() || timeline.turns.isEmpty()) return
        ModexCache.saveSession(s.device.id, id, timeline.toCachedSnapshotObj(), isStreaming = isStreaming)
    }

    suspend fun loadOlderItems(turnId: String) {
        if (archived || turnId.isBlank() || turnId in loadingTurnItems) return
        val turn = timeline.turns.firstOrNull { it.id == turnId } ?: return
        if (!turn.hasMoreItems) return
        loadingTurnItems = loadingTurnItems + turnId
        try {
            val storedCursor = turn.itemsCursor
            var beforeId = ""
            if (storedCursor.isBlank()) {
                val nonUser = turn.items.filter { it.str("role") != "user" && !it.id.endsWith("-error") }
                if (nonUser.size > 1) {
                    beforeId = nonUser.first().id
                }
            }
            val params =
                buildMap {
                    put("thread", id)
                    put("turn", turnId)
                    put("limit", "120")
                    if (storedCursor.isNotBlank()) put("cursor", storedCursor)
                    if (beforeId.isNotBlank()) put("before", beforeId)
                }
            val page = s.read("items", params).obj()
            if (current && timeline.online) {
                timeline = timeline.withOlderTurnItems(turnId, page, storedCursor.isBlank() && beforeId.isBlank())
                persistSessionCache()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (current) s.notify(e.notice().loc)
        } finally {
            loadingTurnItems = loadingTurnItems - turnId
        }
    }

    suspend fun loadItemOutput(turnId: String, itemId: String): String? {
        if (archived || turnId.isBlank() || itemId.isBlank()) return null
        return try {
            val full = s.read("item", mapOf("thread" to id, "turn" to turnId, "item" to itemId)).obj()
            if (current) {
                timeline = timeline.withItemOutput(turnId, itemId, full)
                persistSessionCache()
            }
            full.str("toolOutput")
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        }
    }

    suspend fun watch(): Unit = coroutineScope {
        if (local || !current) return@coroutineScope
        if (archived) {
            loadArchivedHistory()
            return@coroutineScope
        }
        // Hydrate cached turns for instant first paint without marking online
        if (timeline.turns.isEmpty()) {
            val cached = runCatching { ModexCache.loadSession(s.device.id, id) }.getOrNull()
            if (cached != null && current && !timeline.online) {
                timeline = timeline.hydratedFromCache(cached)
            }
        }
        var retry = 0
        var rapidCleanEOF = 0
        var hasMarkedInitialRead = false
        var reconcile: Job? = null
        val coalescer = StreamingDeltaCoalescer()
        var deltaFlushJob: Job? = null
        var lastDeltaFlushMs = 0L

        fun flushPendingDeltas() {
            deltaFlushJob?.cancel()
            deltaFlushJob = null
            if (!coalescer.hasPending) return
            lastDeltaFlushMs = SystemClock.elapsedRealtime()
            val drained = coalescer.drain()
            for (merged in drained) {
                update(merged)
            }
            if (timeline.online) {
                retry = 0
                error = null
            }
        }

        try {
            while (isActive && current) {
                var cleanEOF = false
                var receivedAuthFrame = false
                val streamOpenedMs = SystemClock.elapsedRealtime()
                try {
                    val syncParams = currentSyncParams()
                    s.api.events(id, s.access.version, sync = syncParams).collect { event ->
                        ensureActive()
                        if (!current) throw CancellationException()
                        val kind = event.str("kind")
                        if (kind == "delta") {
                            coalescer.enqueue(event)
                            val nowMs = SystemClock.elapsedRealtime()
                            val elapsed = nowMs - lastDeltaFlushMs
                            if (elapsed >= STREAMING_DELTA_COALESCE_MS) {
                                flushPendingDeltas()
                            } else if (deltaFlushJob == null) {
                                val waitMs = (STREAMING_DELTA_COALESCE_MS - elapsed).coerceAtLeast(1L)
                                deltaFlushJob = launch {
                                    delay(waitMs)
                                    if (current) flushPendingDeltas()
                                }
                            }
                            return@collect
                        }
                        // Flush every pending delta BEFORE any non-delta event (turn/item/textStart/review/sync)
                        // so zero trailing tokens are lost or applied out of order.
                        flushPendingDeltas()
                        update(event)
                        if (timeline.online) {
                            retry = 0
                            error = null
                        }
                        if (kind == "snapshot" || kind == "sync") {
                            receivedAuthFrame = true
                            if (!hasMarkedInitialRead) {
                                hasMarkedInitialRead = true
                                s.markThreadRead(id)
                            }
                            persistSessionCache(isStreaming = timeline.live)
                        }
                        if (
                            kind == "turn" &&
                                event["turn"].obj().str("status") != "inProgress"
                        ) {
                            val settledTurnId = event["turn"].obj().id
                            sendingPreview = null
                            persistSessionCache(isStreaming = false)
                            reconcile?.cancel()
                            reconcile = launch {
                                delay(280)
                                try {
                                    var reconciled = false
                                    if (settledTurnId.isNotBlank()) {
                                        val itemsPage =
                                            runCatching {
                                                    s.read(
                                                            "items",
                                                            mapOf(
                                                                "thread" to id,
                                                                "turn" to settledTurnId,
                                                                "limit" to "200",
                                                            ),
                                                        )
                                                        .obj()
                                                }
                                                .getOrNull()
                                        if (itemsPage != null && timeline.online && current) {
                                            timeline = timeline.reconcileTurnItems(settledTurnId, itemsPage)
                                            persistSessionCache(isStreaming = false)
                                            reconciled = true
                                        }
                                    }
                                    if (!reconciled) {
                                        val page =
                                            s.read("history", "thread" to id, "cursor" to "").obj()
                                        if (timeline.online && current) {
                                            timeline = timeline.reconcile(page)
                                            persistSessionCache(isStreaming = false)
                                        }
                                    }
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (_: Exception) {}
                                delay(70) // +350ms total after turn completion
                                if (current && !archived) {
                                    s.markThreadRead(id)
                                }
                            }
                        }
                    }
                    flushPendingDeltas()
                    cleanEOF = receivedAuthFrame
                } catch (e: CancellationException) {
                    flushPendingDeltas()
                    throw e
                } catch (e: Exception) {
                    flushPendingDeltas()
                    val fault = (e as? GatewayException)?.fault
                    if (fault == Fault.DENIED || fault == Fault.REVOKED) {
                        timeline = Timeline()
                        draft = ""
                        quotes = emptyList()
                        expanded = false
                        photos = emptyList()
                        clearDraftFiles()
                        skills = emptyList()
                        sendingPreview = null
                        editingQueueItem = null
                        clearDiskDraft()
                        if (current) {
                            s.notify(fault.note.loc)
                            s.mobile.invalidate(s, fault)
                        }
                        return@coroutineScope
                    }
                    error = if (fault == Fault.CERTIFICATE) fault.note.loc else "连接中断，正在恢复…".loc
                }
                flushPendingDeltas()
                reconcile?.cancel()
                permissionDraft = permissionDraft.invalidate()
                if (cleanEOF) {
                    // Server 12-min renewal boundary: keep timeline interactive without flashing an
                    // offline banner and seamlessly reconnect using incremental sync parameters.
                    val openDurMs = SystemClock.elapsedRealtime() - streamOpenedMs
                    rapidCleanEOF = if (openDurMs >= 5_000L) 0 else (rapidCleanEOF + 1).coerceAtMost(5)
                    retry = 0
                    delay(if (rapidCleanEOF == 0) 150L else 1000L * rapidCleanEOF)
                } else {
                    timeline = timeline.disconnected()
                    rapidCleanEOF = 0
                    retry = (retry + 1).coerceAtMost(5)
                    delay(1000L * retry)
                }
            }
        } finally {
            flushPendingDeltas()
            permissionDraft = permissionDraft.invalidate()
            reconcile?.cancel()
            timeline = timeline.disconnected()
        }
    }

    // Outline pages are summaries. Fetch full turns only when someone jumps.
    suspend fun indexEarlier() {
        if (!current || !timeline.online || archived || timeline.cursor.isEmpty() || earlier != null)
            return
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
            val params =
                buildMap {
                    put("thread", id)
                    put("cursor", cursor)
                    if (archived) put("archived", "1")
                }
            val page = s.read("history", params).obj()
            if (current && timeline.online) {
                timeline = timeline.older(page, cursor)
                val loaded = timeline.turns.mapTo(HashSet()) { it.id }
                earlier =
                    if (timeline.cursor.isEmpty()) null else earlier?.filterNot { it.id in loaded }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            s.notify(e.notice().loc)
        } finally {
            paging = false
        }
    }

    suspend fun reload(kind: String) {
        if (!current || !timeline.online || local || archived) return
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

    suspend fun refreshHubSummary() {
        if (!current || !timeline.online || local || archived) return
        reload("details")
        if (feature("canReadChanges")) {
            try {
                val page =
                    s.read(
                            "changes",
                            "thread" to id,
                            "scope" to "conversation",
                            "cursor" to "",
                        )
                        .obj()
                val items = page["items"].rows()
                if (current) {
                    liveDiffCount = items.size
                    liveDiffAdded = items.sumOf { it.str("added").toIntOrNull() ?: 0 }
                    liveDiffRemoved = items.sumOf { it.str("removed").toIntOrNull() ?: 0 }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {}
        }
    }

    fun valid(kind: String, expected: String): Boolean {
        if (!ready) return false
        try {
            timeline.validate(kind, expected)
        } catch (e: GatewayException) {
            s.notify(e.notice().loc)
            return false
        }
        return true
    }

    fun submit(op: String, expected: String) {
        if (archived || !valid(op, expected)) return
        val start = op == "start"
        val kind =
            if (local && start) {
                if (row.str("project").isBlank()) "standalone" else "create"
            } else op
        val stop = op == "interrupt"
        val pending = op == "enqueue"
        if (!stop) {
            if (hasUploadingFiles) {
                s.notify("附件正在上传，请稍候再发送。".loc)
                return
            }
            if (hasFailedFiles) {
                s.notify("有附件上传失败，请点按重试或移除后再发送。".loc)
                return
            }
            if (!canSend || (!start && permissionDraft != PermissionDraft.Inherit)) return
        }
        if (pending && queue.isEmpty()) {
            s.notify("当前队列暂不可用。".loc)
            return
        }
        if (!stop && photos.isNotEmpty() && !allowsImages) {
            s.notify("当前模型不支持图片，请移除图片或切换模型。".loc)
            return
        }
        val text = if (stop) "" else composeMessage(draft, quotes)
        if (text.toByteArray().size > 64000) {
            s.notify("消息过长，请缩短后再发送。".loc)
            return
        }
        val choice = models.overrideFor(op)
        val modeChange =
            if (start && mode.isNotBlank() && !local) {
                if (!feature("canSwitchMode")) {
                    s.notify(Fault.CHANGED.note.loc)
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
                    s.notify(Fault.CHANGED.note.loc)
                    return
                }
                fields("tier" to speed, "model" to selected?.model)
            } else null
        val changePermission =
            try {
                permissionDraft.change?.forMessage(kind, s.access)
            } catch (e: GatewayException) {
                s.notify(e.notice().loc)
                return
            }
        val msg = draft
        val selectedPhotos = photos
        val selectedFiles = if (stop) emptyList() else files
        val selectedFileIds = selectedFiles.map { it.id }.toSet()
        val attachmentIds =
            selectedFiles.mapNotNull { if (it.state == UploadState.DONE) it.attachmentId else null }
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
                "attachments" to attachmentIds.takeIf { !stop && it.isNotEmpty() },
            )
        if (start) {
            speed = ""
            if (changePermission != null) {
                permissionDraft = PermissionDraft.Expired
                persistDraftToDisk()
            }
        }
        if (op == "start" || op == "steer") {
            stopGuardUntilMs = SystemClock.elapsedRealtime() + 650L
            if (!local) {
                val previewFiles =
                    selectedFiles.map { f ->
                        ParsedAttachmentFile(
                            path = f.gatewayPath ?: f.name,
                            attachmentId = f.attachmentId,
                            name = f.name,
                            ext = f.name.substringAfterLast('.', "").lowercase(),
                            sizeLabel = AttachmentRules.formatFileSize(f.size),
                        )
                    }
                sendingPreview =
                    SendingPreview(
                        text = text,
                        thumbnails = selectedPhotos.map { it.thumbnail },
                        files = previewFiles,
                        kind = op,
                        confirming = false,
                    )
                follow = true
            }
        }
        s.post(change) { result ->
            if (!current) return@post
            if (changePermission != null) permissionDraft = PermissionDraft.Inherit
            if (local) {
                val fallbackTitle = selectedFiles.firstOrNull()?.name ?: "图片".loc
                restore(MessageDraft())
                s.chat =
                    fields(
                        "id" to result.str("thread"),
                        "title" to text.take(46).ifBlank { fallbackTitle },
                        "project" to row.str("project"),
                        "active" to true,
                        "model" to choice?.model,
                    )
            } else if (!stop) {
                if (draft == msg) draft = ""
                clearDiskDraft()
                quotes = quotes - oldQuotes.toSet()
                if (draft.isBlank()) expanded = false
                photos = photos - selectedPhotos.toSet()
                files = files.filterNot { it.id in selectedFileIds }
                if (selectedFileIds.isNotEmpty()) attachmentNotice = null
                skills = skills - selectedSkills.toSet()
                sendingPreview = sendingPreview?.copy(confirming = true)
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

    fun revert(turnId: String, onDone: () -> Unit = {}) {
        if (archived || !full || turnId.isBlank()) return
        if (!valid("revert", timeline.current)) return
        s.post(action("revert", "thread" to id, "turn" to turnId)) {
            if (!current) return@post
            permissionDraft = permissionDraft.invalidate()
            timeline = timeline.truncatedBefore(turnId)
            sendingPreview = null
            onDone()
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
