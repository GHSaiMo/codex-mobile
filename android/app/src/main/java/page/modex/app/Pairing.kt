package page.modex.app

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.*
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.net.toUri
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.*
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.multi.qrcode.QRCodeMultiReader
import com.journeyapps.barcodescanner.BarcodeView
import com.journeyapps.barcodescanner.DefaultDecoderFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private fun installPrompt(): String =
    "请阅读 https://modex.page/install.md 并在这台电脑上安装 Modex 网关，设为登录后自动运行，验证已连接 Codex 共享桌面，然后在本机打开配对二维码。".loc
const val GUIDE = "https://github.com/GHSaiMo/codex-mobile/blob/main/README_ZH.md"

fun Context.copyText(text: String) {
    val clip = ClipData.newPlainText("Modex", text)
    clip.description.extras =
        android.os.PersistableBundle().apply {
            putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
    getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
    if (android.os.Build.VERSION.SDK_INT < 33)
        Toast.makeText(this, "已复制".loc, Toast.LENGTH_SHORT).show()
}

fun Context.shareText(text: String) {
    val sharing =
        Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
    startActivity(Intent.createChooser(sharing, "分享".loc))
}

fun Context.openSite(site: String) {
    if (!site.startsWith("https://") && !site.startsWith("http://")) return
    try {
        startActivity(
            Intent(Intent.ACTION_VIEW, site.toUri()).addCategory(Intent.CATEGORY_BROWSABLE)
        )
    } catch (_: Exception) {
        Toast.makeText(this, "找不到浏览器".loc, Toast.LENGTH_SHORT).show()
    }
}

@Composable
fun Logo(size: Int = 66) {
    val shape = RoundedCornerShape((size * .28f).dp)
    Image(
        painterResource(R.drawable.modex),
        null,
        Modifier.size(size.dp)
            .shadow(15.dp, shape, spotColor = paint.accent.copy(.28f))
            .clip(shape)
            .border(.6.dp, paint.line, shape),
    )
}

// Layout and setup flow adapted from Multigravity's OnboardingGuideView.
@Composable
fun Pairing(m: Mobile, dismiss: (() -> Unit)? = null, start: String = "") {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    var page by remember { mutableStateOf(start) }
    val context = LocalContext.current
    val c = paint
    fun join(text: String) {
        if (m.pairing) return
        m.pair(text) {
            page = ""
            dismiss?.invoke()
        }
    }
    val complete = {
        if (!m.pairing) {
            page = ""
            dismiss?.invoke()
        }
    }
    if (dismiss == null) {
        BoxWithConstraints(
            Modifier.fillMaxSize()
                .background(
                    Brush.verticalGradient(
                        listOf(c.accent.copy(if (c.dark) .1f else .045f), c.canvas, c.canvas)
                    )
                )
        ) {
            val height = maxHeight
            Column(
                Modifier.fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .heightIn(min = height)
                    .padding(horizontal = 20.dp, vertical = 22.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.SpaceEvenly,
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Logo()
                    Spacer(Modifier.height(11.dp))
                    Label("Modex", 28, bold = true)
                    Label("Codex 电脑端开源移动伴侣".loc, 14, c.sub)
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.clip(CircleShape)
                            .background(c.soft)
                            .border(.65.dp, c.line, CircleShape)
                            .padding(horizontal = 12.dp, vertical = 5.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Glyph(RI.DesktopWindows, size = 14)
                        Label("电脑端网关".loc, 12, bold = true)
                        Glyph(RI.Lock, Color(0xff0eb7b0), 11)
                        Glyph(RI.PhoneAndroid, size = 14)
                        Label("手机远程操控".loc, 12, bold = true)
                    }
                }
                Column(
                    Modifier.widthIn(max = 460.dp)
                        .padding(vertical = 22.dp)
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(20.dp))
                        .background(c.soft)
                        .border(.6.dp, c.line, RoundedCornerShape(20.dp))
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Glyph(RI.AutoAwesome, size = 15)
                        Label("发给电脑 AI 一键安装网关".loc, 14, bold = true, modifier = Modifier.weight(1f))
                        Row(
                            Modifier.clickable { page = "setup" },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Label("手动命令".loc, 12, c.sub)
                            Glyph(RI.ChevronRight, c.sub, 15)
                        }
                    }
                    CommandCard(installPrompt(), true)
                    Label(
                        "支持 macOS 和 Windows 11 x64（预览） · 无需安装 Go".loc,
                        11,
                        c.sub,
                        modifier = Modifier.fillMaxWidth(),
                        center = true,
                    )
                }
                Column(
                    Modifier.widthIn(max = 460.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Glyph(RI.VerifiedUser, Color(0xff0eb7b0), 14)
                        Label("同一局域网扫码直连 · 在电脑上授权对话".loc, 12, c.sub)
                    }
                    Solid(
                        if (m.pairing) "正在与电脑配对…".loc else "扫描电脑端配对二维码".loc,
                        Modifier.fillMaxWidth().height(52.dp),
                        RI.QrCodeScanner,
                        !m.pairing,
                    ) {
                        page = "scan"
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        TextButton(onClick = { page = "link" }, enabled = !m.pairing) {
                            Glyph(RI.Link, c.sub, 16)
                            Label(" " + "粘贴配对链接或手动输入".loc, 12, c.sub)
                        }
                        Label("·", 12, c.sub)
                        TextButton(onClick = { context.openSite(GUIDE) }) {
                            Label("GitHub 指南 ↗".loc, 12, c.sub)
                        }
                    }
                }
            }
        }
    }
    if (page == "scan")
        Sheet("扫码配对".loc, complete) {
            ScanPanel(m, { page = "link" }) {
                page = ""
                join(it)
            }
        }
    if (page == "link" || page == "setup") {
        val manual = page == "setup"
        Sheet(if (manual) "手动安装网关".loc else "链接配对".loc, complete) {
            var windows by remember { mutableStateOf(false) }
            var text by remember { mutableStateOf("") }
            val cmd =
                if (windows) """& "${'\u0024'}HOME\.codex-mobile\bin\modex.exe""""
                else "~/.local/bin/modex"
            val keyboard = LocalSoftwareKeyboardController.current
            ScrollBody {
                Segment(listOf("macOS", "Windows"), if (windows) "Windows" else "macOS") {
                    windows = it == "Windows"
                }
                if (manual) {
                    Heading("在电脑上从源码安装".loc)
                    Foot("请先安装 Git 和 Go 并打开官方 Codex。在空目录中运行以下命令。".loc)
                    CommandCard(
                        "git clone https://github.com/GHSaiMo/codex-mobile.git" +
                            if (windows)
                                """; if (${'\u0024'}LASTEXITCODE -eq 0) { & ".\codex-mobile\host\install-windows.ps1" }"""
                            else " && cd codex-mobile && ./host/install-macos.sh && $cmd"
                    )
                    Heading("已安装网关".loc)
                    CommandCard(cmd)
                    Solid("电脑已出码？立即扫码配对".loc, Modifier.fillMaxWidth(), RI.QrCodeScanner) {
                        page = "scan"
                    }
                } else {
                    Heading(if (windows) "在电脑的 PowerShell 中运行".loc else "在电脑的终端中运行".loc)
                    CommandCard("$cmd link")
                    Foot("配对链接五分钟内有效，只能使用一次。请勿转发。".loc)
                    val target =
                        remember(text) { runCatching { Invitation.parse(text).host }.getOrNull() }
                    Heading("输入配对链接".loc)
                    Panel {
                        Box(Modifier.padding(15.dp)) {
                            if (text.isEmpty()) Label("codexmobile://pair?…", 15, c.muted)
                            BasicTextField(
                                text,
                                { if (it.length <= 4096) text = it },
                                Modifier.fillMaxWidth().heightIn(min = 60.dp),
                                textStyle = TextStyle(fontSize = 15.sp, color = c.ink),
                                cursorBrush = SolidColor(c.accent),
                                enabled = !m.pairing,
                                visualTransformation = PasswordVisualTransformation(),
                                keyboardOptions =
                                    KeyboardOptions(
                                        keyboardType = KeyboardType.Password,
                                        imeAction = ImeAction.Done,
                                    ),
                                maxLines = 3,
                            )
                        }
                    }
                    if (target != null) {
                        val addrSep = if (L10n.isChinese || L10n.isJapanese) "、" else ", "
                        Foot(
                            if (target.addresses.isEmpty())
                                "E2EE 中继 %s".loc(target.relayHost.orEmpty())
                            else
                                "电脑地址 %1\$s · 端口 %2\$d".loc(
                                    target.addresses.joinToString(addrSep),
                                    target.port,
                                )
                        )
                    } else if (text.isNotEmpty()) {
                        Label(
                            "请只粘贴一条完整的 Modex 配对链接。".loc,
                            13,
                            paint.orange,
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Solid(
                            "粘贴".loc,
                            Modifier.weight(1f),
                            RI.ContentPaste,
                            !m.pairing,
                            filled = false,
                        ) {
                            val clip =
                                context.getSystemService(ClipboardManager::class.java).primaryClip
                            val raw =
                                if (clip?.itemCount == 1) clip.getItemAt(0).text?.toString()
                                else null
                            if (raw != null && runCatching { Invitation.parse(raw) }.isSuccess)
                                text = raw
                            else m.alert = Fault.LINK.note.loc
                        }
                        Solid(
                            if (m.pairing) "正在配对…".loc else "配对这台电脑".loc,
                            Modifier.weight(1.5f),
                            RI.Link,
                            target != null && !m.pairing,
                        ) {
                            keyboard?.hide()
                            join(text)
                        }
                    }
                    TextButton(onClick = { page = "scan" }) { Text("改用扫码配对".loc) }
                }
            }
        }
    }
}

