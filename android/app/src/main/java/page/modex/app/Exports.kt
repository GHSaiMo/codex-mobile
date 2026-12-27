package page.modex.app

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.webkit.MimeTypeMap
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.StartActivityForResult
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import androidx.core.content.FileProvider
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

fun safeName(raw: String) =
    raw.substringAfterLast('/')
        .substringAfterLast('\\')
        .filterNot {
            it.isISOControl() || it in "\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069"
        }
        .trim()
        .trimStart('.')
        .takeLast(72)
        .ifEmpty { "Modex" }

internal class PendingCopy(val session: Session, val bytes: ByteArray)

private val LocalSave =
    staticCompositionLocalOf<(String, String, ByteArray) -> Unit> { error("Missing export host") }

// Keep the result handler above transient screens. Opening DocumentsUI stops
// the activity, unsubscribes the chat and can dispose the preview entirely.
@Composable
fun ExportHost(mobile: Mobile, content: @Composable () -> Unit) {
    val picker =
        rememberLauncherForActivityResult(StartActivityForResult()) { result ->
            val uri =
                result.data?.data?.takeIf {
                    result.resultCode == Activity.RESULT_OK && it.scheme == "content"
                }
            mobile.completeCopy(uri)
        }
    val save: (String, String, ByteArray) -> Unit = save@{ file, mime, bytes ->
        val s = mobile.session ?: return@save
        if (mobile.pendingCopy != null || !s.active) return@save
        val ext = file.substringAfterLast('.', "").lowercase()
        val type =
            if (mime == "text/plain" && ext != "txt")
                MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "*/*"
            else mime
        mobile.pendingCopy = PendingCopy(s, bytes)
        try {
            picker.launch(
                Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    setType(type)
                    putExtra(Intent.EXTRA_TITLE, file)
                }
            )
        } catch (_: Exception) {
            mobile.pendingCopy = null
            s.notify("当前设备没有可用的文件选择器。".loc)
        }
    }
    CompositionLocalProvider(LocalSave provides save, content = content)
}

@Composable
fun FileButtons(file: String, mime: String, bytes: ByteArray) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val name = safeName(file)
    var busy by remember { mutableStateOf(false) }
    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                action()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                Toast.makeText(context, "文件导出失败".loc, Toast.LENGTH_SHORT).show()
            } finally {
                busy = false
            }
        }
    }
    val save = LocalSave.current
    Row(
        Modifier.fillMaxWidth().padding(vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Solid("保存副本".loc, Modifier.weight(1f), RI.Download, !busy, filled = false) {
            save(name, mime, bytes)
        }
        Solid("分享".loc, Modifier.weight(1f), RI.IosShare, !busy) {
            run {
                val uri =
                    withContext(Dispatchers.IO) {
                        val dir = File(context.cacheDir, "exports").apply { mkdirs() }
                        val target = File(dir, UUID.randomUUID().toString() + "-" + name)
                        target.writeBytes(bytes)
                        FileProvider.getUriForFile(
                            context,
                            context.packageName + ".exports",
                            target,
                            name,
                        )
                    }
                val send =
                    Intent(Intent.ACTION_SEND).apply {
                        type = mime
                        clipData = ClipData.newRawUri(name, uri)
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                context.startActivity(Intent.createChooser(send, "分享文件".loc))
            }
        }
    }
}
