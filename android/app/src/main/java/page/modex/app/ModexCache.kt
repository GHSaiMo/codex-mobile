package page.modex.app

import android.content.ComponentCallbacks2
import android.content.Context
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject

/**
 * Two-tier local cache manager for Modex Android:
 * - L1 in-memory LRU + L2 JSON disk cache for conversation sessions (`cacheDir/modex_cache/<dev>/sessions/`)
 * - L2 rolling-LRU disk cache for media blobs (`cacheDir/modex_cache/<dev>/media/`)
 * - Pluggable extra-cache hook registry so KaTeX, Mermaid, and image caches report disk usage and
 *   clear atomically without editing core files.
 */
object ModexCache {
    val RETENTION_DAY_OPTIONS = listOf(1, 3, 7, 14, 30)
    val MEDIA_LIMIT_MB_OPTIONS = listOf(64, 128, 256, 512)
    const val DEFAULT_RETENTION_DAYS = 7
    const val DEFAULT_MEDIA_LIMIT_MB = 256

    private const val MAX_MEM_SESSIONS = 16
    private const val MAX_DISK_SESSIONS_PER_DEVICE = 120
    private const val MAX_DISK_BYTES_PER_DEVICE = 128L * 1024 * 1024
    private const val MAX_MEDIA_ITEM_BYTES = 10 * 1024 * 1024
    private const val IDLE_WRITE_DELAY_MS = 2_500L
    private const val STREAMING_WRITE_DELAY_MS = 12_000L
    private const val PRUNE_MIN_INTERVAL_MS = 180_000L
    private const val MEDIA_PRUNE_MIN_INTERVAL_MS = 300_000L
    private const val MEDIA_TOUCH_MIN_INTERVAL_MS = 600_000L

    internal enum class TrimAction {
        NONE,
        HALF,
        FULL,
    }

    @Suppress("DEPRECATION")
    internal fun classifyTrimMemoryAction(level: Int): TrimAction =
        when {
            level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE ||
                level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> TrimAction.FULL
            level >= ComponentCallbacks2.TRIM_MEMORY_MODERATE ||
                level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> TrimAction.HALF
            else -> TrimAction.NONE
        }

    interface ExtraCacheHook {
        val id: String
        fun diskUsageBytes(): Long = 0L
        fun clearMemory() {}
        fun trimMemory(level: Int) {
            if (classifyTrimMemoryAction(level) == TrimAction.FULL) {
                clearMemory()
            }
        }
        suspend fun clearAll() {}
    }

    private data class PendingTimer(val job: Job, val isStreaming: Boolean)

    private val lock = Any()
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile private var rootDir: File? = null
    @Volatile var retentionDays: Int = DEFAULT_RETENTION_DAYS
        private set
    @Volatile var mediaLimitMB: Int = DEFAULT_MEDIA_LIMIT_MB
        private set

