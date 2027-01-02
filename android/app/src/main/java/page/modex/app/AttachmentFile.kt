// Adapted from Multigravity's AttachmentFile, AttachmentRules, AttachmentFileChip, and WeChatChatArchiveSheet.
// See assets/Multigravity-LICENSE.txt.
package page.modex.app

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.widget.Toast
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Article
import androidx.compose.material.icons.automirrored.rounded.InsertDriveFile
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

enum class UploadState {
    PENDING,
    UPLOADING,
    DONE,
    FAILED,
}

data class AttachmentFile(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val size: Long,
    val localPath: String,
    val state: UploadState = UploadState.PENDING,
    val progress: Float = 0f,
    val attachmentId: String? = null,
    val line: String? = null,
    val error: String? = null,
    val estimatedTokens: Long? = null,
    val mimeType: String? = null,
    val sha256: String? = null,
    val gatewayPath: String? = null,
    val kind: String? = null,
) {
    val isUploaded: Boolean
        get() = state == UploadState.DONE && !attachmentId.isNullOrBlank()
}

data class UploadedAttachment(
    val id: String,
    val path: String,
    val name: String,
    val size: Long,
    val mime: String,
    val sha256: String,
    val kind: String,
    val line: String,
    val estimatedTokens: Long? = null,
) {
    companion object {
        fun fromObj(obj: Obj): UploadedAttachment =
            UploadedAttachment(
                id = obj.str("id"),
                path = obj.str("path"),
                name = obj.str("name"),
                size = obj.int("size") ?: 0L,
                mime = obj.str("mime"),
                sha256 = obj.str("sha256"),
                kind = obj.str("kind"),
                line = obj.str("line"),
                estimatedTokens = obj.int("estimatedTokens"),
            )
    }
}

data class ParsedAttachmentFile(
    val path: String,
    val attachmentId: String?,
    val name: String,
    val ext: String,
    val sizeLabel: String,
)

data class ParsedAttachmentBlock(
    val body: String,
    val files: List<ParsedAttachmentFile>,
)

data class WeChatZipFileInfo(
    val path: String,
    val name: String,
    val size: Long,
)

data class WeChatChatMessage(
    val id: Int,
    val sender: String,
    val senderInitial: String,
    val colorIndex: Int,
    val timestamp: String,
    val displayTime: String,
    val kind: String,
    val text: String,
    val mediaEntry: String? = null,
    val mediaName: String? = null,
    val mediaSize: Long? = null,
    val durationLabel: String? = null,
)

data class WeChatChatArchive(
    val isWeChatArchive: Boolean,
    val title: String,
    val dateRange: String,
    val isMultiDay: Boolean,
    val fileName: String,
    val messageCount: Int,
    val rawText: String?,
    val messages: List<WeChatChatMessage>,
    val entries: List<WeChatZipFileInfo>,
) {
    companion object {
        fun fromObj(obj: Obj): WeChatChatArchive {
            val msgs =
                obj["messages"].rows().mapIndexed { idx, row ->
                    WeChatChatMessage(
                        id = row.int("id")?.toInt() ?: (idx + 1),
                        sender = row.str("sender"),
                        senderInitial = row.str("sender_initial").ifBlank { row.str("sender").take(1) },
                        colorIndex = row.int("color_index")?.toInt() ?: 0,
                        timestamp = row.str("timestamp"),
                        displayTime = row.str("display_time").ifBlank { row.str("timestamp") },
                        kind = row.str("kind").ifBlank { "text" },
                        text = row.str("text"),
                        mediaEntry = row.str("media_entry").ifBlank { null },
                        mediaName = row.str("media_name").ifBlank { null },
                        mediaSize = row.int("media_size"),
                        durationLabel = row.str("duration_label").ifBlank { null },
                    )
                }
            val files =
                obj["entries"].rows().map { row ->
                    WeChatZipFileInfo(
                        path = row.str("path"),
                        name = row.str("name").ifBlank { row.str("path").substringAfterLast('/') },
                        size = row.int("size") ?: 0L,
                    )
                }
            return WeChatChatArchive(
                isWeChatArchive = obj.flag("is_wechat_archive"),
                title = obj.str("title"),
                dateRange = obj.str("date_range"),
                isMultiDay = obj.flag("is_multi_day"),
                fileName = obj.str("file_name"),
                messageCount = obj.int("message_count")?.toInt() ?: msgs.size,
                rawText = obj.str("raw_text").ifBlank { null },
                messages = msgs,
                entries = files,
            )
        }
    }
}

/** Client-side mirror of Go `host/cmd/cmgateway/attachments.go`. */
object AttachmentRules {
    const val DEFAULT_MAX_UPLOAD_MB = 200
    const val MIN_MAX_UPLOAD_MB = 10
    const val MAX_CONFIGURABLE_UPLOAD_MB = 4096
    const val DEFAULT_RELAY_MAX_UPLOAD_MB = 64
    const val MIN_RELAY_MAX_UPLOAD_MB = 10
    const val MAX_CUSTOM_RELAY_MAX_UPLOAD_MB = 256
    const val MAX_RELAY_FILE_BYTES = 64L * 1024L * 1024L
    const val MAX_FILES_PER_MESSAGE = 24
    const val MAX_TOTAL_BYTES = 100L * 1024L * 1024L
    const val MAX_MEDIA_TOTAL_BYTES = 400L * 1024L * 1024L

