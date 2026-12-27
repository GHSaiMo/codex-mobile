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
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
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
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val OnboardingBrandDark = Color(0xFF4F56DB)
private val OnboardingBrandLight = Color(0xFF4A4FD9)
private val OnboardingAccentTextDark = Color(0xFF8A94FA)
private val OnboardingCyan = Color(0xFF06B6D4)
private val OnboardingTeal = Color(0xFF14B8A6)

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
        val isDark = c.dark
        val brandColor = if (isDark) OnboardingBrandDark else OnboardingBrandLight
        val accentColor = if (isDark) OnboardingAccentTextDark else OnboardingBrandLight
        val surfaceColor = if (isDark) c.soft else c.soft.copy(alpha = 0.88f)
        val borderColor = c.ink.copy(alpha = if (isDark) 0.10f else 0.07f)
        val haptic = LocalHapticFeedback.current

        Box(
            Modifier.fillMaxSize()
                .background(c.canvas)
                .drawBehind {
                    // Restrained Indigo + Cyan ambient backdrop matching iOS OnboardingGuide.swift
                    // (strictly zero magenta/purple/pink)
                    val endRadius = minOf(size.width, 460.dp.toPx()) * 0.85f
                    drawRect(
                        brush =
                            Brush.radialGradient(
                                colors =
                                    listOf(
                                        OnboardingBrandDark.copy(
                                            alpha = if (isDark) 0.16f else 0.065f
                                        ),
                                        OnboardingCyan.copy(
                                            alpha = if (isDark) 0.055f else 0.02f
                                        ),
                                        Color.Transparent,
                                    ),
                                center = Offset(size.width * 0.5f, size.height * 0.10f),
                                radius = endRadius.coerceAtLeast(1f),
                            )
                    )
                }
        ) {
            BoxWithConstraints(
                Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()
            ) {
                val minHeight = maxHeight
                Column(
                    Modifier.fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .heightIn(min = minHeight)
                        .padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 28.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(22.dp, Alignment.CenterVertically),
                ) {
                    // 1. Brand Hero + Mental Model
                    Column(
                        Modifier.widthIn(max = 460.dp).fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Box(
                            Modifier.size(62.dp)
                                .shadow(
                                    elevation = if (isDark) 12.dp else 8.dp,
                                    shape = RoundedCornerShape(18.dp),
                                    ambientColor =
                                        if (isDark) OnboardingBrandDark.copy(alpha = 0.30f)
                                        else Color.Black.copy(alpha = 0.12f),
                                    spotColor =
                                        if (isDark) OnboardingBrandDark.copy(alpha = 0.30f)
                                        else Color.Black.copy(alpha = 0.12f),
                                )
                                .clip(RoundedCornerShape(18.dp))
                                .background(if (isDark) Color(0xFF1C1C1E) else Color.White)
                                .border(
                                    width = 1.dp,
                                    brush =
                                        Brush.linearGradient(
                                            colors =
                                                if (isDark)
                                                    listOf(
                                                        Color.White.copy(alpha = 0.20f),
                                                        Color.White.copy(alpha = 0.05f),
                                                    )
                                                else
                                                    listOf(
                                                        Color.Black.copy(alpha = 0.04f),
                                                        Color.Black.copy(alpha = 0.09f),
                                                    )
                                        ),
                                    shape = RoundedCornerShape(18.dp),
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            Image(
                                painter = painterResource(R.drawable.app_logo_transparent),
                                contentDescription = "Modex",
                                contentScale = ContentScale.Fit,
                                modifier = Modifier.size(44.dp),
                            )
                        }

                        Spacer(Modifier.height(10.dp))

                        Text(
                            text = "Modex",
                            fontSize = 26.sp,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = (-0.4).sp,
                            color = c.ink,
                            textAlign = TextAlign.Center,
                        )

                        Spacer(Modifier.height(4.dp))

                        Text(
                            text = "Codex 电脑端开源移动伴侣".loc,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium,
                            color = c.sub,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.padding(horizontal = 16.dp),
                        )

                        Spacer(Modifier.height(10.dp))

                        // Architecture pill matching iOS OnboardingGuide.swift
                        Row(
                            Modifier.clip(CircleShape)
                                .background(surfaceColor)
                                .border(0.8.dp, borderColor, CircleShape)
                                .padding(horizontal = 12.dp, vertical = 5.5.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(4.5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Glyph(RI.DesktopWindows, accentColor, 13)
                                Text(
                                    text = "电脑端网关".loc,
                                    fontSize = 11.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = c.ink.copy(alpha = 0.84f),
                                    maxLines = 1,
                                    softWrap = false,
                                )
                            }

                            Row(
                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Box(
                                    Modifier.size(2.5.dp)
                                        .clip(CircleShape)
                                        .background(c.sub.copy(alpha = 0.35f))
                                )
                                Glyph(RI.Lock, OnboardingTeal, 10)
                                Box(
                                    Modifier.size(2.5.dp)
                                        .clip(CircleShape)
                                        .background(c.sub.copy(alpha = 0.35f))
                                )
                            }

                            Row(
                                horizontalArrangement = Arrangement.spacedBy(4.5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Glyph(RI.Smartphone, accentColor, 13)
                                Text(
                                    text = "手机远程操控".loc,
                                    fontSize = 11.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = c.ink.copy(alpha = 0.84f),
                                    maxLines = 1,
                                    softWrap = false,
                                )
                            }
                        }
                    }

                    // 2. Single-Layer AI Quick-Setup Card
                    Column(
                        Modifier.widthIn(max = 460.dp)
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(17.dp))
                            .background(surfaceColor)
                            .border(0.9.dp, borderColor, RoundedCornerShape(17.dp))
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Row(
                                Modifier.weight(1f),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Glyph(RI.AutoAwesome, accentColor, 14)
                                Text(
                                    text = "发给电脑 AI 一键安装网关".loc,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = c.ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false),
                                )
                                Box(
                                    Modifier.clip(CircleShape)
                                        .background(
                                            brandColor.copy(alpha = if (isDark) 0.22f else 0.10f)
                                        )
                                        .padding(horizontal = 6.dp, vertical = 2.dp)
                                ) {
                                    Text(
                                        text = "推荐".loc,
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = accentColor,
                                        maxLines = 1,
                                        softWrap = false,
                                    )
                                }
                            }

                            Row(
                                Modifier.clip(RoundedCornerShape(6.dp))
                                    .clickable {
                                        if (m.prefs.bool("haptic", true)) {
                                            haptic.performHapticFeedback(
                                                HapticFeedbackType.TextHandleMove
                                            )
                                        }
                                        page = "setup"
                                    }
                                    .padding(horizontal = 4.dp, vertical = 2.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(1.dp),
                            ) {
                                Text(
                                    text = "手动命令".loc,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = c.sub,
                                    maxLines = 1,
                                    softWrap = false,
                                )
                                Glyph(RI.ChevronRight, c.sub, 14)
                            }
                        }

                        CommandCard(installPrompt(), prompt = true)

                        Text(
                            text = "支持 macOS 和 Windows 11 x64（预览） · 无需安装 Go".loc,
                            fontSize = 11.sp,
                            color = c.sub.copy(alpha = 0.85f),
                            textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }

                    // 3. Thumb-Zone Action Stack (Always Above the Fold)
                    Column(
                        Modifier.widthIn(max = 460.dp).fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Row(
                            Modifier.padding(bottom = 9.dp),
                            horizontalArrangement = Arrangement.spacedBy(5.5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Glyph(RI.VerifiedUser, OnboardingTeal, 13)
                            Text(
                                text = "同一局域网扫码直连 · 配对即可完整使用".loc,
                                fontSize = 12.sp,
                                color = c.sub,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }

                        Column(
                            Modifier.fillMaxWidth(),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            // Primary CTA: Scan QR Code
                            Row(
                                Modifier.fillMaxWidth()
                                    .height(51.dp)
                                    .shadow(
                                        elevation = if (isDark) 8.dp else 6.dp,
                                        shape = RoundedCornerShape(14.5.dp),
                                        ambientColor = brandColor.copy(alpha = 0.26f),
                                        spotColor = brandColor.copy(alpha = 0.26f),
                                    )
                                    .clip(RoundedCornerShape(14.5.dp))
                                    .background(if (m.pairing) c.line else brandColor)
                                    .border(
                                        width = 0.75.dp,
                                        brush =
                                            Brush.verticalGradient(
                                                listOf(
                                                    Color.White.copy(alpha = 0.22f),
                                                    Color.White.copy(alpha = 0.02f),
                                                )
                                            ),
                                        shape = RoundedCornerShape(14.5.dp),
                                    )
                                    .clickable(enabled = !m.pairing) {
                                        if (m.prefs.bool("haptic", true)) {
                                            haptic.performHapticFeedback(
                                                HapticFeedbackType.LongPress
                                            )
                                        }
                                        page = "scan"
                                    }
                                    .padding(horizontal = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.Center,
                            ) {
                                if (m.pairing) {
                                    CircularProgressIndicator(
                                        Modifier.size(18.dp),
                                        color = Color.White,
                                        strokeWidth = 2.dp,
                                    )
                                } else {
                                    Glyph(RI.QrCodeScanner, Color.White, 19)
                                }
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    text =
                                        if (m.pairing) "正在与电脑配对…".loc
                                        else "扫描电脑端配对二维码".loc,
                                    fontSize = 15.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = Color.White,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }

                            // Secondary CTA: Offline Demo (above the fold on first launch)
                            Row(
                                Modifier.fillMaxWidth()
                                    .height(48.dp)
                                    .clip(RoundedCornerShape(14.5.dp))
                                    .background(surfaceColor)
                                    .border(
                                        width = 1.dp,
                                        color = c.ink.copy(alpha = if (isDark) 0.12f else 0.08f),
                                        shape = RoundedCornerShape(14.5.dp),
                                    )
                                    .clickable(enabled = !m.pairing) {
                                        if (m.prefs.bool("haptic", true)) {
                                            haptic.performHapticFeedback(
                                                HapticFeedbackType.TextHandleMove
                                            )
                                        }
                                        m.enterDemoMode()
                                    }
                                    .padding(horizontal = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.Center,
                            ) {
                                Glyph(RI.PlayCircle, accentColor, 19)
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    text = "体验离线演示".loc,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = c.ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Spacer(Modifier.width(8.dp))
                                Box(
                                    Modifier.clip(CircleShape)
                                        .background(
                                            brandColor.copy(alpha = if (isDark) 0.20f else 0.10f)
                                        )
                                        .padding(horizontal = 7.dp, vertical = 2.5.dp)
                                ) {
                                    Text(
                                        text = "无需电脑".loc,
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = accentColor,
                                        maxLines = 1,
                                        softWrap = false,
                                    )
                                }
                            }
                        }

                        // Quiet utility links row
                        Row(
                            Modifier.fillMaxWidth().padding(top = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.Center,
                        ) {
                            Row(
                                Modifier.clip(RoundedCornerShape(8.dp))
                                    .clickable(enabled = !m.pairing) { page = "link" }
                                    .padding(horizontal = 10.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                Glyph(RI.Link, c.sub, 14)
                                Text(
                                    text = "粘贴配对链接或手动输入".loc,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = c.sub,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }

                            Text(
                                text = "·",
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                                color = c.sub.copy(alpha = 0.45f),
                            )

                            Row(
                                Modifier.clip(RoundedCornerShape(8.dp))
                                    .clickable { context.openSite(GUIDE) }
                                    .padding(horizontal = 10.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Text(
                                    text = "GitHub 指南 ↗".loc,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = c.sub,
                                    maxLines = 1,
                                    softWrap = false,
                                )
                            }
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
    val c = paint
    val isDark = c.dark
    val brandColor = if (isDark) OnboardingBrandDark else OnboardingBrandLight
    val accentColor = if (isDark) OnboardingAccentTextDark else OnboardingBrandLight
    var copied by remember(content) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun copyNow() {
        context.copyText(content)
        copied = true
        scope.launch {
            delay(2000L)
            copied = false
        }
    }

    Box(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(11.dp))
            .background(if (isDark) c.card else Color.White)
            .border(
                width = 0.9.dp,
                color =
                    if (copied) c.green.copy(alpha = 0.45f)
                    else brandColor.copy(alpha = if (isDark) 0.24f else 0.14f),
                shape = RoundedCornerShape(11.dp),
            )
            .clickable { copyNow() }
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        Text(
            text = content,
            fontSize = 12.5.sp,
            lineHeight = 18.sp,
            fontFamily = if (prompt) FontFamily.Default else FontFamily.Monospace,
            color = c.ink.copy(alpha = 0.90f),
        )
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(9.dp)) {
        Row(
            Modifier.weight(1f)
                .height(38.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(
                    (if (copied) c.green else brandColor)
                        .copy(alpha = if (isDark) 0.18f else 0.10f)
                )
                .clickable { copyNow() }
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            Glyph(if (copied) RI.Check else RI.ContentCopy, if (copied) c.green else accentColor, 14)
            Spacer(Modifier.width(5.dp))
            Text(
                text = if (copied) "已复制".loc else "一键复制".loc,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = if (copied) c.green else accentColor,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Row(
            Modifier.weight(1f)
                .height(38.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(c.ink.copy(alpha = if (isDark) 0.08f else 0.06f))
                .clickable { context.shareText(content) }
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            Glyph(RI.IosShare, c.ink.copy(alpha = 0.85f), 14)
            Spacer(Modifier.width(5.dp))
            Text(
                text = "发送到电脑".loc,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = c.ink.copy(alpha = 0.88f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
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
