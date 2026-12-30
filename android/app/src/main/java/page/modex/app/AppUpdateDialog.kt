package page.modex.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.util.Locale

// In-app update dialog and restrained settings badge dot adapted from Multigravity
// (MIT License, see assets/Multigravity-LICENSE.txt).

@Composable
internal fun AppUpdateBadgeDot(modifier: Modifier = Modifier) {
    if (!AppUpdateInstaller.isSupported) return
    val appUpdateState by AppUpdateInstaller.state.collectAsState()
    val hasPendingAppUpdate =
        appUpdateState is AppUpdateState.Available ||
            appUpdateState is AppUpdateState.ReadyToInstall ||
            appUpdateState is AppUpdateState.NeedsInstallPermission
    if (!hasPendingAppUpdate) return
    Box(
        modifier =
            modifier
                .padding(top = 3.dp, end = 3.dp)
                .size(8.dp)
                .clip(CircleShape)
                .background(paint.accent)
                .border(1.5.dp, paint.canvas, CircleShape)
    )
}

@Composable
internal fun AppUpdateDialog(
    currentVersion: String,
    state: AppUpdateState,
    onCheckNow: () -> Unit,
    onDismiss: () -> Unit,
    onStartDownload: (AppReleaseInfo) -> Unit,
    onCancelDownload: () -> Unit,
    onOpenInstallPermission: () -> Unit,
    onTriggerInstall: () -> Unit,
    onOpenInBrowser: (String) -> Unit,
) {
    @Suppress("UNUSED_VARIABLE") val activeLang = LocalAppLanguage.current
    val release =
        when (state) {
            is AppUpdateState.Available -> state.release
            is AppUpdateState.Downloading -> state.release
            is AppUpdateState.ReadyToInstall -> state.release
            is AppUpdateState.NeedsInstallPermission -> state.release
            is AppUpdateState.Error -> state.release
            else -> null
        }
    val normalizedCurrentVersion =
        remember(currentVersion) { AppUpdateParser.normalizeVersion(currentVersion) }
    val currentLang = remember(activeLang) { L10n.currentLang }
    val formattedNotes =
        remember(release?.releaseNotes, currentLang) {
            val rawNotes = release?.releaseNotes.orEmpty()
            if (rawNotes.isBlank()) ""
            else AppUpdateParser.formatReleaseNotes(rawNotes, currentLang)
        }

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = paint.card,
        title = {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                if (release != null) {
                    Label(
                        text = "发现新版本 v%s".loc(release.versionName),
                        size = 17,
                        color = paint.ink,
                        bold = true,
                    )
                    Label(
                        text = "v$normalizedCurrentVersion → v${release.versionName}",
                        size = 13,
                        color = paint.sub,
                        mono = true,
                    )
                } else {
                    Label(
                        text = "应用更新".loc,
                        size = 17,
                        color = paint.ink,
                        bold = true,
                    )
                    Label(
                        text = "v$normalizedCurrentVersion",
                        size = 13,
                        color = paint.sub,
                        mono = true,
                    )
                }
            }
        },
        text = {
            val hasStatusFooter =
                state is AppUpdateState.Downloading ||
                    state is AppUpdateState.NeedsInstallPermission ||
                    state is AppUpdateState.ReadyToInstall ||
                    state is AppUpdateState.Error
            val notesScrollState = rememberScrollState()

            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                when (state) {
                    is AppUpdateState.Checking -> {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.padding(vertical = 4.dp),
                        ) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(15.dp),
                                strokeWidth = 1.8.dp,
                                color = paint.accent,
                            )
                            Label("正在检查更新…".loc, 13, paint.sub)
                        }
                    }
                    is AppUpdateState.Idle,
                    is AppUpdateState.UpToDate -> {
                        Label("已是最新版本".loc, 13, paint.sub)
                    }
                    else -> Unit
                }

                if (release != null && formattedNotes.isNotBlank()) {
                    Box(
                        modifier =
                            Modifier.fillMaxWidth()
                                .weight(1f, fill = false)
                                .heightIn(max = 260.dp)
                                .verticalScroll(notesScrollState)
                    ) {
                        Text(
                            text = formattedNotes,
                            color = paint.sub,
                            fontSize = 13.sp,
                            lineHeight = 19.sp,
                        )
                    }
                }

                if (hasStatusFooter) {
                    if (release != null && formattedNotes.isNotBlank()) {
                        HorizontalDivider(
                            color = paint.line.copy(alpha = 0.6f),
                            thickness = 0.6.dp,
                        )
                    }
                    Column(
                        modifier = Modifier.fillMaxWidth().verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        when (state) {
                            is AppUpdateState.Downloading -> {
                                val progress =
                                    if (
                                        !state.selectingChannel &&
                                            state.downloadedBytes > 0L &&
                                            state.totalBytes > 0L
                                    ) {
                                        (state.downloadedBytes.toFloat() /
                                                state.totalBytes.toFloat())
                                            .coerceIn(0f, 1f)
                                    } else {
                                        null
                                    }
                                if (progress != null) {
                                    LinearProgressIndicator(
                                        progress = { progress },
                                        modifier =
                                            Modifier.fillMaxWidth()
                                                .clip(RoundedCornerShape(4.dp)),
                                        color = paint.accent,
                                        trackColor = paint.line,
                                    )
                                } else {
                                    LinearProgressIndicator(
                                        modifier =
                                            Modifier.fillMaxWidth()
                                                .clip(RoundedCornerShape(4.dp)),
                                        color = paint.accent,
                                        trackColor = paint.line,
                                    )
                                }
                                val statusText =
                                    if (state.selectingChannel && state.downloadedBytes <= 0L) {
                                        "正在选择最快通道…".loc
                                    } else {
                                        val dlMb =
                                            String.format(
                                                Locale.US,
                                                "%.1f MB",
                                                state.downloadedBytes / (1024.0 * 1024.0),
                                            )
                                        val totalMb =
                                            if (state.totalBytes > 0L) {
                                                " / " +
                                                    String.format(
                                                        Locale.US,
                                                        "%.1f MB",
                                                        state.totalBytes / (1024.0 * 1024.0),
                                                    )
                                            } else {
                                                ""
                                            }
                                        val speedSuffix =
                                            when {
                                                state.speedBytesPerSec >= 1024L * 1024L ->
                                                    " · " +
                                                        String.format(
                                                            Locale.US,
                                                            "%.1f MB/s",
                                                            state.speedBytesPerSec /
                                                                (1024.0 * 1024.0),
                                                        )
                                                state.speedBytesPerSec >= 1024L ->
                                                    " · ${state.speedBytesPerSec / 1024L} KB/s"
                                                else -> ""
                                            }
                                        val channelLabel =
                                            if (state.usingMirror) "国内镜像".loc else "GitHub"
                                        val metrics = "$dlMb$totalMb$speedSuffix"
                                        "正在下载 (%1\$s) · %2\$s".loc(channelLabel, metrics)
                                    }
                                Text(
                                    text = statusText,
                                    color = paint.muted,
                                    fontSize = 12.sp,
                                    lineHeight = 17.sp,
                                )
                            }
                            is AppUpdateState.NeedsInstallPermission -> {
                                Text(
                                    text =
                                        "安装包已校验完成。请先在系统设置中开启「允许来自此来源的应用」，返回后点击继续安装。".loc,
                                    color = paint.accent,
                                    fontSize = 12.5.sp,
                                    lineHeight = 18.sp,
                                )
                                InstallHintNotice(
                                    signatureDiffers = state.signatureDiffers,
                                    sideBySideInstall = state.sideBySideInstall,
                                )
                            }
                            is AppUpdateState.ReadyToInstall -> {
                                Text(
                                    text = "安装包已下载并完成完整性与签名校验，点击下方按钮拉起系统安装。".loc,
                                    color = paint.accent,
                                    fontSize = 12.5.sp,
                                    lineHeight = 18.sp,
                                )
                                InstallHintNotice(
                                    signatureDiffers = state.signatureDiffers,
                                    sideBySideInstall = state.sideBySideInstall,
                                )
                            }
                            is AppUpdateState.Error -> {
                                Text(
                                    text = state.message,
                                    color = paint.red,
                                    fontSize = 12.5.sp,
                                    lineHeight = 18.sp,
                                )
                                val fallbackReleaseUrl =
                                    release?.releasePageUrl?.takeIf { it.isNotBlank() }
                                        ?: AppUpdateParser.GITHUB_RELEASES_LATEST_PAGE_URL
                                Text(
                                    text = "在浏览器打开 GitHub Releases ›".loc,
                                    color = paint.accent,
                                    fontSize = 12.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    modifier =
                                        Modifier.clickable {
                                            if (
                                                AppUpdateInstaller.isSafeExternalUpdateUrl(
                                                    fallbackReleaseUrl
                                                )
                                            ) {
                                                onOpenInBrowser(fallbackReleaseUrl)
                                            }
                                        },
                                )
                            }
                            else -> Unit
                        }
                    }
                }
            }
        },
        confirmButton = {
            when (state) {
                is AppUpdateState.Checking -> {
                    TextButton(onClick = onDismiss) {
                        Text(text = "关闭".loc, color = paint.accent)
                    }
                }
                is AppUpdateState.Idle,
                is AppUpdateState.UpToDate -> {
                    TextButton(onClick = onCheckNow) {
                        Text(
                            text = "检查更新".loc,
                            color = paint.accent,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
                is AppUpdateState.Downloading -> {
                    TextButton(onClick = onCancelDownload) {
                        Text(text = "取消下载".loc, color = paint.red)
                    }
                }
                is AppUpdateState.NeedsInstallPermission -> {
                    TextButton(onClick = onOpenInstallPermission) {
                        Text(
                            text = "前往授权".loc,
                            color = paint.accent,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
                is AppUpdateState.ReadyToInstall -> {
                    TextButton(onClick = onTriggerInstall) {
                        Text(
                            text = "立即安装".loc,
                            color = paint.accent,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
                is AppUpdateState.Error -> {
                    if (release != null) {
                        TextButton(onClick = { onStartDownload(release) }) {
                            Text(
                                text = "立即更新".loc,
                                color = paint.accent,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    } else {
                        TextButton(onClick = onCheckNow) {
                            Text(
                                text = "重试".loc,
                                color = paint.accent,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                }
                is AppUpdateState.Available -> {
                    TextButton(onClick = { onStartDownload(state.release) }) {
                        Text(
                            text = "立即更新".loc,
                            color = paint.accent,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        },
        dismissButton = {
            when (state) {
                is AppUpdateState.Checking -> Unit
                is AppUpdateState.Idle,
                is AppUpdateState.UpToDate -> {
                    TextButton(onClick = onDismiss) {
                        Text(text = "关闭".loc, color = paint.sub)
                    }
                }
                is AppUpdateState.Error -> {
                    TextButton(onClick = onDismiss) {
                        Text(
                            text = if (release != null) "稍后".loc else "关闭".loc,
                            color = paint.sub,
                        )
                    }
                }
                is AppUpdateState.NeedsInstallPermission -> {
                    TextButton(onClick = onTriggerInstall) {
                        Text(text = "继续安装".loc, color = paint.sub)
                    }
                }
                is AppUpdateState.Downloading -> {
                    TextButton(onClick = onDismiss) {
                        Text(text = "后台下载".loc, color = paint.sub)
                    }
                }
                else -> {
                    TextButton(onClick = onDismiss) {
                        Text(text = "稍后".loc, color = paint.sub)
                    }
                }
            }
        },
    )
}

@Composable
private fun InstallHintNotice(
    signatureDiffers: Boolean,
    sideBySideInstall: Boolean,
) {
    val text =
        when {
            sideBySideInstall ->
                "提示：正式版（page.modex.app）将与当前预览或调试版分开共存安装，安装后需单独扫码配对。".loc
            signatureDiffers ->
                "提示：新版使用官方独立发布签名。若系统提示安装冲突，请先卸载旧版再安装，扫码即可重新配对。".loc
            else -> return
        }
    Text(
        text = text,
        color = paint.muted,
        fontSize = 12.sp,
        lineHeight = 17.sp,
    )
}