    const val BLOCK_HEADER = "📎 附件（已上传到本机，可直接读取）："

    private val KNOWN_BLOCK_HEADERS =
        listOf(
            BLOCK_HEADER,
            "📎 附件（已上傳至本機，可直接讀取）：",
            "📎 Attachments (uploaded locally, ready to read):",
            "📎 添付ファイル（ローカルにアップロード済み・読み取り可能）：",
        )

    private val STRUCTURAL_HEADER_REGEX =
        Regex(
            """^(📎 [^\r\n]{2,120}[:：])\r?\n-\s+.+?\s+\([^,()]*,\s*[^()]+\)\s*$""",
            setOf(RegexOption.MULTILINE),
        )

    private val LINE_REGEX = Regex("""^- (.+) \(([^,()]*), ([^()]+)\)$""")

    val IMAGE_EXTENSIONS =
        setOf("jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff", "tif")

    private val LARGE_MEDIA_EXTENSIONS =
        setOf(
            "mp3", "m4a", "wav", "aac", "flac", "ogg", "oga", "opus", "aif", "aiff", "wma", "amr",
            "mp4", "mov", "m4v", "webm", "mkv", "avi", "flv", "wmv", "3gp",
        )

    private val SAFE_ATTACHMENT_ID_REGEX = Regex("^[A-Za-z0-9._-]{1,128}$")

    private val BLOCKED_INSTALLER_EXTENSIONS =
        setOf("apk", "apks", "apkm", "xapk", "aab", "apex")

    private val BLOCKED_INSTALLER_MIME_TYPES =
        setOf(
            "application/vnd.android.package-archive",
            "application/vnd.android.apks",
            "application/x-android-package-archive",
        )

    internal fun isValidAttachmentId(raw: String?): Boolean {
        val clean = raw?.trim().orEmpty()
        if (clean.isEmpty() || ".." in clean) return false
        return SAFE_ATTACHMENT_ID_REGEX.matches(clean)
    }

    internal fun requireValidAttachmentId(raw: String?): String {
        val clean = raw?.trim().orEmpty()
        if (!isValidAttachmentId(clean)) fail(Fault.REJECTED)
        return clean
    }

