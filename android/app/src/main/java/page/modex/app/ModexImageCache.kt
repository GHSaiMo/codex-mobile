package page.modex.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.LruCache
import android.widget.Toast
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/**
 * Two-tier image cache + in-flight request coalescer + MediaStore / FileProvider image export utilities.
 *
 * - L1: Bounded in-memory `LruCache<String, Bitmap>` (24 MiB), automatically registered with `ModexCache`
 *   so memory trim / clear-cache evicts L1 cleanly.
 * - L2: Delegates persistent byte caching to `ModexCache.readMedia` / `ModexCache.storeMedia`
 *   (obeying user retention days and media size cap).
 */
object ModexImageCache {
    private const val L1_MAX_BYTES = 24 * 1024 * 1024
    private const val MAX_SHARED_IMAGES = 12

    private val registered = AtomicBoolean(false)
    private val decodeSlots = Semaphore(3)

    private val l1 =
        object : LruCache<String, Bitmap>(L1_MAX_BYTES) {
            override fun sizeOf(key: String, value: Bitmap): Int =
                value.allocationByteCount.coerceAtLeast(1)
        }

    private val inFlight = ConcurrentHashMap<String, CompletableDeferred<Bitmap?>>()

    fun init() {
        ensureRegistered()
    }

    private fun ensureRegistered() {
        if (registered.compareAndSet(false, true)) {
            ModexCache.registerExtraCache(
                id = "modex_image_l1",
                sizeProvider = { 0L }, // Disk bytes are accounted inside ModexCache media/
                clearMemory = { clearMemory() },
                trimMemory = { level -> trimMemory(level) },
                clearAll = { clearMemory() },
            )
        }
    }

    fun cacheKey(deviceId: String, doc: Document, size: String?): String {
        val srcKey =
            doc.source?.let { "src:${it.str("sourceKey")}:${it.str("index")}" }
                ?: "doc:${doc.path}"
        return "$deviceId|${doc.turn}|${doc.item}|$srcKey|${size ?: "full"}"
    }

    fun peekMemory(key: String): Bitmap? = l1.get(key)?.takeIf { !it.isRecycled }

    fun putMemory(key: String, bitmap: Bitmap) {
        ensureRegistered()
        if (!bitmap.isRecycled) l1.put(key, bitmap)
    }

    fun clearMemory() {
        l1.evictAll()
    }

    fun trimMemory(level: Int) {
        when (ModexCache.classifyTrimMemoryAction(level)) {
            ModexCache.TrimAction.FULL -> l1.evictAll()
            ModexCache.TrimAction.HALF -> l1.trimToSize(L1_MAX_BYTES / 2)
            ModexCache.TrimAction.NONE -> Unit
        }
    }

    /**
     * Loads a bitmap with L1 -> L2 (`ModexCache` media) -> coalesced network fetch (`fetcher`).
     * Archived threads pass `persistDisk = false` so archived media is not cached to disk.
     */
    suspend fun getOrLoad(
        deviceId: String,
        cacheKey: String,
        maxDimension: Int,
        persistDisk: Boolean = true,
        fetcher: suspend () -> ByteArray,
    ): Bitmap? {
        ensureRegistered()
        peekMemory(cacheKey)?.let { return it }

        val created = CompletableDeferred<Bitmap?>()
        while (true) {
            val existing = inFlight.putIfAbsent(cacheKey, created) ?: break
            try {
                return existing.await()
            } catch (ce: CancellationException) {
                // A restarted tile may still be waiting on the previous tile's
                // cancelled request. Only a live caller can take over loading.
                currentCoroutineContext().ensureActive()
                if (!existing.isCancelled) throw ce
                inFlight.remove(cacheKey, existing)
            }
        }

        return try {
            val loaded =
                run {
                    if (persistDisk) {
                        val diskBytes = ModexCache.readMedia(deviceId, cacheKey)
                        if (diskBytes != null) {
                            val decoded = decodeBounded(diskBytes, maxDimension)
                            if (decoded != null) {
                                putMemory(cacheKey, decoded)
                                return@run decoded
                            }
                        }
                    }
                    val bytes = fetcher()
                    if (bytes.isEmpty()) return@run null
                    if (persistDisk) {
                        ModexCache.storeMedia(deviceId, cacheKey, bytes)
                    }
                    val decoded = decodeBounded(bytes, maxDimension)
                    if (decoded != null) putMemory(cacheKey, decoded)
                    decoded
                }
            created.complete(loaded)
            loaded
        } catch (ce: CancellationException) {
            created.cancel(ce)
            throw ce
        } catch (t: Throwable) {
            created.complete(null)
            throw t
        } finally {
            inFlight.remove(cacheKey, created)
        }
    }

    suspend fun decodeBounded(bytes: ByteArray, maxDimension: Int): Bitmap? =
        decodeSlots.withPermit {
            withContext(Dispatchers.Default) {
                runCatching {
                        boundedBitmap(
                            ImageDecoder.createSource(ByteBuffer.wrap(bytes)),
                            maxDimension,
                        )
                    }
                    .getOrNull()
            }
        }