    private val memSessions =
        object : LinkedHashMap<String, Obj>(MAX_MEM_SESSIONS + 2, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Obj>?): Boolean =
                size > MAX_MEM_SESSIONS
        }
    private val pendingWrites = HashMap<String, Triple<String, String, Obj>>()
    private val pendingTimers = HashMap<String, PendingTimer>()
    private val lastFileDigests = HashMap<String, String>()
    private val lastMediaTouchedMs = HashMap<String, Long>()
    private var lastSessionPruneMs = 0L
    private var lastMediaPruneMs = 0L

    private val extraHooks = ConcurrentHashMap<String, ExtraCacheHook>()

    val retentionMillis: Long
        get() = retentionDays.toLong() * 86_400_000L

    val mediaLimitBytes: Long
        get() = mediaLimitMB.toLong() * 1024L * 1024L

    fun init(context: Context) {
        val ctx = context.applicationContext ?: context
        val dir = File(ctx.cacheDir, "modex_cache")
        rootDir = dir
        runCatching {
            val prefs = ctx.getSharedPreferences("interface", 0)
            val days = prefs.getString("cacheRetentionDays", null)?.toIntOrNull()
            val mb = prefs.getString("cacheMediaLimitMB", null)?.toIntOrNull()
            updatePolicy(
                retentionDays = days ?: DEFAULT_RETENTION_DAYS,
                mediaLimitMB = mb ?: DEFAULT_MEDIA_LIMIT_MB,
            )
        }
        ioScope.launch { runCatching { dir.mkdirs() } }
    }

    internal fun initForTest(dir: File) {
        resetStateLocked()
        extraHooks.clear()
        rootDir = dir
        dir.mkdirs()
        retentionDays = DEFAULT_RETENTION_DAYS
        mediaLimitMB = DEFAULT_MEDIA_LIMIT_MB
    }

    fun updatePolicy(
        retentionDays: Int = this.retentionDays,
        mediaLimitMB: Int = this.mediaLimitMB,
    ) {
        this.retentionDays = retentionDays.coerceIn(1, 365)
        this.mediaLimitMB = mediaLimitMB.coerceIn(32, 4096)
    }

    fun registerExtraCache(hook: ExtraCacheHook) {
        extraHooks[hook.id] = hook
    }

    fun registerExtraCache(
        id: String,
        sizeProvider: () -> Long = { 0L },
        clearMemory: () -> Unit = {},
        trimMemory: ((Int) -> Unit)? = null,
        clearAll: suspend () -> Unit = {},
    ) {
        registerExtraCache(
            object : ExtraCacheHook {
                override val id: String = id
                override fun diskUsageBytes(): Long = sizeProvider()
                override fun clearMemory() = clearMemory()
                override fun trimMemory(level: Int) {
                    if (trimMemory != null) {
                        trimMemory(level)
                    } else if (classifyTrimMemoryAction(level) == TrimAction.FULL) {
                        clearMemory()
                    }
                }
                override suspend fun clearAll() = clearAll()
            }
        )
    }

    fun unregisterExtraCache(id: String) {
        extraHooks.remove(id)
    }

    fun stableHash(raw: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8))
        val sb = StringBuilder(24)
        for (i in 0 until 12) {
            sb.append("%02x".format(digest[i]))
        }
        return sb.toString()
    }

    private fun sessionKey(deviceId: String, threadId: String) = "$deviceId|$threadId"

    private fun deviceDir(deviceId: String): File? =
        rootDir?.let { File(it, stableHash(deviceId)) }

    private fun sessionsDir(deviceId: String): File? =
        deviceDir(deviceId)?.let { File(it, "sessions") }

    private fun sessionFile(deviceId: String, threadId: String): File? =
        sessionsDir(deviceId)?.let { File(it, "${stableHash(threadId)}.json") }

    private fun mediaDir(deviceId: String): File? =
        deviceDir(deviceId)?.let { File(it, "media") }

    private fun mediaFile(deviceId: String, cacheKey: String): File? =
        mediaDir(deviceId)?.let { File(it, "${stableHash(cacheKey)}.bin") }

    // --- L1 + L2 Session Cache ---

    fun loadSessionMemory(deviceId: String, threadId: String): Obj? {
        if (deviceId.isBlank() || threadId.isBlank()) return null
        val key = sessionKey(deviceId, threadId)
        synchronized(lock) {
            return pendingWrites[key]?.third ?: memSessions[key]
        }
    }

    suspend fun loadSession(deviceId: String, threadId: String): Obj? {
        loadSessionMemory(deviceId, threadId)?.let { return it }
        if (deviceId.isBlank() || threadId.isBlank()) return null
        val file = sessionFile(deviceId, threadId) ?: return null
        val key = sessionKey(deviceId, threadId)
        return withContext(Dispatchers.IO) {
            if (!file.isFile) return@withContext null
            val cutoff = System.currentTimeMillis() - retentionMillis
            if (file.lastModified() < cutoff) {
                runCatching { file.delete() }
                return@withContext null
            }
            val parsed =
                runCatching {
                        val text = file.readText(Charsets.UTF_8)
                        Json.parseToJsonElement(text).jsonObject
                    }
                    .getOrNull() ?: return@withContext null
            synchronized(lock) { memSessions[key] = parsed }
            parsed
        }
    }

    fun saveSession(deviceId: String, threadId: String, payload: Obj, isStreaming: Boolean = false) {
        if (deviceId.isBlank() || threadId.isBlank()) return
        val key = sessionKey(deviceId, threadId)
        synchronized(lock) {
            memSessions[key] = payload
            pendingWrites[key] = Triple(deviceId, threadId, payload)
            val existing = pendingTimers[key]
            val shouldSchedule =
                when {
                    existing == null -> true
                    existing.isStreaming && !isStreaming -> {
                        existing.job.cancel()
                        pendingTimers.remove(key)
                        true
                    }
                    else -> false
                }
            if (shouldSchedule) {
                val delayMs = if (isStreaming) STREAMING_WRITE_DELAY_MS else IDLE_WRITE_DELAY_MS
                val job =
                    ioScope.launch {
                        delay(delayMs)
                        writePendingSession(key)
                    }
                pendingTimers[key] = PendingTimer(job, isStreaming)
            }
        }
    }

    fun flushPendingWrites() {
        val batch = takePendingWritesLocked()
        if (batch.isEmpty()) return
        ioScope.launch {
            batch.forEach { (devId, threadId, payload) ->
                writeSessionOnIo(devId, threadId, payload)
            }
        }
    }

    suspend fun flushPendingWritesNow() {
        val batch = takePendingWritesLocked()
        if (batch.isEmpty()) return
        withContext(Dispatchers.IO) {
            batch.forEach { (devId, threadId, payload) ->
                writeSessionOnIo(devId, threadId, payload)
            }
        }
    }

    private fun takePendingWritesLocked(): List<Triple<String, String, Obj>> =
        synchronized(lock) {
            val out = pendingWrites.values.toList()
            pendingWrites.clear()
            pendingTimers.values.forEach { it.job.cancel() }
            pendingTimers.clear()
            out
        }

    private fun writePendingSession(key: String) {
        val entry =
            synchronized(lock) {
                pendingTimers.remove(key)
                pendingWrites.remove(key)
            } ?: return
        writeSessionOnIo(entry.first, entry.second, entry.third)
    }

    private fun writeSessionOnIo(deviceId: String, threadId: String, payload: Obj) {
        val dir = sessionsDir(deviceId) ?: return
        val target = sessionFile(deviceId, threadId) ?: return
        val data = payload.toString().toByteArray(Charsets.UTF_8)
        val digest = sha256Hex(data)
        val pathKey = target.absolutePath
        synchronized(lock) {
            if (lastFileDigests[pathKey] == digest && target.isFile) return
        }
        if (!writeAtomic(dir, target, data)) return
        val now = System.currentTimeMillis()
        val shouldPrune =
            synchronized(lock) {
                lastFileDigests[pathKey] = digest
                if (now - lastSessionPruneMs >= PRUNE_MIN_INTERVAL_MS) {
                    lastSessionPruneMs = now
                    true
                } else false
            }
        if (shouldPrune) pruneDeviceSessions(dir)
    }

    fun clearThread(deviceId: String, threadId: String) {
        if (deviceId.isBlank() || threadId.isBlank()) return
        val key = sessionKey(deviceId, threadId)
        val target = sessionFile(deviceId, threadId)
        synchronized(lock) {
            memSessions.remove(key)
            pendingWrites.remove(key)
            pendingTimers.remove(key)?.job?.cancel()
            target?.absolutePath?.let { lastFileDigests.remove(it) }
        }
        if (target != null) {
            ioScope.launch { runCatching { target.delete() } }
        }
    }

    fun clearDevice(deviceId: String) {
        if (deviceId.isBlank()) return
        val prefix = "$deviceId|"
        val dir = deviceDir(deviceId)
        val dirPrefix = dir?.absolutePath.orEmpty()
        synchronized(lock) {
            memSessions.keys.removeAll { it.startsWith(prefix) }
            pendingWrites.keys.removeAll { it.startsWith(prefix) }
            val timerIt = pendingTimers.entries.iterator()
            while (timerIt.hasNext()) {
                val e = timerIt.next()
                if (e.key.startsWith(prefix)) {
                    e.value.job.cancel()
                    timerIt.remove()
                }
            }
            if (dirPrefix.isNotEmpty()) {
                lastFileDigests.keys.removeAll { it.startsWith(dirPrefix) }
                lastMediaTouchedMs.keys.removeAll { it.startsWith(dirPrefix) }
            }
        }
        if (dir != null) {
            ioScope.launch { runCatching { dir.deleteRecursively() } }
        }
    }

    // --- L2 Media Disk Cache ---

    fun readMediaSync(deviceId: String, cacheKey: String): ByteArray? {
        if (deviceId.isBlank() || cacheKey.isBlank()) return null
        val file = mediaFile(deviceId, cacheKey) ?: return null
        if (!file.isFile) return null
        val now = System.currentTimeMillis()
        if (file.lastModified() < now - retentionMillis) {
            runCatching { file.delete() }
            return null
        }
        val bytes = runCatching { file.readBytes() }.getOrNull()?.takeIf { it.isNotEmpty() } ?: return null
        val pathKey = file.absolutePath
        val shouldTouch =
            synchronized(lock) {
                val prev = lastMediaTouchedMs[pathKey]
                if (prev == null || now - prev >= MEDIA_TOUCH_MIN_INTERVAL_MS) {
                    lastMediaTouchedMs[pathKey] = now
                    true
                } else false
            }
        if (shouldTouch) {
            ioScope.launch { runCatching { file.setLastModified(now) } }
        }
        return bytes
    }

    suspend fun readMedia(deviceId: String, cacheKey: String): ByteArray? =
        withContext(Dispatchers.IO) { readMediaSync(deviceId, cacheKey) }

    fun storeMedia(deviceId: String, cacheKey: String, data: ByteArray) {
        if (deviceId.isBlank() || cacheKey.isBlank() || data.isEmpty() || data.size > MAX_MEDIA_ITEM_BYTES) {
            return
        }
        ioScope.launch { writeMediaOnIo(deviceId, cacheKey, data) }
    }

    suspend fun storeMediaNow(deviceId: String, cacheKey: String, data: ByteArray) {
        if (deviceId.isBlank() || cacheKey.isBlank() || data.isEmpty() || data.size > MAX_MEDIA_ITEM_BYTES) {
            return
        }
        withContext(Dispatchers.IO) { writeMediaOnIo(deviceId, cacheKey, data) }
    }

    private fun writeMediaOnIo(deviceId: String, cacheKey: String, data: ByteArray) {
        val dir = mediaDir(deviceId) ?: return
        val file = mediaFile(deviceId, cacheKey) ?: return
        if (!writeAtomic(dir, file, data)) return
        val now = System.currentTimeMillis()
        val shouldPrune =
            synchronized(lock) {
                lastMediaTouchedMs[file.absolutePath] = now
                if (now - lastMediaPruneMs >= MEDIA_PRUNE_MIN_INTERVAL_MS) {
                    lastMediaPruneMs = now
                    true
                } else false
            }
        if (shouldPrune) pruneDeviceMedia(dir)
    }

    // --- Memory & Disk Lifecycle ---

    internal fun memSessionCountForTest(): Int = synchronized(lock) { memSessions.size }

    fun clearMemoryOnly() {
        synchronized(lock) { memSessions.clear() }
        extraHooks.values.forEach { hook -> runCatching { hook.clearMemory() } }
    }

    fun onTrimMemory(level: Int) {
        when (classifyTrimMemoryAction(level)) {
            TrimAction.FULL -> synchronized(lock) { memSessions.clear() }
            TrimAction.HALF ->
                synchronized(lock) {
                    val toEvict = memSessions.size / 2
                    if (toEvict > 0) {
                        val it = memSessions.entries.iterator()
                        var removed = 0
                        while (it.hasNext() && removed < toEvict) {
                            it.next()
                            it.remove()
                            removed++
                        }
                    }
                }
            TrimAction.NONE -> Unit
        }
        extraHooks.values.forEach { hook -> runCatching { hook.trimMemory(level) } }
    }

    suspend fun pruneAllDevices() {
        val dir = rootDir ?: return
        withContext(Dispatchers.IO) {
            val deviceDirs = dir.listFiles()?.filter { it.isDirectory }.orEmpty()
            for (devDir in deviceDirs) {
                val sess = File(devDir, "sessions")
                if (sess.isDirectory) pruneDeviceSessions(sess)
                val med = File(devDir, "media")
                if (med.isDirectory) pruneDeviceMedia(med)
            }
            val now = System.currentTimeMillis()
            synchronized(lock) {
                lastSessionPruneMs = now
                lastMediaPruneMs = now
            }
        }
    }

    suspend fun totalDiskUsageBytes(): Long =
        withContext(Dispatchers.IO) {
            var total = 0L
            rootDir?.let { total += directorySizeBytes(it) }
            for (hook in extraHooks.values) {
                total += runCatching { hook.diskUsageBytes().coerceAtLeast(0L) }.getOrDefault(0L)
            }
            total
        }

    suspend fun clearAllLocalCaches() {
        resetStateLocked()
        val dir = rootDir
        withContext(Dispatchers.IO) {
            if (dir != null) {
                runCatching { dir.deleteRecursively() }
                runCatching { dir.mkdirs() }
            }
        }
        for (hook in extraHooks.values) {
            runCatching { hook.clearMemory() }
            runCatching { hook.clearAll() }
        }
    }

    private fun resetStateLocked() {
        synchronized(lock) {
            memSessions.clear()
            pendingWrites.clear()
            pendingTimers.values.forEach { it.job.cancel() }
            pendingTimers.clear()
            lastFileDigests.clear()
            lastMediaTouchedMs.clear()
            lastSessionPruneMs = 0L
            lastMediaPruneMs = 0L
        }
    }

    private fun pruneDeviceSessions(dir: File) {
        val files = dir.listFiles()?.filter { it.isFile && it.name.endsWith(".json") }.orEmpty()
        if (files.isEmpty()) return
        val cutoff = System.currentTimeMillis() - retentionMillis
        val alive = ArrayList<File>(files.size)
        var totalBytes = 0L
        val removed = ArrayList<String>()
        for (f in files) {
            if (f.lastModified() < cutoff) {
                if (runCatching { f.delete() }.getOrDefault(false)) removed.add(f.absolutePath)
            } else {
                alive.add(f)
                totalBytes += f.length().coerceAtLeast(0L)
            }
        }
        if (alive.size > MAX_DISK_SESSIONS_PER_DEVICE || totalBytes > MAX_DISK_BYTES_PER_DEVICE) {
            alive.sortBy { it.lastModified() }
            var count = alive.size
            for (stale in alive) {
                if (count <= MAX_DISK_SESSIONS_PER_DEVICE && totalBytes <= MAX_DISK_BYTES_PER_DEVICE) {
                    break
                }
                val len = stale.length().coerceAtLeast(0L)
                if (runCatching { stale.delete() }.getOrDefault(false)) {
                    removed.add(stale.absolutePath)
                    count--
                    totalBytes -= len
                }
            }
        }
        if (removed.isNotEmpty()) {
            synchronized(lock) { removed.forEach { lastFileDigests.remove(it) } }
        }
    }

    private fun pruneDeviceMedia(dir: File) {
        val files = dir.listFiles()?.filter { it.isFile }.orEmpty()
        if (files.isEmpty()) return
        val cutoff = System.currentTimeMillis() - retentionMillis
        val limit = mediaLimitBytes
        val alive = ArrayList<File>(files.size)
        var totalBytes = 0L
        val removed = ArrayList<String>()
        for (f in files) {
            if (f.lastModified() < cutoff) {
                if (runCatching { f.delete() }.getOrDefault(false)) removed.add(f.absolutePath)
            } else {
                alive.add(f)
                totalBytes += f.length().coerceAtLeast(0L)
            }
        }
        if (totalBytes > limit) {
            alive.sortBy { it.lastModified() }
            for (stale in alive) {
                if (totalBytes <= limit) break
                val len = stale.length().coerceAtLeast(0L)
                if (runCatching { stale.delete() }.getOrDefault(false)) {
                    removed.add(stale.absolutePath)
                    totalBytes -= len
                }
            }
        }
        if (removed.isNotEmpty()) {
            synchronized(lock) { removed.forEach { lastMediaTouchedMs.remove(it) } }
        }
    }

    private fun directorySizeBytes(dir: File): Long {
        if (!dir.exists()) return 0L
        var sum = 0L
        dir.walkTopDown().forEach { f ->
            if (f.isFile) sum += f.length().coerceAtLeast(0L)
        }
        return sum
    }

    private fun writeAtomic(dir: File, target: File, data: ByteArray): Boolean =
        runCatching {
                if (!dir.exists()) dir.mkdirs()
                val tmp = File(dir, "${target.name}.tmp.${System.nanoTime()}")
                tmp.writeBytes(data)
                if (!tmp.renameTo(target)) {
                    target.writeBytes(data)
                    tmp.delete()
                }
                true
            }
            .getOrDefault(false)

    private fun sha256Hex(data: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
}