    internal fun isBlockedExternalViewFile(fileName: String, resolvedMime: String?): Boolean {
        val ext = fileName.trim().substringAfterLast('.', "").lowercase(Locale.ROOT)
        if (ext in BLOCKED_INSTALLER_EXTENSIONS) return true
        val normalizedMime =
            resolvedMime?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT).orEmpty()
        return normalizedMime in BLOCKED_INSTALLER_MIME_TYPES
    }

    internal fun safeExternalMimeType(fileName: String, resolvedMime: String?): String {
        if (isBlockedExternalViewFile(fileName, resolvedMime)) {
            return "application/octet-stream"
        }
        return resolvedMime?.trim()?.takeIf { it.isNotEmpty() } ?: "application/octet-stream"
    }

    internal fun resolveSafePreviewFile(
        previewDir: File,
        attachmentId: String,
        rawFileName: String,
    ): File? {
        val prefix =
            attachmentId
                .filter { it.isLetterOrDigit() || it == '_' || it == '-' }
                .take(8)
                .ifEmpty { "att" }
        val baseName = rawFileName.substringAfterLast('/').substringAfterLast('\\')
        val clean =
            ShareInbox.sanitizeSharedFileName(baseName)
                .replace("..", "_")
                .trim('.', ' ')
                .ifEmpty { "file" }
        val candidate = File(previewDir, "$prefix-$clean")
        return runCatching {
            if (candidate.canonicalFile.parentFile == previewDir.canonicalFile) candidate else null
        }.getOrNull()
    }

    internal fun decodePreviewTextIfSafe(bytes: ByteArray, maxBytes: Int = 512 * 1024): String? {
        if (bytes.size > maxBytes) return null
        for (b in bytes) {
            if (b == 0.toByte()) return null
        }
        return bytes.decodeToString()
    }

    @Volatile var configuredMaxUploadMB: Int = DEFAULT_MAX_UPLOAD_MB
        private set

    @Volatile var configuredRelayMaxUploadMB: Int = DEFAULT_RELAY_MAX_UPLOAD_MB
        private set

    val configuredMaxUploadBytes: Long
        get() = configuredMaxUploadMB.toLong() * 1024L * 1024L

    val configuredRelayMaxUploadBytes: Long
        get() = configuredRelayMaxUploadMB.toLong() * 1024L * 1024L

    fun setConfiguredMaxUploadMB(mb: Int?) {
        if (mb == null || mb < MIN_MAX_UPLOAD_MB) return
        configuredMaxUploadMB = mb.coerceIn(MIN_MAX_UPLOAD_MB, MAX_CONFIGURABLE_UPLOAD_MB)
    }

    fun normalizeRelayMaxUploadMB(mb: Int?, officialHost: Boolean = false): Int {
        if (mb == null || mb <= 0) return DEFAULT_RELAY_MAX_UPLOAD_MB
        val upper = if (officialHost) DEFAULT_RELAY_MAX_UPLOAD_MB else MAX_CUSTOM_RELAY_MAX_UPLOAD_MB
        return mb.coerceIn(MIN_RELAY_MAX_UPLOAD_MB, upper)
    }

    fun setConfiguredRelayMaxUploadMB(mb: Int?, officialHost: Boolean = false): Int {
        val norm = normalizeRelayMaxUploadMB(mb, officialHost)
        configuredRelayMaxUploadMB = norm
        return norm
    }

    fun maxFileBytes(isRelay: Boolean): Long {
        val directCap = configuredMaxUploadBytes
        return if (isRelay) minOf(directCap, configuredRelayMaxUploadBytes) else directCap
    }

    fun isImageName(name: String): Boolean =
        name.substringAfterLast('.', "").lowercase(Locale.ROOT) in IMAGE_EXTENSIONS

    fun isLargeMediaName(name: String): Boolean =
        name.substringAfterLast('.', "").lowercase(Locale.ROOT) in LARGE_MEDIA_EXTENSIONS

    fun isZipName(name: String): Boolean =
        name.substringAfterLast('.', "").lowercase(Locale.ROOT) == "zip"

    fun isWeChatChatArchive(name: String): Boolean {
        val base = name.substringAfterLast('/').substringAfterLast('\\').trim()
        if (base.isEmpty()) return false
        return base.startsWith("聊天记录") && base.lowercase(Locale.ROOT).endsWith(".zip")
    }

    fun localizedBlockHeader(): String = BLOCK_HEADER.loc

    fun validate(
        name: String,
        size: Long,
        existing: List<AttachmentFile>,
        isRelay: Boolean = false,
    ): String? {
        if (name.trim().isEmpty()) return "文件名无效".loc
        if (size <= 0L) return "文件为空：%s".loc(name)
        if (existing.size >= MAX_FILES_PER_MESSAGE) {
            return "一条消息最多附带 %d 个文件".loc(MAX_FILES_PER_MESSAGE)
        }
        val directCap = configuredMaxUploadBytes
        val fileCap = maxFileBytes(isRelay)
        val relayCapped = isRelay && directCap > fileCap
        if (size > fileCap) {
            val capMB = fileCap / 1024L / 1024L
            return if (relayCapped) {
                "当前通过中继连接，单文件上限 %1\$dMB（局域网直连最高 %2\$dMB）：%3\$s".loc(
                    capMB,
                    configuredMaxUploadMB,
                    name,
                )
            } else {
                "文件超过 %1\$dMB：%2\$s".loc(capMB, name)
            }
        }
        val hasMedia = isLargeMediaName(name) || existing.any { isLargeMediaName(it.name) }
        val totalCap = maxOf(if (hasMedia) MAX_MEDIA_TOTAL_BYTES else MAX_TOTAL_BYTES, directCap * 2L)
        val existingBytes = existing.sumOf { it.size }
        if (existingBytes + size > totalCap) {
            return "附件总大小超过 %dMB".loc(totalCap / 1024L / 1024L)
        }
        return null
    }

    fun parseBlock(text: String): ParsedAttachmentBlock {
        if (!text.contains("📎")) return ParsedAttachmentBlock(text, emptyList())
        var bestStart = -1
        var bestEnd = -1
        for (header in listOf(localizedBlockHeader()) + KNOWN_BLOCK_HEADERS) {
            val idx = text.lastIndexOf(header)
            if (idx >= 0 && idx > bestStart) {
                bestStart = idx
                bestEnd = idx + header.length
            }
        }
        STRUCTURAL_HEADER_REGEX.findAll(text).lastOrNull()?.let { match ->
            val group = match.groups[1]
            if (group != null && group.range.first > bestStart) {
                bestStart = group.range.first
                bestEnd = group.range.last + 1
            }
        }
        if (bestStart < 0) return ParsedAttachmentBlock(text, emptyList())

        val tail = text.substring(bestEnd).trim('\r', '\n')
        val files = mutableListOf<ParsedAttachmentFile>()
        for (rawLine in tail.lineSequence()) {
            val line = rawLine.trim()
            val m = LINE_REGEX.matchEntire(line) ?: continue
            val path = m.groupValues[1]
            val ext = m.groupValues[2]
            val rawSize = m.groupValues[3]
            var name = path.substringAfterLast('/').substringAfterLast('\\')
            var extractedId: String? = null
            if (name.length > 17 && name[16] == '-') {
                val prefix = name.substring(0, 16)
                if (prefix.all { it in '0'..'9' || it in 'a'..'f' }) {
                    extractedId = prefix
                    name = name.substring(17)
                }
            }
            val sizeLabel = if (rawSize == "已上传") "已上传".loc else rawSize
            files.add(
                ParsedAttachmentFile(
                    path = path,
                    attachmentId = extractedId,
                    name = name,
                    ext = ext,
                    sizeLabel = sizeLabel,
                )
            )
        }
        if (files.isEmpty()) return ParsedAttachmentBlock(text, emptyList())
        val body = text.substring(0, bestStart).trim()
        return ParsedAttachmentBlock(body = body, files = files)
    }

    fun formatFileSize(bytes: Long): String =
        when {
            bytes >= 1L shl 20 -> String.format(Locale.US, "%.1f MB", bytes / 1_048_576.0)
            bytes >= 1L shl 10 -> "${Math.round(bytes / 1024.0)} KB"
            else -> "$bytes B"
        }

    fun estimateLocalTokens(name: String, size: Long): Long {
        if (size <= 0L) return 0L
        return when (name.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
            "pdf" -> (size / 24L).coerceIn(250L, 500_000L)
            "docx", "doc", "pptx", "ppt", "xlsx", "xls", "xlsm", "odt", "rtf", "epub" ->
                (size / 10L).coerceIn(150L, 500_000L)
            "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "avif" ->
                (size / 1500L).coerceIn(258L, 2048L)
            "mp3", "m4a", "wav", "aac", "ogg", "amr", "flac" ->
                (size / 512L).coerceIn(64L, 200_000L)
            "mp4", "mov", "webm", "mkv" -> (size / 1200L).coerceIn(256L, 300_000L)
            "zip", "tar", "gz", "tgz", "7z", "rar", "exe", "dmg", "apk", "bin" -> 0L
            else -> maxOf(1L, size / 4L)
        }
    }
}