    /** Creates a temporary FileProvider Uri inside `cacheDir/camera/` (declared in `res/xml/share.xml`). */
    fun createCameraCaptureUri(context: Context): Uri {
        val dir = File(context.cacheDir, "camera").apply { mkdirs() }
        // Keep camera cache clean
        dir.listFiles()
            ?.filter { it.isFile && System.currentTimeMillis() - it.lastModified() > 3_600_000L }
            ?.forEach { runCatching { it.delete() } }
        val file = File(dir, "capture_${UUID.randomUUID()}.jpg")
        return FileProvider.getUriForFile(context, "${context.packageName}.exports", file)
    }

    /** Saves a Bitmap directly into the Android system gallery via MediaStore (`Pictures/Modex`). */
    suspend fun saveBitmapToGallery(context: Context, bitmap: Bitmap?, prefix: String = "Modex"): Boolean {
        if (bitmap == null || bitmap.isRecycled) {
            toast(context, "图片未就绪，无法保存".loc)
            return false
        }
        return withContext(Dispatchers.IO) {
            var insertedUri: Uri? = null
            try {
                val filename = "${prefix}_${System.currentTimeMillis()}.png"
                val fos =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val resolver = context.contentResolver
                        val values =
                            ContentValues().apply {
                                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                                put(MediaStore.MediaColumns.MIME_TYPE, "image/png")
                                put(
                                    MediaStore.MediaColumns.RELATIVE_PATH,
                                    Environment.DIRECTORY_PICTURES + "/Modex",
                                )
                                put(MediaStore.MediaColumns.IS_PENDING, 1)
                            }
                        val uri =
                            resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                                ?: throw IOException("Failed to create gallery entry")
                        insertedUri = uri
                        resolver.openOutputStream(uri)
                            ?: throw IOException("Failed to open gallery output stream")
                    } else {
                        @Suppress("DEPRECATION")
                        val dir =
                            File(
                                Environment.getExternalStoragePublicDirectory(
                                    Environment.DIRECTORY_PICTURES
                                ),
                                "Modex",
                            ).apply { mkdirs() }
                        FileOutputStream(File(dir, filename))
                    }
                val ok = fos.use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
                if (!ok) throw IOException("PNG encode failed")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && insertedUri != null) {
                    val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                    context.contentResolver.update(insertedUri, done, null, null)
                    insertedUri = null
                }
                toast(context, "已保存到相册".loc)
                true
            } catch (ce: CancellationException) {
                insertedUri?.let { uri -> runCatching { context.contentResolver.delete(uri, null, null) } }
                throw ce
            } catch (_: Exception) {
                insertedUri?.let { uri -> runCatching { context.contentResolver.delete(uri, null, null) } }
                toast(context, "保存失败，请检查存储权限与剩余空间".loc)
                false
            }
        }
    }

    private suspend fun writeTempPngForProvider(context: Context, bitmap: Bitmap): Uri =
        withContext(Dispatchers.IO) {
            val dir = File(context.cacheDir, "exports").apply { mkdirs() }
            val file = File(dir, "share_${System.currentTimeMillis()}_${UUID.randomUUID().toString().take(6)}.png")
            FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            val old =
                dir.listFiles { f -> f.isFile && f.name.startsWith("share_") && f.name.endsWith(".png") }
            if (old != null && old.size > MAX_SHARED_IMAGES) {
                old.sortedByDescending { it.lastModified() }
                    .drop(MAX_SHARED_IMAGES)
                    .forEach { f -> if (f != file) runCatching { f.delete() } }
            }
            FileProvider.getUriForFile(context, "${context.packageName}.exports", file)
        }

    suspend fun shareBitmap(context: Context, bitmap: Bitmap?, title: String = "分享图片".loc) {
        if (bitmap == null || bitmap.isRecycled) {
            toast(context, "图片未就绪，无法分享".loc)
            return
        }
        try {
            val uri = writeTempPngForProvider(context, bitmap)
            val intent =
                Intent(Intent.ACTION_SEND).apply {
                    type = "image/png"
                    clipData = ClipData.newRawUri("Modex.png", uri)
                    putExtra(Intent.EXTRA_STREAM, uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            withContext(Dispatchers.Main) {
                context.startActivity(
                    Intent.createChooser(intent, title).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Exception) {
            toast(context, "图片分享失败".loc)
        }
    }

    suspend fun copyBitmapToClipboard(context: Context, bitmap: Bitmap?) {
        if (bitmap == null || bitmap.isRecycled) {
            toast(context, "图片未就绪，无法复制".loc)
            return
        }
        try {
            val uri = writeTempPngForProvider(context, bitmap)
            withContext(Dispatchers.Main) {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newUri(context.contentResolver, "Modex Image", uri))
                Toast.makeText(context, "已复制图片".loc, Toast.LENGTH_SHORT).show()
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Exception) {
            toast(context, "复制图片失败".loc)
        }
    }

    private suspend fun toast(context: Context, msg: String) {
        withContext(Dispatchers.Main) {
            Toast.makeText(context, msg, Toast.LENGTH_SHORT).show()
        }
    }
}