@Composable
private fun CommandCard(content: String, prompt: Boolean = false) {
    val context = LocalContext.current
    Label(
        content,
        13,
        modifier =
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(13.dp))
                .background(paint.card)
                .border(.7.dp, paint.accent.copy(.17f), RoundedCornerShape(13.dp))
                .padding(11.dp),
        mono = !prompt,
    )
    Row(horizontalArrangement = Arrangement.spacedBy(9.dp)) {
        Solid("一键复制".loc, Modifier.weight(1f), RI.ContentCopy, filled = false) {
            context.copyText(content)
        }
        Solid("发送到电脑".loc, Modifier.weight(1f), RI.IosShare, color = paint.ink, filled = false) {
            context.shareText(content)
        }
    }
}

fun boundedBitmap(context: Context, uri: Uri, max: Int): Bitmap {
    return boundedBitmap(ImageDecoder.createSource(context.contentResolver, uri), max)
}

fun boundedBitmap(src: ImageDecoder.Source, max: Int): Bitmap {
    return ImageDecoder.decodeBitmap(src) { decoder, info, _ ->
        val (w, h) = info.size.run { width to height }
        require(w > 0 && h > 0 && w.toLong() * h <= 120_000_000)
        val factor = max.toFloat() / maxOf(w, h)
        if (factor < 1)
            decoder.setTargetSize(
                (w * factor).toInt().coerceAtLeast(1),
                (h * factor).toInt().coerceAtLeast(1),
            )
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
    }
}