internal object DraftFileCache {
    private const val DIR = "draft_files"

    data class CopiedDraftFile(
        val displayName: String,
        val localFile: File,
        val size: Long,
        val isImage: Boolean,
    )

    private fun root(context: Context): File = File(context.cacheDir, DIR).apply { mkdirs() }

    fun copyFromUri(context: Context, uri: Uri, maxBytes: Long): CopiedDraftFile? {
        val (rawName, _) = queryNameAndSize(context, uri)
        val mime = context.contentResolver.getType(uri).orEmpty()
        val safeName = ShareInbox.sanitizeSharedFileName(rawName)
        val isImage = mime.startsWith("image/") || AttachmentRules.isImageName(safeName)
        val finalName =
            if (
                !isImage &&
                    ShareZipArchiveValidator.isZipMimeType(mime) &&
                    !safeName.lowercase(Locale.ROOT).endsWith(".zip")
            ) {
                "$safeName.zip"
            } else {
                safeName
            }
        val dir = root(context)
        val dst = File(dir, "${UUID.randomUUID().toString().take(8)}-$finalName")
        val contained =
            runCatching { dst.canonicalFile.parentFile == dir.canonicalFile }.getOrDefault(false)
        if (!contained) return null
        return try {
            var total = 0L
            context.contentResolver.openInputStream(uri)?.use { input ->
                dst.outputStream().use { out ->
                    val buf = ByteArray(16 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        total += n
                        if (total > maxBytes) {
                            dst.delete()
                            return CopiedDraftFile(finalName, dst, total, isImage)
                        }
                        out.write(buf, 0, n)
                    }
                }
            } ?: return null
            CopiedDraftFile(finalName, dst, total, isImage)
        } catch (_: Exception) {
            dst.delete()
            null
        }
    }

    fun deleteFile(path: String) {
        if (path.isBlank()) return
        runCatching { File(path).delete() }
    }

    private fun queryNameAndSize(context: Context, uri: Uri): Pair<String, Long> {
        var name: String? = null
        var size = -1L
        runCatching {
            context.contentResolver
                .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
                ?.use { c ->
                    if (c.moveToFirst()) {
                        val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val si = c.getColumnIndex(OpenableColumns.SIZE)
                        if (ni >= 0 && !c.isNull(ni)) name = c.getString(ni)
                        if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
                    }
                }
        }
        val resolved =
            name?.takeIf { it.isNotBlank() }
                ?: uri.lastPathSegment?.substringAfterLast('/')
                ?: "file"
        return resolved to size
    }
}

// --- Composable Attachment UI (Zero Magenta/Purple Palette) ---

@Composable
fun FileTypeBadge(fileName: String, size: Dp = 36.dp) {
    val ext = remember(fileName) { fileName.substringAfterLast('.', "").lowercase(Locale.ROOT) }
    val isWeChat = remember(fileName) { AttachmentRules.isWeChatChatArchive(fileName) }
    val corner = RoundedCornerShape((size.value * 0.24f).coerceAtLeast(8f).dp)

    if (isWeChat) {
        Image(
            painter = painterResource(id = R.drawable.ic_file_wechat),
            contentDescription = "微信聊天记录".loc,
            modifier = Modifier.size(size).clip(corner),
            contentScale = ContentScale.Crop,
        )
        return
    }

    val (icon, tint) = fileTypeVisual(ext)
    Box(
        modifier =
            Modifier.size(size)
                .clip(corner)
                .background(tint.copy(alpha = 0.14f))
                .border(0.6.dp, tint.copy(alpha = 0.28f), corner),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tint,
            modifier = Modifier.size(size * 0.54f),
        )
    }
}

@Composable
private fun fileTypeVisual(ext: String): Pair<ImageVector, Color> =
    when (ext) {
        "pdf" -> RI.PictureAsPdf to paint.red
        "zip", "tar", "gz", "tgz", "7z", "rar" -> RI.FolderZip to paint.amber
        "doc", "docx", "rtf", "pages", "odt" -> RI.Description to paint.blue
        "xls", "xlsx", "xlsm", "csv", "tsv", "numbers" -> RI.TableChart to paint.green
        "ppt", "pptx", "key", "odp" -> RI.Slideshow to paint.orange
        "mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "amr" -> RI.AudioFile to paint.teal
        "mp4", "mov", "m4v", "webm", "mkv", "avi" -> RI.VideoFile to paint.blue
        "png", "jpg", "jpeg", "heic", "heif", "gif", "webp" -> RI.Image to paint.teal
        "md", "markdown", "txt", "log" -> Icons.AutoMirrored.Rounded.Article to paint.slate
        "swift", "go", "py", "ts", "tsx", "js", "jsx", "kt", "java", "rs", "c", "cpp", "h",
        "json", "yaml", "yml", "toml", "sh", "sql", "html", "css" -> RI.Code to paint.accent
        else -> Icons.AutoMirrored.Rounded.InsertDriveFile to paint.accent
    }