private fun decodeQR(context: Context, uri: Uri): String {
    val image = boundedBitmap(context, uri, 2048)
    val pixels = IntArray(image.width * image.height)
    image.getPixels(pixels, 0, image.width, 0, 0, image.width, image.height)
    val source = RGBLuminanceSource(image.width, image.height, pixels)
    val codes =
        QRCodeMultiReader()
            .decodeMultiple(
                BinaryBitmap(HybridBinarizer(source)),
                mapOf(DecodeHintType.TRY_HARDER to true),
            )
    return codes.singleOrNull()?.text ?: fail(Fault.LINK)
}

@Composable
private fun ScanPanel(m: Mobile, link: () -> Unit, found: (String) -> Unit) {
    val context = LocalContext.current
    val available = remember {
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    }
    fun allowed() =
        context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    // ModalBottomSheet can wrap the Activity in a themed context. Resolve the
    // owner before checking whether Android can show the permission dialog again.
    val activity =
        remember(context) {
            generateSequence(context) { current ->
                    (current as? ContextWrapper)?.baseContext?.takeIf { it !== current }
                }
                .filterIsInstance<Activity>()
                .firstOrNull()
        }
    var granted by remember { mutableStateOf(allowed()) }
    var settings by remember { mutableStateOf(false) }
    var decoded by remember { mutableStateOf(false) }
    val camera =
        rememberLauncherForActivityResult(RequestPermission()) { ok ->
            granted = ok
            settings =
                !ok &&
                    activity?.shouldShowRequestPermissionRationale(Manifest.permission.CAMERA) !=
                        true
        }
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                granted = allowed()
                if (granted) settings = false
            }
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }
    val scope = rememberCoroutineScope()
    val album =
        rememberLauncherForActivityResult(PickVisualMedia()) { uri ->
            if (uri != null && !decoded) {
                decoded = true
                scope.launch {
                    try {
                        found(withContext(Dispatchers.IO) { decodeQR(context, uri) })
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        decoded = false
                        m.alert = "请选一张只含一个完整配对二维码的图片。".loc
                    }
                }
            }
        }
    LaunchedEffect(Unit) { if (available && !granted) camera.launch(Manifest.permission.CAMERA) }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Label("对准电脑上 Modex 网关的配对二维码".loc, 15, paint.sub, center = true)
        if (available)
            Box(
                Modifier.widthIn(max = 400.dp)
                    .aspectRatio(1f)
                    .clip(RoundedCornerShape(24.dp))
                    .background(Color.Black),
                contentAlignment = Alignment.Center,
            ) {
                if (granted && !decoded) {
                    val view = remember { BarcodeView(context) }
                    val deliver by rememberUpdatedState(found)
                    AndroidView(factory = { view }, modifier = Modifier.fillMaxSize())
                    DisposableEffect(owner, view) {
                        view.decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
                        view.decodeSingle { result ->
                            if (!decoded && result.text != null) {
                                decoded = true
                                deliver(result.text)
                            }
                        }
                        val observer = LifecycleEventObserver { _, event ->
                            when (event) {
                                Lifecycle.Event.ON_RESUME -> view.resume()
                                Lifecycle.Event.ON_PAUSE -> view.pause()
                                else -> Unit
                            }
                        }
                        owner.lifecycle.addObserver(observer)
                        onDispose {
                            owner.lifecycle.removeObserver(observer)
                            view.pause()
                        }
                    }
                    Box(
                        Modifier.fillMaxSize(.75f)
                            .border(2.dp, Color.White.copy(.85f), RoundedCornerShape(18.dp))
                    )
                } else if (!granted) {
                    Solid(if (settings) "在系统设置中允许相机".loc else "允许使用相机".loc, icon = RI.CameraAlt) {
                        if (!settings) camera.launch(Manifest.permission.CAMERA)
                        else
                            try {
                                (activity ?: context).startActivity(
                                    Intent(
                                        android.provider.Settings
                                            .ACTION_APPLICATION_DETAILS_SETTINGS,
                                        "package:${context.packageName}".toUri(),
                                    )
                                )
                            } catch (_: android.content.ActivityNotFoundException) {
                                m.alert = "请从系统设置允许相机访问，或使用相册配对。".loc
                            }
                    }
                } else Busy()
            }
        Solid("从相册选择二维码".loc, Modifier.fillMaxWidth(), RI.PhotoLibrary, !decoded) {
            album.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly))
        }
        TextButton(onClick = link) { Text("粘贴配对链接或手动输入".loc) }
    }
}