@Composable
fun DraftFileChip(
    file: AttachmentFile,
    onRemove: () -> Unit,
    onRetry: () -> Unit,
) {
    val isBusy = file.state == UploadState.PENDING || file.state == UploadState.UPLOADING
    val isFailed = file.state == UploadState.FAILED
    val sizeText = AttachmentRules.formatFileSize(file.size)
    val baseLabel =
        if (AttachmentRules.isWeChatChatArchive(file.name)) "微信聊天记录 · %s".loc(sizeText)
        else sizeText
    val subtitle =
        when {
            isFailed -> "上传失败，点按重试".loc
            file.state == UploadState.DONE -> baseLabel
            file.state == UploadState.UPLOADING && file.progress > 0f -> {
                val pct = (file.progress * 100f).toInt().coerceIn(1, 99)
                "$baseLabel · $pct%"
            }
            else -> "%s · 上传中".loc(baseLabel)
        }

    Box(Modifier.padding(top = 4.dp, end = 4.dp)) {
        Row(
            modifier =
                Modifier.height(52.dp)
                    .widthIn(min = 148.dp, max = 240.dp)
                    .clip(RoundedCornerShape(11.dp))
                    .background(paint.soft)
                    .border(
                        0.9.dp,
                        if (isFailed) paint.red else paint.line,
                        RoundedCornerShape(11.dp),
                    )
                    .clickable(enabled = isFailed) { onRetry() }
                    .padding(start = 8.dp, end = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(Modifier.size(36.dp), contentAlignment = Alignment.Center) {
                FileTypeBadge(file.name, 36.dp)
                if (isBusy) {
                    Box(
                        Modifier.fillMaxSize()
                            .clip(RoundedCornerShape(8.dp))
                            .background(Color.Black.copy(alpha = 0.48f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (file.state == UploadState.UPLOADING && file.progress > 0f) {
                            CircularProgressIndicator(
                                progress = { file.progress.coerceIn(0.05f, 1f) },
                                modifier = Modifier.size(20.dp),
                                color = Color.White,
                                trackColor = Color.White.copy(alpha = 0.28f),
                                strokeWidth = 2.2.dp,
                            )
                        } else {
                            CircularProgressIndicator(
                                modifier = Modifier.size(18.dp),
                                color = Color.White,
                                strokeWidth = 2.dp,
                            )
                        }
                    }
                } else if (isFailed) {
                    Box(
                        Modifier.fillMaxSize()
                            .clip(RoundedCornerShape(8.dp))
                            .background(Color.Black.copy(alpha = 0.52f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Glyph(RI.Refresh, Color.White, 16)
                    }
                }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(
                    text = file.name,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium,
                    color = paint.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = subtitle,
                    fontSize = 11.sp,
                    color = if (isFailed) paint.red else paint.sub,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Box(
            modifier =
                Modifier.align(Alignment.TopEnd)
                    .offset(x = 4.dp, y = (-4).dp)
                    .size(18.dp)
                    .clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.68f))
                    .clickable(onClick = onRemove),
            contentAlignment = Alignment.Center,
        ) {
            Glyph(RI.Close, Color.White, 12, "移除附件".loc)
        }
    }
}

@Composable
fun MessageFileCard(
    file: ParsedAttachmentFile,
    onClick: (() -> Unit)? = null,
) {
    val typeLabel =
        if (AttachmentRules.isWeChatChatArchive(file.name)) "微信聊天记录".loc
        else file.ext.ifBlank { "FILE" }.uppercase(Locale.ROOT)
    Row(
        modifier =
            Modifier.widthIn(min = 180.dp, max = 280.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(paint.card)
                .border(0.65.dp, paint.line, RoundedCornerShape(12.dp))
                .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
                .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        FileTypeBadge(file.name, 36.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(
                text = file.name,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.Medium,
                color = paint.ink,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = "$typeLabel · ${file.sizeLabel}",
                fontSize = 11.5.sp,
                color = paint.sub,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (onClick != null) {
            Glyph(RI.ChevronRight, paint.muted, 16)
        }
    }
}

// --- Attachment & WeChat Chat Archive Preview Sheet ---

private val weChatAvatarColors =
    listOf(
        Color(0xFF07C160),
        Color(0xFF10AEFF),
        Color(0xFFFA9D3B),
        Color(0xFF5856D6),
        Color(0xFFDF3038),
        Color(0xFF0D9488),
        Color(0xFF2563EB),
        Color(0xFFD97706),
    )

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AttachmentPreviewSheet(
    session: Session,
    attachmentId: String,
    fileName: String,
    isZip: Boolean,
    onDismiss: () -> Unit,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    var loading by remember(attachmentId) { mutableStateOf(true) }
    var error by remember(attachmentId) { mutableStateOf<String?>(null) }
    var archive by remember(attachmentId) { mutableStateOf<WeChatChatArchive?>(null) }
    var downloadedFile by remember(attachmentId) { mutableStateOf<File?>(null) }
    var previewText by remember(attachmentId) { mutableStateOf<String?>(null) }
    var previewBitmap by remember(attachmentId) { mutableStateOf<android.graphics.Bitmap?>(null) }
    var searchQuery by remember(attachmentId) { mutableStateOf("") }
    var showSearch by remember(attachmentId) { mutableStateOf(false) }
    var loadingEntry by remember { mutableStateOf<String?>(null) }
    var reloadTick by remember { mutableIntStateOf(0) }

    fun writePreviewFile(bytes: ByteArray, name: String): File {
        val dir = File(ctx.cacheDir, "attachment_preview").apply { mkdirs() }
        val f =
            AttachmentRules.resolveSafePreviewFile(dir, attachmentId, name)
                ?: throw IOException("Unsafe preview file path")
        f.writeBytes(bytes)
        return f
    }

    fun openExternalFile(file: File, shareChooser: Boolean) {
        runCatching {
            val ext = file.name.substringAfterLast('.', "").lowercase(Locale.ROOT)
            val resolvedMime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
            if (!shareChooser && AttachmentRules.isBlockedExternalViewFile(file.name, resolvedMime)) {
                Toast.makeText(ctx, "无法打开此文件".loc, Toast.LENGTH_SHORT).show()
                return
            }
            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.exports", file)
            val mime = AttachmentRules.safeExternalMimeType(file.name, resolvedMime)
            val intent =
                if (shareChooser) {
                    Intent(Intent.ACTION_SEND).apply {
                        type = mime
                        clipData = ClipData.newRawUri(file.name, uri)
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                } else {
                    Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, mime)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                }
            ctx.startActivity(
                Intent.createChooser(intent, if (shareChooser) "分享附件".loc else "用其他应用打开".loc)
            )
        }.onFailure {
            Toast.makeText(ctx, "无法打开此文件".loc, Toast.LENGTH_SHORT).show()
        }
    }

    LaunchedEffect(attachmentId, reloadTick) {
        loading = true
        error = null
        try {
            if (isZip) {
                val obj = session.api.fetchWeChatArchive(session.access.version, attachmentId)
                archive = WeChatChatArchive.fromObj(obj)
            } else {
                val bytes = session.api.downloadAttachment(session.access.version, attachmentId)
                val saved = withContext(Dispatchers.IO) { writePreviewFile(bytes, fileName) }
                downloadedFile = saved
                if (AttachmentRules.isImageName(fileName)) {
                    previewBitmap = ModexImageCache.decodeBounded(bytes, 2880)
                } else {
                    previewText =
                        withContext(Dispatchers.Default) {
                            AttachmentRules.decodePreviewTextIfSafe(bytes)
                        }
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice().loc
        } finally {
            loading = false
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = paint.canvas,
        shape = RoundedCornerShape(topStart = 18.dp, topEnd = 18.dp),
        dragHandle = null,
    ) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.90f).navigationBarsPadding()) {
            // Header
            Row(
                Modifier.fillMaxWidth()
                    .background(paint.card)
                    .padding(horizontal = 8.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(onClick = onDismiss) {
                    Glyph(Icons.AutoMirrored.Rounded.ArrowBack, paint.ink, 22, "关闭".loc)
                }
                Column(Modifier.weight(1f).padding(horizontal = 4.dp)) {
                    Text(
                        text =
                            if (archive?.isWeChatArchive == true)
                                archive!!.title.ifBlank { "群聊的聊天记录".loc }
                            else fileName,
                        fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = paint.ink,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    val subtitle =
                        when {
                            archive?.isWeChatArchive == true ->
                                listOfNotNull(
                                        archive!!.dateRange.takeIf { it.isNotBlank() },
                                        "%d 条消息".loc(archive!!.messageCount),
                                    )
                                    .joinToString(" · ")
                            archive != null -> "%d 个文件".loc(archive!!.entries.size)
                            downloadedFile != null -> AttachmentRules.formatFileSize(downloadedFile!!.length())
                            else -> ""
                        }
                    if (subtitle.isNotBlank()) {
                        Text(subtitle, fontSize = 11.5.sp, color = paint.sub, maxLines = 1)
                    }
                }
                if (archive?.isWeChatArchive == true) {
                    IconButton(
                        onClick = {
                            showSearch = !showSearch
                            if (!showSearch) searchQuery = ""
                        }
                    ) {
                        Glyph(if (showSearch) RI.Close else RI.Search, paint.ink, 20, "搜索聊天记录".loc)
                    }
                    archive?.rawText?.takeIf { it.isNotBlank() }?.let { raw ->
                        IconButton(
                            onClick = {
                                ctx.copyText(raw)
                                Toast.makeText(ctx, "已复制全部聊天记录".loc, Toast.LENGTH_SHORT).show()
                            }
                        ) {
                            Glyph(RI.ContentCopy, paint.ink, 19, "复制全文".loc)
                        }
                    }
                }
                IconButton(
                    onClick = {
                        scope.launch {
                            try {
                                val f =
                                    downloadedFile
                                        ?: withContext(Dispatchers.IO) {
                                            val bytes =
                                                session.api.downloadAttachment(
                                                    session.access.version,
                                                    attachmentId,
                                                )
                                            writePreviewFile(bytes, fileName)
                                        }.also { downloadedFile = it }
                                openExternalFile(f, shareChooser = true)
                            } catch (e: CancellationException) {
                                throw e
                            } catch (e: Exception) {
                                Toast.makeText(ctx, e.notice().loc, Toast.LENGTH_SHORT).show()
                            }
                        }
                    }
                ) {
                    Glyph(RI.Share, paint.accent, 20, "分享附件".loc)
                }
            }
            DividerLine()

            if (showSearch && archive?.isWeChatArchive == true) {
                Row(
                    Modifier.fillMaxWidth()
                        .background(paint.card)
                        .padding(horizontal = 14.dp, vertical = 8.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(paint.soft)
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Glyph(RI.Search, paint.muted, 17)
                    BasicTextField(
                        value = searchQuery,
                        onValueChange = { searchQuery = it },
                        singleLine = true,
                        textStyle = TextStyle(color = paint.ink, fontSize = 14.sp),
                        cursorBrush = SolidColor(paint.accent),
                        modifier = Modifier.weight(1f),
                        decorationBox = { inner ->
                            if (searchQuery.isEmpty()) Label("搜索发言人或聊天内容…".loc, 13, paint.muted)
                            inner()
                        },
                    )
                }
                DividerLine()
            }

            Box(Modifier.fillMaxWidth().weight(1f)) {
                when {
                    loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Busy() }
                    error != null ->
                        EmptyView("无法预览附件".loc, error.orEmpty(), RI.WarningAmber) { reloadTick++ }
                    archive?.isWeChatArchive == true -> {
                        val allMsgs = archive!!.messages
                        val q = searchQuery.trim().lowercase(Locale.ROOT)
                        val filtered =
                            remember(allMsgs, q) {
                                if (q.isEmpty()) allMsgs
                                else
                                    allMsgs.filter {
                                        it.sender.lowercase(Locale.ROOT).contains(q) ||
                                            it.text.lowercase(Locale.ROOT).contains(q) ||
                                            it.mediaName?.lowercase(Locale.ROOT)?.contains(q) == true
                                    }
                            }
                        LazyColumn(
                            Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(vertical = 8.dp),
                        ) {
                            items(filtered, key = { it.id }) { msg ->
                                WeChatArchiveMessageRow(
                                    msg = msg,
                                    loadingEntry = loadingEntry,
                                    onOpenMedia = { entryPath, mediaName ->
                                        if (loadingEntry != null) return@WeChatArchiveMessageRow
                                        scope.launch {
                                            loadingEntry = entryPath
                                            try {
                                                val bytes =
                                                    session.api.fetchWeChatArchiveEntry(
                                                        session.access.version,
                                                        attachmentId,
                                                        entryPath,
                                                    )
                                                val saved =
                                                    withContext(Dispatchers.IO) {
                                                        writePreviewFile(bytes, mediaName)
                                                    }
                                                openExternalFile(saved, shareChooser = false)
                                            } catch (e: CancellationException) {
                                                throw e
                                            } catch (e: Exception) {
                                                Toast.makeText(ctx, e.notice().loc, Toast.LENGTH_SHORT)
                                                    .show()
                                            } finally {
                                                loadingEntry = null
                                            }
                                        }
                                    },
                                )
                                DividerLine(60)
                            }
                        }
                    }
                    archive != null -> {
                        val entries = archive!!.entries
                        LazyColumn(
                            Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(16.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            items(entries, key = { it.path }) { entry ->
                                val isOpening = loadingEntry == entry.path
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(paint.soft)
                                        .clickable(enabled = loadingEntry == null) {
                                            scope.launch {
                                                loadingEntry = entry.path
                                                try {
                                                    val bytes =
                                                        session.api.fetchWeChatArchiveEntry(
                                                            session.access.version,
                                                            attachmentId,
                                                            entry.path,
                                                        )
                                                    val saved =
                                                        withContext(Dispatchers.IO) {
                                                            writePreviewFile(bytes, entry.name)
                                                        }
                                                    openExternalFile(saved, shareChooser = false)
                                                } catch (e: CancellationException) {
                                                    throw e
                                                } catch (e: Exception) {
                                                    Toast.makeText(ctx, e.notice().loc, Toast.LENGTH_SHORT)
                                                        .show()
                                                } finally {
                                                    loadingEntry = null
                                                }
                                            }
                                        }
                                        .padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    FileTypeBadge(entry.name, 34.dp)
                                    Column(Modifier.weight(1f)) {
                                        Text(
                                            entry.name,
                                            fontSize = 14.sp,
                                            fontWeight = FontWeight.Medium,
                                            color = paint.ink,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            AttachmentRules.formatFileSize(entry.size),
                                            fontSize = 11.5.sp,
                                            color = paint.sub,
                                        )
                                    }
                                    if (isOpening) {
                                        CircularProgressIndicator(
                                            Modifier.size(16.dp),
                                            strokeWidth = 2.dp,
                                            color = paint.accent,
                                        )
                                    } else {
                                        Glyph(RI.ChevronRight, paint.muted, 18)
                                    }
                                }
                            }
                        }
                    }
                    previewBitmap != null -> {
                        Box(Modifier.fillMaxSize().padding(16.dp), contentAlignment = Alignment.Center) {
                            Image(
                                bitmap = previewBitmap!!.asImageBitmap(),
                                contentDescription = fileName,
                                modifier = Modifier.fillMaxSize().clip(RoundedCornerShape(12.dp)),
                                contentScale = ContentScale.Fit,
                            )
                        }
                    }
                    previewText != null -> {
                        Column(
                            Modifier.fillMaxSize()
                                .padding(16.dp)
                        ) {
                            LazyColumn(Modifier.fillMaxSize()) {
                                item {
                                    Label(previewText.orEmpty(), 13, paint.ink, mono = true)
                                }
                            }
                        }
                    }
                    downloadedFile != null -> {
                        Column(
                            Modifier.fillMaxSize().padding(24.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Center,
                        ) {
                            FileTypeBadge(fileName, 56.dp)
                            Spacer(Modifier.height(14.dp))
                            Label(fileName, 16, paint.ink, bold = true, center = true)
                            Spacer(Modifier.height(6.dp))
                            Label(
                                AttachmentRules.formatFileSize(downloadedFile!!.length()),
                                13,
                                paint.sub,
                            )
                            Spacer(Modifier.height(18.dp))
                            Solid("用其他应用打开".loc, icon = Icons.AutoMirrored.Rounded.OpenInNew) {
                                openExternalFile(downloadedFile!!, shareChooser = false)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun WeChatArchiveMessageRow(
    msg: WeChatChatMessage,
    loadingEntry: String?,
    onOpenMedia: (entryPath: String, fileName: String) -> Unit,
) {
    val avatarColor = weChatAvatarColors[Math.floorMod(msg.colorIndex, weChatAvatarColors.size)]
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Box(
            Modifier.size(36.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(avatarColor.copy(alpha = 0.16f)),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = msg.senderInitial.ifBlank { "?" },
                color = avatarColor,
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
            )
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = msg.sender.ifBlank { "成员".loc },
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = paint.sub,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(msg.displayTime, fontSize = 11.sp, color = paint.muted)
            }
            if (msg.text.isNotBlank()) {
                Text(
                    text = msg.text,
                    fontSize = 14.5.sp,
                    color = paint.ink,
                    lineHeight = 20.sp,
                )
            }
            if (!msg.mediaEntry.isNullOrBlank()) {
                val mediaName = msg.mediaName?.ifBlank { null } ?: msg.mediaEntry.substringAfterLast('/')
                val opening = loadingEntry == msg.mediaEntry
                Row(
                    Modifier.clip(RoundedCornerShape(10.dp))
                        .background(paint.soft)
                        .border(0.6.dp, paint.line, RoundedCornerShape(10.dp))
                        .clickable(enabled = loadingEntry == null) {
                            onOpenMedia(msg.mediaEntry, mediaName)
                        }
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FileTypeBadge(mediaName, 28.dp)
                    Column(Modifier.weight(1f, fill = false)) {
                        Text(
                            mediaName,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Medium,
                            color = paint.ink,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        val sub =
                            msg.durationLabel
                                ?: msg.mediaSize?.takeIf { it > 0L }?.let(AttachmentRules::formatFileSize)
                        if (!sub.isNullOrBlank()) {
                            Text(sub, fontSize = 11.sp, color = paint.sub)
                        }
                    }
                    if (opening) {
                        CircularProgressIndicator(
                            Modifier.size(14.dp),
                            strokeWidth = 1.8.dp,
                            color = paint.accent,
                        )
                    } else {
                        Glyph(RI.ChevronRight, paint.muted, 16)
                    }
                }
            }
        }
    }
}
