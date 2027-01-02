package page.modex.app

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import androidx.core.content.edit
import androidx.core.net.toUri
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody

// Direct-distribution in-app APK updater with GitHub Releases + multi-mirror racing,
// streaming SHA-256 verification, and fail-closed official release signing certificate pinning.
// Adapted from Multigravity (MIT License, see assets/Multigravity-LICENSE.txt).

object AppUpdateInstaller {
    private const val TAG = "AppUpdateInstaller"
    private const val USER_AGENT = "Modex-Android"
    private const val PREFS_NAME = "modex_app_update_prefs"
    private const val KEY_LAST_CHECK_MS = "app_update_last_check_ms"
    private const val BACKGROUND_CHECK_INTERVAL_MS = 6L * 60L * 60L * 1000L // 6 hours
    private const val UPDATES_SUBDIR = "updates"

    internal const val OFFICIAL_APPLICATION_ID = "page.modex.app"

    // Pinned official Modex Android Release signing certificate SHA-256 (android/release-cert.sha256).
    internal const val OFFICIAL_RELEASE_CERT_SHA256 =
        "508208bcccc53a35b725a08a0916d732c328c552bdb789869c0a65975f577e97"

    private val SHA256_HEX_REGEX = Regex("^[0-9a-f]{64}$")

    // Racing & stall-watchdog parameters for smooth downloads across both Mainland China and overseas.
    internal const val MAX_APK_DOWNLOAD_BYTES = 256L * 1024L * 1024L // 256 MiB hard ceiling
    internal const val MAX_METADATA_BODY_BYTES = 2 * 1024 * 1024 // 2 MiB ceiling for JSON/checksums/notes
    private const val RACE_PROLOGUE_BYTES = 64 * 1024 // 64 KB real APK bytes proves actual bandwidth
    private const val RACE_TIMEOUT_MS = 10_000L
    private const val RACE_WAVE_SIZE = 4
    private const val DIRECT_HEAD_START_MS = 250L
    private const val MIRROR_HEAD_START_MS = 350L
    private const val STREAM_BUFFER_SIZE = 64 * 1024
    private const val OUTPUT_BUFFER_SIZE = 128 * 1024
    private const val PROGRESS_EMIT_INTERVAL_MS = 150L
    private const val STALL_TIMEOUT_WITH_BACKUP_MS = 6_000L
    private const val STALL_TIMEOUT_LAST_RESORT_MS = 15_000L
    private const val LOW_SPEED_GRACE_MS = 3_500L
    private const val LOW_SPEED_WINDOW_MS = 5_000L
    private const val MIN_ACCEPTABLE_BYTES_PER_SEC = 40L * 1024L
    private const val LOW_SPEED_MIN_REMAINING_BYTES = 512L * 1024L

    val isSupported: Boolean
        get() = BuildConfig.ENABLE_SELF_UPDATE

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val _state = MutableStateFlow<AppUpdateState>(AppUpdateState.Idle)
    val state: StateFlow<AppUpdateState> = _state.asStateFlow()

    @Volatile private var checkJob: Job? = null
    private val checkJobLock = Any()
    private val checkCallbackQueue = CheckCallbackQueue<AppUpdateState>()

    internal class CheckCallbackQueue<T> {
        private var generation = 0L
        private var inFlight = false
        private val pending = mutableListOf<(T) -> Unit>()

        @Synchronized
        fun isInFlight(): Boolean = inFlight

        @Synchronized
        fun isCurrent(gen: Long): Boolean = gen == generation

        /**
         * Enqueues [callback] and returns the active generation if a new check job should be
         * launched, or `null` if joining an existing in-flight check. When [forceRestart] is true,
         * existing queued callbacks are preserved so earlier callers still receive the restarted
         * check's completion state.
         */
        @Synchronized
        fun enqueue(forceRestart: Boolean, callback: ((T) -> Unit)?): Long? {
            if (forceRestart && inFlight) {
                generation++
                inFlight = false
            }
            if (callback != null) {
                pending.add(callback)
            }
            if (inFlight) return null
            inFlight = true
            generation++
            return generation
        }

        @Synchronized
        fun complete(gen: Long): List<(T) -> Unit> {
            if (gen != generation) return emptyList()
            inFlight = false
            val copy = pending.toList()
            pending.clear()
            return copy
        }
    }

    private suspend fun Call.awaitResponse(): Response = suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { cancel() }
        enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (!cont.isCancelled) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    if (cont.isCancelled) response.close() else cont.resume(response)
                }
            }
        )
    }

    @Volatile private var downloadJob: Job? = null
    private val downloadGenCounter = AtomicLong(0L)
    private val resumeInstallInFlight = AtomicBoolean(false)
    private val initialized = AtomicBoolean(false)

    internal data class ArchivePackageVerification(
        val isAllowed: Boolean,
        val sideBySideInstall: Boolean,
        val reason: String? = null,
    )

    internal data class ArchiveVersionVerification(
        val isAllowed: Boolean,
        val reason: String? = null,
    )

    internal data class ArchiveSignatureVerification(
        val isTrusted: Boolean,
        val signatureDiffersFromInstalled: Boolean,
        val reason: String? = null,
    )

    internal fun normalizeValidSha256Hex(raw: String?): String? {
        val clean = raw?.trim()?.lowercase(Locale.ROOT) ?: return null
        return clean.takeIf { SHA256_HEX_REGEX.matches(it) }
    }

    internal fun isSafeExternalUpdateUrl(raw: String?): Boolean {
        val trimmed = raw?.trim().orEmpty()
        return trimmed.startsWith("https://", ignoreCase = true) &&
            !trimmed.any { it.isWhitespace() || it.isISOControl() }
    }

    /**
     * Validates that the downloaded APK's package name matches the expected Modex identity:
     * - Official release installs (`page.modex.app`) strictly require `page.modex.app`.
     * - Local `preview` (`page.modex.app.preview`) and `debug` installs may install the official
     *   `page.modex.app` release side-by-side (flagged via [ArchivePackageVerification.sideBySideInstall])
     *   or a matching local test package.
     */
    internal fun evaluateArchivePackageName(
        archivePackageName: String?,
        installedPackageName: String,
        isDebugBuild: Boolean,
    ): ArchivePackageVerification {
        val archivePkg = archivePackageName?.trim().orEmpty()
        if (archivePkg.isEmpty()) {
            return ArchivePackageVerification(
                isAllowed = false,
                sideBySideInstall = false,
                reason = "Archive package name missing",
            )
        }
        if (installedPackageName == OFFICIAL_APPLICATION_ID) {
            return if (archivePkg == OFFICIAL_APPLICATION_ID) {
                ArchivePackageVerification(isAllowed = true, sideBySideInstall = false)
            } else {
                ArchivePackageVerification(
                    isAllowed = false,
                    sideBySideInstall = false,
                    reason = "Archive package '$archivePkg' does not match official '$OFFICIAL_APPLICATION_ID'",
                )
            }
        }
        val isPreviewBuild = installedPackageName == "$OFFICIAL_APPLICATION_ID.preview"
        if (isDebugBuild || isPreviewBuild) {
            return when (archivePkg) {
                installedPackageName ->
                    ArchivePackageVerification(isAllowed = true, sideBySideInstall = false)
                OFFICIAL_APPLICATION_ID ->
                    ArchivePackageVerification(isAllowed = true, sideBySideInstall = true)
                else ->
                    ArchivePackageVerification(
                        isAllowed = false,
                        sideBySideInstall = false,
                        reason = "Unexpected archive package '$archivePkg'",
                    )
            }
        }
        return ArchivePackageVerification(
            isAllowed = false,
            sideBySideInstall = false,
            reason = "Unsupported installed package '$installedPackageName'",
        )
    }

    /**
     * Validates that the downloaded APK's manifest version matches the expected release version and
     * cannot roll back or replay an older/equal officially signed APK (e.g. via a spoofed mirror
     * `checksums.txt`).
     */
    internal fun evaluateArchiveVersion(
        archiveVersionName: String?,
        archiveVersionCode: Long?,
        expectedReleaseVersionName: String,
        installedVersionName: String,
        installedVersionCode: Long,
        sideBySideInstall: Boolean,
    ): ArchiveVersionVerification {
        val rawArchiveVer = archiveVersionName?.trim().orEmpty()
        if (rawArchiveVer.isEmpty()) {
            return ArchiveVersionVerification(
                isAllowed = false,
                reason = "Archive versionName missing",
            )
        }
        if (archiveVersionCode == null || archiveVersionCode <= 0L) {
            return ArchiveVersionVerification(
                isAllowed = false,
                reason = "Archive versionCode missing or invalid ($archiveVersionCode)",
            )
        }
        val archiveVer = AppUpdateParser.normalizeVersion(rawArchiveVer)
        val expectedVer = AppUpdateParser.normalizeVersion(expectedReleaseVersionName)
        if (expectedVer.isEmpty() || !archiveVer.equals(expectedVer, ignoreCase = true)) {
            return ArchiveVersionVerification(
                isAllowed = false,
                reason = "Archive version '$archiveVer' does not match expected release '$expectedVer'",
            )
        }
        if (!AppUpdateParser.isNewerVersion(archiveVer, installedVersionName)) {
            return ArchiveVersionVerification(
                isAllowed = false,
                reason = "Archive version '$archiveVer' is not newer than installed '$installedVersionName'",
            )
        }
        if (!sideBySideInstall && installedVersionCode > 0L && archiveVersionCode <= installedVersionCode) {
            return ArchiveVersionVerification(
                isAllowed = false,
                reason = "Archive versionCode ($archiveVersionCode) is not newer than installed ($installedVersionCode)",
            )
        }
        return ArchiveVersionVerification(isAllowed = true)
    }

    /**
     * Fail-closed signing certificate pinning evaluation:
     * - Empty / unreadable archive signers always fail closed.
     * - Release & preview builds strictly require [OFFICIAL_RELEASE_CERT_SHA256].
     * - Debug builds additionally allow matching the currently installed debug cert when updating
     *   in place for local testing.
     */
    internal fun evaluateArchiveSigningCertificates(
        archiveDigests: Set<String>,
        installedDigests: Set<String>,
        isDebugBuild: Boolean,
        sideBySideInstall: Boolean = false,
    ): ArchiveSignatureVerification {
        val normalizedArchive = archiveDigests.mapNotNull { normalizeValidSha256Hex(it) }.toSet()
        if (normalizedArchive.isEmpty()) {
            return ArchiveSignatureVerification(
                isTrusted = false,
                signatureDiffersFromInstalled = false,
                reason = "Archive signing certificate missing or unreadable",
            )
        }
        val normalizedInstalled =
            installedDigests.mapNotNull { normalizeValidSha256Hex(it) }.toSet()
        val signedByOfficial = normalizedArchive.contains(OFFICIAL_RELEASE_CERT_SHA256)
        val allowedDebugMatch =
            isDebugBuild &&
                !sideBySideInstall &&
                normalizedInstalled.isNotEmpty() &&
                normalizedInstalled.intersect(normalizedArchive).isNotEmpty()

        if (!signedByOfficial && !allowedDebugMatch) {
            return ArchiveSignatureVerification(
                isTrusted = false,
                signatureDiffersFromInstalled = false,
                reason = "Archive signing certificate does not match pinned official release key",
            )
        }

        val differsFromInstalled =
            !sideBySideInstall &&
                signedByOfficial &&
                normalizedInstalled.isNotEmpty() &&
                normalizedInstalled.intersect(normalizedArchive).isEmpty()

        return ArchiveSignatureVerification(
            isTrusted = true,
            signatureDiffersFromInstalled = differsFromInstalled,
        )
    }

    internal fun readBoundedUtf8Body(
        input: InputStream,
        maxBytes: Int = MAX_METADATA_BODY_BYTES,
    ): String {
        val limit = maxBytes.coerceAtLeast(1)
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        var total = 0
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            if (n == 0) continue
            total += n
            if (total > limit) {
                throw IOException("Metadata response exceeds $limit bytes")
            }
            out.write(buf, 0, n)
        }
        return out.toString(Charsets.UTF_8.name())
    }

    private fun readBoundedResponseText(
        body: ResponseBody?,
        maxBytes: Int = MAX_METADATA_BODY_BYTES,
    ): String? {
        if (body == null) return null
        val declared = body.contentLength()
        if (declared > maxBytes.toLong()) {
            throw IOException("Metadata response Content-Length ($declared) exceeds $maxBytes bytes")
        }
        return body.byteStream().use { readBoundedUtf8Body(it, maxBytes) }
    }

    private val sharedUpdaterPool: ConnectionPool by lazy {
        ConnectionPool(4, 30, TimeUnit.SECONDS)
    }

    internal val probeClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectionPool(sharedUpdaterPool)
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(6, TimeUnit.SECONDS)
            .callTimeout(10, TimeUnit.SECONDS)
            .followRedirects(true)
            // Never permit HTTPS -> HTTP downgrade redirects from GitHub or third-party mirrors.
            .followSslRedirects(false)
            .build()
    }

    internal val downloadClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectionPool(sharedUpdaterPool)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(10, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .followRedirects(true)
            // Never permit HTTPS -> HTTP downgrade redirects during APK downloads.
            .followSslRedirects(false)
            .build()
    }

    internal fun resolveSafeUpdateFile(updatesDir: File, rawFileName: String): File? {
        val safeName = AppUpdateParser.sanitizeApkFileName(rawFileName) ?: return null
        val candidate = File(updatesDir, safeName)
        return runCatching {
            if (candidate.canonicalFile.parentFile == updatesDir.canonicalFile) candidate else null
        }.getOrNull()
    }

    private data class DownloadCandidate(
        val url: String,
        val usingMirror: Boolean,
    )

    private class RacedStream(
        val candidate: DownloadCandidate,
        val call: Call,
        val response: Response,
        val input: InputStream,
        val prologue: ByteArray,
        val prologueLength: Int,
        val contentLength: Long,
        val prologueElapsedMs: Long,
    ) {
        fun closeQuietly() {
            runCatching { input.close() }
            runCatching { response.close() }
            runCatching { call.cancel() }
        }
    }

    /**
     * Initializes the updater at Application startup, cleans stale APK files, and registers
     * the updates cache directory with [ModexCache] so storage accounting stays accurate.
     */
    fun init(context: Context) {
        if (!isSupported) return
        val appContext = context.applicationContext ?: context
        if (!initialized.compareAndSet(false, true)) return
        ModexCache.registerExtraCache(
            id = "app_updates",
            sizeProvider = {
                val dir = File(appContext.cacheDir, UPDATES_SUBDIR)
                if (dir.isDirectory) {
                    dir.listFiles()?.sumOf { if (it.isFile) it.length() else 0L } ?: 0L
                } else {
                    0L
                }
            },
            clearAll = {
                if (_state.value !is AppUpdateState.Downloading) {
                    val dir = File(appContext.cacheDir, UPDATES_SUBDIR)
                    if (dir.isDirectory) {
                        dir.listFiles()?.forEach { runCatching { it.delete() } }
                    }
                    when (val cur = _state.value) {
                        is AppUpdateState.ReadyToInstall ->
                            _state.value = AppUpdateState.Available(cur.release)
                        is AppUpdateState.NeedsInstallPermission ->
                            _state.value = AppUpdateState.Available(cur.release)
                        else -> Unit
                    }
                }
            },
        )
        cleanupOldApks(appContext)
    }

    fun cleanupOldApks(context: Context) {
        if (!isSupported) return
        val appContext = context.applicationContext ?: context
        scope.launch {
            runCatching {
                val dir = File(appContext.cacheDir, UPDATES_SUBDIR)
                if (dir.exists() && dir.isDirectory) {
                    val currentVer = getInstalledVersionName(appContext)
                    dir.listFiles()?.forEach { file ->
                        val fileVer = AppUpdateParser.extractVersionFromApkFileName(file.name)
                        if (
                            file.name.endsWith(".tmp") ||
                                fileVer == null ||
                                !AppUpdateParser.isNewerVersion(fileVer, currentVer)
                        ) {
                            file.delete()
                        }
                    }
                }
            }
        }
    }

    /**
     * Silent throttled background check (at most once per 6h). Never surfaces errors to the user.
     */
    fun checkInBackgroundIfNeeded(context: Context) {
        if (!isSupported) return
        val appContext = context.applicationContext ?: context
        cleanupOldApks(appContext)

        val currentState = _state.value
        if (
            currentState is AppUpdateState.Checking ||
                currentState is AppUpdateState.Downloading ||
                currentState is AppUpdateState.Available ||
                currentState is AppUpdateState.ReadyToInstall ||
                currentState is AppUpdateState.NeedsInstallPermission
        ) {
            return
        }

        val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val lastCheck = prefs.getLong(KEY_LAST_CHECK_MS, 0L)
        val now = System.currentTimeMillis()
        if (now - lastCheck < BACKGROUND_CHECK_INTERVAL_MS) {
            return
        }

        checkNow(appContext, silent = true)
    }

    /**
     * Called when the foreground Activity resumes (e.g. after returning from Android's
     * "Allow from this source" settings page). Automatically resumes pending installation once
     * permission is granted.
     */
    fun onAppResumed(context: Context) {
        if (!isSupported) return
        val appContext = context.applicationContext ?: context
        if (
            _state.value is AppUpdateState.NeedsInstallPermission &&
                appContext.packageManager.canRequestPackageInstalls()
        ) {
            resumePendingInstall(appContext)
        }
    }

    /**
     * Checks GitHub Releases `/releases/latest` (with automatic multi-mirror `checksums.txt`
     * fallback for regions where GitHub API is unreachable).
     */
    fun checkNow(
        context: Context,
        silent: Boolean = false,
        forceRestart: Boolean = false,
        onComplete: ((AppUpdateState) -> Unit)? = null,
    ) {
        if (!isSupported) {
            onComplete?.invoke(AppUpdateState.Idle)
            return
        }
        val appContext = context.applicationContext ?: context
        val currentState = _state.value
        if (currentState is AppUpdateState.Downloading) {
            onComplete?.invoke(currentState)
            return
        }
        synchronized(checkJobLock) {
            if (forceRestart && checkCallbackQueue.isInFlight()) {
                checkJob?.cancel()
                checkJob = null
            }
            val checkGen =
                checkCallbackQueue.enqueue(forceRestart = forceRestart, callback = onComplete)
            if (checkGen == null) {
                if (!silent && _state.value !is AppUpdateState.Checking) {
                    _state.value = AppUpdateState.Checking
                }
                return
            }
            if (!silent) {
                _state.value = AppUpdateState.Checking
            }
            checkJob =
                scope.launch {
                    var completedState: AppUpdateState? = null
                    try {
                        val installedVersion = getInstalledVersionName(appContext)
                        val result = fetchLatestRelease()
                        if (!checkCallbackQueue.isCurrent(checkGen)) return@launch
                        val now = System.currentTimeMillis()
                        appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit {
                            putLong(KEY_LAST_CHECK_MS, now)
                        }

                        val nextState: AppUpdateState =
                            result.fold(
                                onSuccess = { release ->
                                    if (
                                        AppUpdateParser.isNewerVersion(
                                            release.versionName,
                                            installedVersion,
                                        )
                                    ) {
                                        val updatesDir = File(appContext.cacheDir, UPDATES_SUBDIR)
                                        val cachedApk =
                                            resolveSafeUpdateFile(updatesDir, release.apkFileName)
                                        if (cachedApk != null && cachedApk.exists()) {
                                            val expectedSha =
                                                normalizeValidSha256Hex(release.expectedSha256)
                                            val pkgCheck = verifyApkPackage(appContext, cachedApk)
                                            val verCheck =
                                                if (pkgCheck.isAllowed) {
                                                    verifyApkVersion(
                                                        appContext,
                                                        cachedApk,
                                                        release = release,
                                                        sideBySideInstall =
                                                            pkgCheck.sideBySideInstall,
                                                    )
                                                } else {
                                                    ArchiveVersionVerification(
                                                        isAllowed = false,
                                                        reason = pkgCheck.reason,
                                                    )
                                                }
                                            if (
                                                expectedSha == null ||
                                                    !pkgCheck.isAllowed ||
                                                    !verCheck.isAllowed ||
                                                    !verifyApkSha256(cachedApk, expectedSha)
                                            ) {
                                                Log.e(
                                                    TAG,
                                                    "Cached APK failed SHA-256/package/version verification (pkg=${pkgCheck.reason}, ver=${verCheck.reason}); deleting ${cachedApk.name}",
                                                )
                                                cachedApk.delete()
                                                AppUpdateState.Error(
                                                    message =
                                                        "安装包校验未通过，请重试或前往 GitHub 手动下载".loc,
                                                    release = release,
                                                )
                                            } else {
                                                val sigCheck =
                                                    verifyArchiveSigningCertificate(
                                                        appContext,
                                                        cachedApk,
                                                        sideBySideInstall =
                                                            pkgCheck.sideBySideInstall,
                                                    )
                                                if (!sigCheck.isTrusted) {
                                                    Log.e(
                                                        TAG,
                                                        "Cached APK failed signing certificate pinning: ${sigCheck.reason}",
                                                    )
                                                    cachedApk.delete()
                                                    AppUpdateState.Error(
                                                        message =
                                                            "安装包签名校验未通过，已删除并取消安装，请前往 GitHub 官方发布页下载".loc,
                                                        release = release,
                                                    )
                                                } else {
                                                    AppUpdateState.ReadyToInstall(
                                                        release = release,
                                                        apkFilePath = cachedApk.absolutePath,
                                                        signatureDiffers =
                                                            sigCheck.signatureDiffersFromInstalled,
                                                        sideBySideInstall =
                                                            pkgCheck.sideBySideInstall,
                                                    )
                                                }
                                            }
                                        } else {
                                            AppUpdateState.Available(release)
                                        }
                                    } else {
                                        AppUpdateState.UpToDate(installedVersion, now)
                                    }
                                },
                                onFailure = { err ->
                                    Log.w(TAG, "Update check failed (silent=$silent): ${err.message}")
                                    if (silent && _state.value !is AppUpdateState.Checking) {
                                        _state.value
                                    } else {
                                        AppUpdateState.Error("检查更新失败，请稍后重试".loc)
                                    }
                                },
                            )

                        if (!checkCallbackQueue.isCurrent(checkGen)) return@launch
                        _state.value = nextState
                        completedState = nextState
                    } finally {
                        val callbacks = checkCallbackQueue.complete(checkGen)
                        if (callbacks.isNotEmpty()) {
                            val dispatchState = completedState ?: _state.value
                            withContext(NonCancellable + Dispatchers.Main) {
                                callbacks.forEach { cb -> runCatching { cb(dispatchState) } }
                            }
                        }
                    }
                }
        }
    }

    fun downloadAndInstall(context: Context, release: AppReleaseInfo) {
        if (!isSupported) return
        val appContext = context.applicationContext ?: context
        val gen = downloadGenCounter.incrementAndGet()
        downloadJob?.cancel()
        downloadJob =
            scope.launch {
                val updatesDir = File(appContext.cacheDir, UPDATES_SUBDIR).apply { mkdirs() }
                val targetFile = resolveSafeUpdateFile(updatesDir, release.apkFileName)
                if (targetFile == null) {
                    Log.e(TAG, "Refusing APK download: unsafe apkFileName=${release.apkFileName}")
                    if (downloadGenCounter.get() == gen) {
                        _state.value =
                            AppUpdateState.Error(
                                message = "安装包校验未通过，请重试或前往 GitHub 手动下载".loc,
                                release = release,
                            )
                    }
                    return@launch
                }
                val tempFile = File(updatesDir, "${targetFile.name}.$gen.tmp")
                try {
                    // Clear stale completed APKs (leave active generation's temp file untouched).
                    updatesDir.listFiles()?.forEach { file ->
                        if (file.name != tempFile.name && !file.name.endsWith(".tmp")) {
                            runCatching { file.delete() }
                        }
                    }

                    val expectedHash = normalizeValidSha256Hex(release.expectedSha256)
                    if (expectedHash == null) {
                        Log.e(
                            TAG,
                            "Refusing APK download: release ${release.versionName} missing valid 64-char SHA-256",
                        )
                        if (downloadGenCounter.get() == gen) {
                            _state.value =
                                AppUpdateState.Error(
                                    message = "安装包校验未通过，请重试或前往 GitHub 手动下载".loc,
                                    release = release,
                                )
                        }
                        return@launch
                    }

                    val allCandidates = buildDownloadCandidates(release)
                    val failedUrls = LinkedHashSet<String>()

                    var lastError: Throwable? = null
                    var checksumMismatchCount = 0
                    var downloadedSha256: String? = null

                    while (failedUrls.size < allCandidates.size) {
                        if (downloadGenCounter.get() != gen) return@launch
                        val remaining = allCandidates.filter { it.url !in failedUrls }
                        if (remaining.isEmpty()) break
                        val wave = remaining.take(RACE_WAVE_SIZE)

                        if (downloadGenCounter.get() == gen) {
                            _state.value =
                                AppUpdateState.Downloading(
                                    release = release,
                                    downloadedBytes = 0L,
                                    totalBytes = release.sizeBytes,
                                    usingMirror = release.usedMirrorForCheck,
                                    speedBytesPerSec = 0L,
                                    selectingChannel = true,
                                )
                        }

                        val raced =
                            raceForFastestStream(wave, preferMirror = release.usedMirrorForCheck)
                        if (raced == null) {
                            wave.forEach { failedUrls.add(it.url) }
                            lastError = IOException("All candidates in wave failed or timed out")
                            continue
                        }

                        val hasBackupCandidates =
                            allCandidates.any {
                                it.url != raced.candidate.url && it.url !in failedUrls
                            }

                        try {
                            val sha256 =
                                streamFromRacedWithWatchdog(
                                    raced = raced,
                                    tempFile = tempFile,
                                    release = release,
                                    hasBackupCandidates = hasBackupCandidates,
                                    expectedGen = gen,
                                )
                            if (!sha256.equals(expectedHash, ignoreCase = true)) {
                                Log.e(
                                    TAG,
                                    "APK SHA-256 mismatch from ${raced.candidate.url}! expected=$expectedHash actual=$sha256",
                                )
                                checksumMismatchCount++
                                runCatching { tempFile.delete() }
                                failedUrls.add(raced.candidate.url)
                                lastError = IOException("SHA-256 mismatch")
                                continue
                            }
                            downloadedSha256 = sha256
                            lastError = null
                            break
                        } catch (ce: CancellationException) {
                            throw ce
                        } catch (e: Exception) {
                            Log.w(
                                TAG,
                                "APK stream failed (mirror=${raced.candidate.usingMirror}, url=${raced.candidate.url}): ${e.message}",
                            )
                            runCatching { tempFile.delete() }
                            failedUrls.add(raced.candidate.url)
                            lastError = e
                        } finally {
                            raced.closeQuietly()
                        }
                    }

                    if (downloadGenCounter.get() != gen) return@launch

                    if (lastError != null || downloadedSha256 == null || !tempFile.exists()) {
                        val errMsg =
                            if (
                                checksumMismatchCount > 0 &&
                                    checksumMismatchCount == failedUrls.size
                            ) {
                                "安装包校验未通过，请重试或前往 GitHub 手动下载".loc
                            } else {
                                "下载安装包失败，请检查网络或前往浏览器下载".loc
                            }
                        if (downloadGenCounter.get() == gen) {
                            _state.value = AppUpdateState.Error(message = errMsg, release = release)
                        }
                        return@launch
                    }

                    if (!tempFile.renameTo(targetFile)) {
                        tempFile.copyTo(targetFile, overwrite = true)
                        runCatching { tempFile.delete() }
                    }

                    if (downloadGenCounter.get() != gen) return@launch

                    // 2. Verify APK package name and manifest version (anti-rollback).
                    val pkgCheck = verifyApkPackage(appContext, targetFile)
                    if (!pkgCheck.isAllowed) {
                        Log.e(TAG, "Downloaded APK failed package verification: ${pkgCheck.reason}")
                        runCatching { targetFile.delete() }
                        if (downloadGenCounter.get() == gen) {
                            _state.value =
                                AppUpdateState.Error(
                                    message = "安装包结构异常，已取消安装".loc,
                                    release = release,
                                )
                        }
                        return@launch
                    }
                    val verCheck =
                        verifyApkVersion(
                            appContext,
                            targetFile,
                            release = release,
                            sideBySideInstall = pkgCheck.sideBySideInstall,
                        )
                    if (!verCheck.isAllowed) {
                        Log.e(TAG, "Downloaded APK failed version verification: ${verCheck.reason}")
                        runCatching { targetFile.delete() }
                        if (downloadGenCounter.get() == gen) {
                            _state.value =
                                AppUpdateState.Error(
                                    message = "安装包校验未通过，请重试或前往 GitHub 手动下载".loc,
                                    release = release,
                                )
                        }
                        return@launch
                    }

                    // 3. Fail-closed signing certificate pinning verification.
                    val sigVerification =
                        verifyArchiveSigningCertificate(
                            appContext,
                            targetFile,
                            sideBySideInstall = pkgCheck.sideBySideInstall,
                        )
                    if (!sigVerification.isTrusted) {
                        Log.e(
                            TAG,
                            "Downloaded APK failed signing certificate pinning: ${sigVerification.reason}",
                        )
                        runCatching { targetFile.delete() }
                        if (downloadGenCounter.get() == gen) {
                            _state.value =
                                AppUpdateState.Error(
                                    message =
                                        "安装包签名校验未通过，已删除并取消安装，请前往 GitHub 官方发布页下载".loc,
                                    release = release,
                                )
                        }
                        return@launch
                    }

                    // 4. Check Android unknown-sources permission before triggering system installer.
                    if (!appContext.packageManager.canRequestPackageInstalls()) {
                        if (downloadGenCounter.get() == gen) {
                            _state.value =
                                AppUpdateState.NeedsInstallPermission(
                                    release = release,
                                    apkFilePath = targetFile.absolutePath,
                                    signatureDiffers =
                                        sigVerification.signatureDiffersFromInstalled,
                                    sideBySideInstall = pkgCheck.sideBySideInstall,
                                )
                        }
                        return@launch
                    }

                    if (downloadGenCounter.get() != gen) return@launch

                    _state.value =
                        AppUpdateState.ReadyToInstall(
                            release = release,
                            apkFilePath = targetFile.absolutePath,
                            signatureDiffers = sigVerification.signatureDiffersFromInstalled,
                            sideBySideInstall = pkgCheck.sideBySideInstall,
                        )
                    val launched =
                        withContext(Dispatchers.Main) {
                            launchSystemInstaller(appContext, targetFile)
                        }
                    if (!launched && downloadGenCounter.get() == gen) {
                        _state.value =
                            AppUpdateState.Error(
                                message = "无法拉起系统安装器，请前往浏览器下载后手动安装".loc,
                                release = release,
                            )
                    }
                } catch (ce: CancellationException) {
                    runCatching { tempFile.delete() }
                    if (downloadGenCounter.get() == gen) {
                        _state.value = AppUpdateState.Available(release)
                    }
                    throw ce
                } catch (e: Exception) {
                    Log.w(TAG, "Unexpected APK download/install failure: ${e.message}")
                    runCatching { tempFile.delete() }
                    if (downloadGenCounter.get() == gen) {
                        _state.value =
                            AppUpdateState.Error(
                                message = "下载安装包失败，请检查网络或前往浏览器下载".loc,
                                release = release,
                            )
                    }
                }
            }
    }

    fun cancelDownload() {
        downloadGenCounter.incrementAndGet()
        downloadJob?.cancel()
        downloadJob = null
        val cur = _state.value
        if (cur is AppUpdateState.Downloading) {
            _state.value = AppUpdateState.Available(cur.release)
        }
    }

    fun openInstallPermissionSettings(context: Context) {
        if (!isSupported) return
        val intent =
            Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    "package:${context.packageName}".toUri(),
                )
                .apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        runCatching { context.startActivity(intent) }
    }

    fun resumePendingInstall(context: Context): Boolean {
        if (!isSupported) return false
        val appContext = context.applicationContext ?: context
        val (release, path) =
            when (val cur = _state.value) {
                is AppUpdateState.ReadyToInstall -> cur.release to cur.apkFilePath
                is AppUpdateState.NeedsInstallPermission -> cur.release to cur.apkFilePath
                else -> return false
            }
        if (!resumeInstallInFlight.compareAndSet(false, true)) {
            return true
        }
        scope.launch {
            try {
                val updatesDir = File(appContext.cacheDir, UPDATES_SUBDIR)
                val apkFile = File(path)
                val insideUpdatesDir =
                    runCatching {
                            apkFile.canonicalFile.parentFile == updatesDir.canonicalFile
                        }
                        .getOrDefault(false)
                if (!insideUpdatesDir || !apkFile.exists()) {
                    _state.value = AppUpdateState.Available(release)
                    return@launch
                }
                val expectedSha = normalizeValidSha256Hex(release.expectedSha256)
                val pkgCheck = verifyApkPackage(appContext, apkFile)
                val verCheck =
                    if (pkgCheck.isAllowed) {
                        verifyApkVersion(
                            appContext,
                            apkFile,
                            release = release,
                            sideBySideInstall = pkgCheck.sideBySideInstall,
                        )
                    } else {
                        ArchiveVersionVerification(isAllowed = false, reason = pkgCheck.reason)
                    }
                if (
                    expectedSha == null ||
                        !pkgCheck.isAllowed ||
                        !verCheck.isAllowed ||
                        !verifyApkSha256(apkFile, expectedSha)
                ) {
                    Log.e(
                        TAG,
                        "Pending APK failed fail-closed integrity verification before install (pkg=${pkgCheck.reason}, ver=${verCheck.reason}); deleting ${apkFile.name}",
                    )
                    apkFile.delete()
                    _state.value =
                        AppUpdateState.Error(
                            message = "安装包校验未通过，请重试或前往 GitHub 手动下载".loc,
                            release = release,
                        )
                    return@launch
                }
                val sigCheck =
                    verifyArchiveSigningCertificate(
                        appContext,
                        apkFile,
                        sideBySideInstall = pkgCheck.sideBySideInstall,
                    )
                if (!sigCheck.isTrusted) {
                    Log.e(
                        TAG,
                        "Pending APK failed signing certificate pinning before install: ${sigCheck.reason}",
                    )
                    apkFile.delete()
                    _state.value =
                        AppUpdateState.Error(
                            message =
                                "安装包签名校验未通过，已删除并取消安装，请前往 GitHub 官方发布页下载".loc,
                            release = release,
                        )
                    return@launch
                }
                withContext(Dispatchers.Main.immediate) {
                    if (!appContext.packageManager.canRequestPackageInstalls()) {
                        openInstallPermissionSettings(appContext)
                    } else {
                        _state.value =
                            AppUpdateState.ReadyToInstall(
                                release = release,
                                apkFilePath = path,
                                signatureDiffers = sigCheck.signatureDiffersFromInstalled,
                                sideBySideInstall = pkgCheck.sideBySideInstall,
                            )
                        val launched = launchSystemInstaller(appContext, apkFile)
                        if (!launched) {
                            _state.value =
                                AppUpdateState.Error(
                                    message = "无法拉起系统安装器，请前往浏览器下载后手动安装".loc,
                                    release = release,
                                )
                        }
                    }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: Exception) {
                Log.e(TAG, "Failed to verify/resume pending APK install: ${e.message}")
                _state.value =
                    AppUpdateState.Error(
                        message = "安装包校验未通过，请重试或前往 GitHub 手动下载".loc,
                        release = release,
                    )
            } finally {
                resumeInstallInFlight.set(false)
            }
        }
        return true
    }

    fun dismissError() {
        val cur = _state.value
        if (cur is AppUpdateState.Error) {
            _state.value =
                if (cur.release != null) {
                    AppUpdateState.Available(cur.release)
                } else {
                    AppUpdateState.Idle
                }
        }
    }

    private fun launchSystemInstaller(context: Context, apkFile: File): Boolean {
        return runCatching {
                val contentUri =
                    FileProvider.getUriForFile(
                        context,
                        "${context.packageName}.exports",
                        apkFile,
                    )
                val intent =
                    Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(contentUri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                context.startActivity(intent)
                true
            }
            .onFailure { e -> Log.e(TAG, "Failed to start system APK installer: ${e.message}") }
            .getOrDefault(false)
    }

    private fun buildDownloadCandidates(release: AppReleaseInfo): List<DownloadCandidate> {
        val direct = DownloadCandidate(release.directDownloadUrl, usingMirror = false)
        val mirrorUrls =
            release.mirrorDownloadUrls
                .ifEmpty { AppUpdateParser.buildMirrorUrls(release.directDownloadUrl) }
                .ifEmpty { listOf(release.mirrorDownloadUrl) }
                .filter { it.isNotBlank() && it != release.directDownloadUrl }
                .distinct()
        val mirrors = mirrorUrls.map { DownloadCandidate(it, usingMirror = true) }
        return if (release.usedMirrorForCheck) {
            mirrors + direct
        } else {
            listOf(direct) + mirrors
        }
    }

    private suspend fun fetchLatestRelease(): Result<AppReleaseInfo> {
        // 1. Primary: Official GitHub Releases API (already carries official asset SHA-256 `digest`).
        val directResult = runCatching {
            val req =
                Request.Builder()
                    .url(AppUpdateParser.GITHUB_LATEST_API_URL)
                    .header("Accept", "application/vnd.github+json")
                    .header("User-Agent", USER_AGENT)
                    .build()
            probeClient.newCall(req).awaitResponse().use { resp ->
                if (!resp.isSuccessful) error("HTTP ${resp.code}")
                val body = readBoundedResponseText(resp.body).orEmpty()
                val (release, checksumsUrl) =
                    AppUpdateParser.parseGitHubRelease(body)
                        ?: error("No APK asset in latest release")
                val resolved =
                    if (normalizeValidSha256Hex(release.expectedSha256) != null) {
                        release
                    } else {
                        val sha256 =
                            checksumsUrl
                                ?.let { fetchTextOrNull(it) }
                                ?.let {
                                    AppUpdateParser.parseApkChecksum(
                                            checksumsText = it,
                                            preferredFileName = release.apkFileName,
                                        )
                                        ?.second
                                }
                        release.copy(expectedSha256 = sha256)
                    }
                if (normalizeValidSha256Hex(resolved.expectedSha256) == null) {
                    error("GitHub release missing valid SHA-256 checksum")
                }
                resolved
            }
        }
        directResult.exceptionOrNull()?.let { if (it is CancellationException) throw it }
        if (directResult.isSuccess) return directResult

        // 2. Fallback: Race China mirrors for `checksums.txt` (+ `docs/releases/vX.Y.Z.md`).
        val mirrorResult = runCatching {
            val checksumsText =
                fetchFirstText(AppUpdateParser.buildLatestChecksumsMirrorUrls()) { text ->
                    AppUpdateParser.buildReleaseFromChecksums(text) != null
                } ?: error("Mirror checksums unavailable")
            val parsedBase =
                AppUpdateParser.buildReleaseFromChecksums(checksumsText)
                    ?: error("Could not parse APK release from mirror checksums")
            if (normalizeValidSha256Hex(parsedBase.expectedSha256) == null) {
                error("Mirror checksums missing valid SHA-256")
            }
            val notesText =
                fetchFirstText(AppUpdateParser.buildReleaseNotesMirrorUrls(parsedBase.tagName)) {
                        text ->
                        text.isNotBlank() &&
                            !text.trimStart().startsWith("<!DOCTYPE", ignoreCase = true) &&
                            !text.trimStart().startsWith("<html", ignoreCase = true)
                    }
                    .orEmpty()
            parsedBase.copy(releaseNotes = notesText.trim())
        }
        mirrorResult.exceptionOrNull()?.let { if (it is CancellationException) throw it }
        return mirrorResult
    }

    private suspend fun fetchTextOrNull(url: String): String? {
        return try {
            val req = Request.Builder().url(url).header("User-Agent", USER_AGENT).build()
            probeClient.newCall(req).awaitResponse().use { resp ->
                if (!resp.isSuccessful) return null
                readBoundedResponseText(resp.body)
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Exception) {
            null
        }
    }

    private suspend fun fetchFirstText(
        urls: List<String>,
        validator: (String) -> Boolean,
    ): String? = coroutineScope {
        if (urls.isEmpty()) return@coroutineScope null
        val resultDeferred = CompletableDeferred<String?>()
        val activeCalls = CopyOnWriteArrayList<Call>()
        val remaining = AtomicInteger(urls.size)

        val jobs =
            urls.map { url ->
                launch(Dispatchers.IO) {
                    try {
                        if (resultDeferred.isCompleted) return@launch
                        val req =
                            Request.Builder().url(url).header("User-Agent", USER_AGENT).build()
                        val createdCall = probeClient.newCall(req)
                        activeCalls.add(createdCall)
                        if (resultDeferred.isCompleted) {
                            createdCall.cancel()
                            return@launch
                        }
                        createdCall.awaitResponse().use { resp ->
                            if (!resp.isSuccessful) return@launch
                            val text = readBoundedResponseText(resp.body) ?: return@launch
                            if (validator(text)) {
                                resultDeferred.complete(text)
                            }
                        }
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (_: Exception) {
                        // Try other mirrors
                    } finally {
                        if (remaining.decrementAndGet() == 0 && !resultDeferred.isCompleted) {
                            resultDeferred.complete(null)
                        }
                    }
                }
            }

        try {
            withTimeoutOrNull(8_000L) { resultDeferred.await() }
        } finally {
            resultDeferred.complete(null)
            jobs.forEach { it.cancel() }
            activeCalls.forEach { runCatching { it.cancel() } }
        }
    }

    private fun hasApkZipMagic(bytes: ByteArray, length: Int): Boolean {
        return length >= 4 &&
            bytes[0] == 0x50.toByte() &&
            bytes[1] == 0x4B.toByte() &&
            bytes[2] == 0x03.toByte() &&
            bytes[3] == 0x04.toByte()
    }

    /**
     * Races candidate channels in parallel and picks the first one that delivers a real 64 KB
     * APK/ZIP prologue (`PK\x03\x04`). Winning connection stays open so zero bytes or RTT are wasted.
     */
    private suspend fun raceForFastestStream(
        candidates: List<DownloadCandidate>,
        preferMirror: Boolean,
    ): RacedStream? = coroutineScope {
        if (candidates.isEmpty()) return@coroutineScope null
        val winnerDeferred = CompletableDeferred<RacedStream?>()
        val winningStream = AtomicReference<RacedStream?>(null)
        val raceClosed = AtomicBoolean(false)
        val activeCalls = CopyOnWriteArrayList<Call>()
        val remaining = AtomicInteger(candidates.size)
        val hasDirect = candidates.any { !it.usingMirror }
        val hasMirror = candidates.any { it.usingMirror }

        val racerJobs =
            candidates.map { candidate ->
                launch(Dispatchers.IO) {
                    var resp: Response? = null
                    var call: Call? = null
                    var ownershipTransferred = false
                    try {
                        if (!preferMirror && candidate.usingMirror && hasDirect) {
                            delay(DIRECT_HEAD_START_MS)
                        } else if (preferMirror && !candidate.usingMirror && hasMirror) {
                            delay(MIRROR_HEAD_START_MS)
                        }
                        if (winnerDeferred.isCompleted || raceClosed.get()) return@launch

                        val req =
                            Request.Builder()
                                .url(candidate.url)
                                .header("User-Agent", USER_AGENT)
                                .build()
                        val createdCall = downloadClient.newCall(req)
                        call = createdCall
                        activeCalls.add(createdCall)
                        if (winnerDeferred.isCompleted || raceClosed.get()) {
                            createdCall.cancel()
                            return@launch
                        }

                        val startMs = System.currentTimeMillis()
                        val response = createdCall.execute()
                        resp = response
                        if (!response.isSuccessful) {
                            return@launch
                        }
                        val contentType = response.header("Content-Type").orEmpty()
                        if (contentType.contains("text/html", ignoreCase = true)) {
                            return@launch
                        }
                        val body = response.body ?: return@launch
                        val declaredLen = body.contentLength()
                        if (declaredLen > MAX_APK_DOWNLOAD_BYTES) {
                            return@launch
                        }
                        val input = body.byteStream()
                        val prologue = ByteArray(RACE_PROLOGUE_BYTES)
                        var readTotal = 0
                        while (readTotal < RACE_PROLOGUE_BYTES) {
                            if (winnerDeferred.isCompleted || raceClosed.get() || !isActive) {
                                return@launch
                            }
                            val n = input.read(prologue, readTotal, RACE_PROLOGUE_BYTES - readTotal)
                            if (n < 0) break
                            if (n > 0) {
                                readTotal += n
                                if (readTotal >= 4 && !hasApkZipMagic(prologue, readTotal)) {
                                    return@launch
                                }
                            }
                        }
                        if (readTotal < 4 || !hasApkZipMagic(prologue, readTotal)) {
                            return@launch
                        }

                        val elapsedMs = (System.currentTimeMillis() - startMs).coerceAtLeast(1L)
                        val stream =
                            RacedStream(
                                candidate = candidate,
                                call = createdCall,
                                response = response,
                                input = input,
                                prologue = prologue,
                                prologueLength = readTotal,
                                contentLength = body.contentLength(),
                                prologueElapsedMs = elapsedMs,
                            )
                        if (!raceClosed.get() && winningStream.compareAndSet(null, stream)) {
                            ownershipTransferred = true
                            if (raceClosed.get()) {
                                if (winningStream.compareAndSet(stream, null)) {
                                    stream.closeQuietly()
                                }
                            } else {
                                winnerDeferred.complete(stream)
                            }
                        } else {
                            ownershipTransferred = true
                            stream.closeQuietly()
                        }
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (e: Exception) {
                        Log.d(TAG, "Race candidate failed (${candidate.url}): ${e.message}")
                    } finally {
                        if (!ownershipTransferred) {
                            runCatching { resp?.close() }
                            runCatching { call?.cancel() }
                        }
                        if (remaining.decrementAndGet() == 0 && !winnerDeferred.isCompleted) {
                            winnerDeferred.complete(null)
                        }
                    }
                }
            }

        var handedOff = false
        try {
            val winner = withTimeoutOrNull(RACE_TIMEOUT_MS) { winnerDeferred.await() }
            raceClosed.set(true)
            winnerDeferred.complete(null)
            val claimed =
                if (winner != null && winningStream.compareAndSet(winner, null)) {
                    handedOff = true
                    winner
                } else {
                    null
                }
            val keepCall = claimed?.call
            racerJobs.forEach { it.cancel() }
            activeCalls.forEach { c -> if (c !== keepCall) runCatching { c.cancel() } }
            claimed
        } finally {
            raceClosed.set(true)
            winnerDeferred.complete(null)
            racerJobs.forEach { it.cancel() }
            val leftover = winningStream.getAndSet(null)
            if (!handedOff) {
                activeCalls.forEach { runCatching { it.cancel() } }
                leftover?.closeQuietly()
            } else if (leftover != null) {
                leftover.closeQuietly()
            }
        }
    }

    private suspend fun streamFromRacedWithWatchdog(
        raced: RacedStream,
        tempFile: File,
        release: AppReleaseInfo,
        hasBackupCandidates: Boolean,
        expectedGen: Long,
    ): String = coroutineScope {
        val total = raced.contentLength.takeIf { it > 0L } ?: release.sizeBytes
        if (raced.contentLength > MAX_APK_DOWNLOAD_BYTES) {
            throw IOException(
                "APK Content-Length (${raced.contentLength}) exceeds limit ($MAX_APK_DOWNLOAD_BYTES)"
            )
        }
        val digest = MessageDigest.getInstance("SHA-256")
        val streamStartMs = System.currentTimeMillis()
        val downloadedRef = AtomicLong(0L)
        val lastReadMsRef = AtomicLong(streamStartMs)
        val abortReason = AtomicReference<String?>(null)
        val stallTimeoutMs =
            if (hasBackupCandidates) {
                STALL_TIMEOUT_WITH_BACKUP_MS
            } else {
                STALL_TIMEOUT_LAST_RESORT_MS
            }

        val cancelHandle =
            currentCoroutineContext().job.invokeOnCompletion { runCatching { raced.call.cancel() } }

        val watchdogJob =
            launch(Dispatchers.Default) {
                val samples = ArrayDeque<Pair<Long, Long>>()
                samples.addLast(streamStartMs to 0L)
                while (isActive) {
                    delay(1_000L)
                    val now = System.currentTimeMillis()
                    val curBytes = downloadedRef.get()
                    if (now - lastReadMsRef.get() >= stallTimeoutMs) {
                        abortReason.compareAndSet(
                            null,
                            "Stream stalled for ${stallTimeoutMs / 1000}s",
                        )
                        runCatching { raced.call.cancel() }
                        return@launch
                    }
                    samples.addLast(now to curBytes)
                    while (samples.size > 6) {
                        samples.removeFirst()
                    }
                    if (hasBackupCandidates && now - streamStartMs >= LOW_SPEED_GRACE_MS) {
                        val oldest = samples.first()
                        val windowMs = now - oldest.first
                        if (windowMs >= LOW_SPEED_WINDOW_MS) {
                            val windowSpeed = ((curBytes - oldest.second) * 1000L) / windowMs
                            val remainingBytes =
                                if (total > 0L) (total - curBytes) else Long.MAX_VALUE
                            if (
                                windowSpeed < MIN_ACCEPTABLE_BYTES_PER_SEC &&
                                    remainingBytes > LOW_SPEED_MIN_REMAINING_BYTES
                            ) {
                                abortReason.compareAndSet(
                                    null,
                                    "Channel too slow (${windowSpeed / 1024} KB/s)",
                                )
                                runCatching { raced.call.cancel() }
                                return@launch
                            }
                        }
                    }
                }
            }

        try {
            var downloaded = 0L
            val initialSpeed = (raced.prologueLength.toLong() * 1000L) / raced.prologueElapsedMs
            var smoothedSpeed = initialSpeed
            var speedWindowStartMs = streamStartMs
            var speedWindowStartBytes = 0L
            var lastEmitMs = 0L

            BufferedOutputStream(FileOutputStream(tempFile), OUTPUT_BUFFER_SIZE).use { output ->
                // 1. Flush the already-downloaded 64 KB prologue immediately.
                output.write(raced.prologue, 0, raced.prologueLength)
                digest.update(raced.prologue, 0, raced.prologueLength)
                downloaded = raced.prologueLength.toLong()
                downloadedRef.set(downloaded)
                speedWindowStartBytes = downloaded
                val afterPrologueMs = System.currentTimeMillis()
                lastReadMsRef.set(afterPrologueMs)
                lastEmitMs = afterPrologueMs

                if (downloadGenCounter.get() == expectedGen) {
                    _state.value =
                        AppUpdateState.Downloading(
                            release = release,
                            downloadedBytes = downloaded,
                            totalBytes = total,
                            usingMirror = raced.candidate.usingMirror,
                            speedBytesPerSec = smoothedSpeed,
                            selectingChannel = false,
                        )
                }

                // 2. Continue streaming from the exact same open socket.
                val buffer = ByteArray(STREAM_BUFFER_SIZE)
                while (true) {
                    if (!currentCoroutineContext().isActive) {
                        throw CancellationException("Download cancelled")
                    }
                    val read = raced.input.read(buffer)
                    if (read < 0) break
                    if (read == 0) continue

                    if (downloaded + read > MAX_APK_DOWNLOAD_BYTES) {
                        throw IOException(
                            "APK download exceeded maximum allowed size ($MAX_APK_DOWNLOAD_BYTES bytes)"
                        )
                    }
                    output.write(buffer, 0, read)
                    digest.update(buffer, 0, read)
                    downloaded += read
                    val now = System.currentTimeMillis()
                    downloadedRef.set(downloaded)
                    lastReadMsRef.set(now)

                    val windowElapsed = now - speedWindowStartMs
                    if (windowElapsed >= 1_000L) {
                        val instantSpeed =
                            ((downloaded - speedWindowStartBytes) * 1000L) / windowElapsed
                        smoothedSpeed =
                            if (smoothedSpeed <= 0L) {
                                instantSpeed
                            } else {
                                (smoothedSpeed * 4L + instantSpeed * 6L) / 10L
                            }
                        speedWindowStartMs = now
                        speedWindowStartBytes = downloaded
                    }

                    if (now - lastEmitMs >= PROGRESS_EMIT_INTERVAL_MS) {
                        lastEmitMs = now
                        if (downloadGenCounter.get() == expectedGen) {
                            _state.value =
                                AppUpdateState.Downloading(
                                    release = release,
                                    downloadedBytes = downloaded,
                                    totalBytes = total,
                                    usingMirror = raced.candidate.usingMirror,
                                    speedBytesPerSec = smoothedSpeed,
                                    selectingChannel = false,
                                )
                        }
                    }
                }
                output.flush()
            }

            if (downloaded < 1024L) {
                throw IOException("Downloaded file too small ($downloaded bytes)")
            }
            if (raced.contentLength > 0L && downloaded < raced.contentLength) {
                throw IOException("Truncated APK download ($downloaded / ${raced.contentLength})")
            }

            if (downloadGenCounter.get() == expectedGen) {
                _state.value =
                    AppUpdateState.Downloading(
                        release = release,
                        downloadedBytes = downloaded,
                        totalBytes = if (total > 0L) total else downloaded,
                        usingMirror = raced.candidate.usingMirror,
                        speedBytesPerSec = smoothedSpeed,
                        selectingChannel = false,
                    )
            }
            digest.digest().joinToString("") { "%02x".format(it) }
        } catch (e: IOException) {
            if (!currentCoroutineContext().isActive) {
                throw CancellationException("Download cancelled", e)
            }
            val reason = abortReason.get()
            if (reason != null) {
                throw IOException(reason, e)
            }
            throw e
        } finally {
            watchdogJob.cancel()
            cancelHandle.dispose()
        }
    }

    private fun verifyApkSha256(apkFile: File, expectedHex: String): Boolean {
        if (!apkFile.exists() || apkFile.length() < 1024L) return false
        val actual =
            runCatching {
                    val digest = MessageDigest.getInstance("SHA-256")
                    apkFile.inputStream().use { input ->
                        val buf = ByteArray(16 * 1024)
                        while (true) {
                            val r = input.read(buf)
                            if (r < 0) break
                            if (r > 0) digest.update(buf, 0, r)
                        }
                    }
                    digest.digest().joinToString("") { "%02x".format(it) }
                }
                .getOrNull() ?: return false
        return actual.equals(expectedHex, ignoreCase = true)
    }

    private fun verifyApkPackage(context: Context, apkFile: File): ArchivePackageVerification {
        val archiveInfo = getArchivePackageInfo(context, apkFile, withSignatures = false)
        return evaluateArchivePackageName(
            archivePackageName = archiveInfo?.packageName,
            installedPackageName = context.packageName,
            isDebugBuild = BuildConfig.DEBUG,
        )
    }

    @Suppress("DEPRECATION")
    private fun getInstalledVersionCode(context: Context): Long {
        return runCatching {
                val pm = context.packageManager
                val info =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        pm.getPackageInfo(
                            context.packageName,
                            PackageManager.PackageInfoFlags.of(0L),
                        )
                    } else {
                        pm.getPackageInfo(context.packageName, 0)
                    }
                info.longVersionCode
            }
            .getOrElse { BuildConfig.VERSION_CODE.toLong() }
    }

    private fun verifyApkVersion(
        context: Context,
        apkFile: File,
        release: AppReleaseInfo,
        sideBySideInstall: Boolean,
    ): ArchiveVersionVerification {
        val archiveInfo = getArchivePackageInfo(context, apkFile, withSignatures = false)
        return evaluateArchiveVersion(
            archiveVersionName = archiveInfo?.versionName,
            archiveVersionCode = archiveInfo?.longVersionCode,
            expectedReleaseVersionName = release.versionName,
            installedVersionName = BuildConfig.VERSION_NAME,
            installedVersionCode = getInstalledVersionCode(context),
            sideBySideInstall = sideBySideInstall,
        )
    }

    private fun verifyArchiveSigningCertificate(
        context: Context,
        apkFile: File,
        sideBySideInstall: Boolean,
    ): ArchiveSignatureVerification {
        return runCatching {
                val archiveDigests = getArchiveCertSha256Set(context, apkFile)
                val installedDigests =
                    runCatching { getInstalledCertSha256Set(context) }.getOrDefault(emptySet())
                evaluateArchiveSigningCertificates(
                    archiveDigests = archiveDigests,
                    installedDigests = installedDigests,
                    isDebugBuild = BuildConfig.DEBUG,
                    sideBySideInstall = sideBySideInstall,
                )
            }
            .getOrElse { err ->
                ArchiveSignatureVerification(
                    isTrusted = false,
                    signatureDiffersFromInstalled = false,
                    reason = "Failed to extract archive signing certificate: ${err.message}",
                )
            }
    }

    @Suppress("DEPRECATION")
    private fun getInstalledCertSha256Set(context: Context): Set<String> {
        val pm = context.packageManager
        val info: PackageInfo =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(
                    context.packageName,
                    PackageManager.PackageInfoFlags.of(
                        PackageManager.GET_SIGNING_CERTIFICATES.toLong()
                    ),
                )
            } else {
                pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            }
        return extractCertSha256Set(info)
    }

    private fun getArchiveCertSha256Set(context: Context, apkFile: File): Set<String> {
        val info = getArchivePackageInfo(context, apkFile, withSignatures = true) ?: return emptySet()
        return extractCertSha256Set(info)
    }

    @Suppress("DEPRECATION")
    private fun getArchivePackageInfo(
        context: Context,
        apkFile: File,
        withSignatures: Boolean,
    ): PackageInfo? {
        val pm = context.packageManager
        val flags = if (withSignatures) PackageManager.GET_SIGNING_CERTIFICATES else 0
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageArchiveInfo(
                apkFile.absolutePath,
                PackageManager.PackageInfoFlags.of(flags.toLong()),
            )
        } else {
            pm.getPackageArchiveInfo(apkFile.absolutePath, flags)
        }
    }

    private fun extractCertSha256Set(info: PackageInfo): Set<String> {
        val signingInfo = info.signingInfo
        val currentSigners = signingInfo?.apkContentsSigners?.takeIf { it.isNotEmpty() }
        val historySigners = signingInfo?.signingCertificateHistory?.takeIf { it.isNotEmpty() }
        val sigs = currentSigners ?: historySigners ?: emptyArray()
        return sigs
            .map { sig ->
                MessageDigest.getInstance("SHA-256")
                    .digest(sig.toByteArray())
                    .joinToString("") { "%02x".format(it) }
            }
            .toSet()
    }

    internal fun getInstalledVersionName(context: Context): String {
        return runCatching {
                val info =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        context.packageManager.getPackageInfo(
                            context.packageName,
                            PackageManager.PackageInfoFlags.of(0),
                        )
                    } else {
                        @Suppress("DEPRECATION")
                        context.packageManager.getPackageInfo(context.packageName, 0)
                    }
                info.versionName ?: BuildConfig.VERSION_NAME
            }
            .getOrDefault(BuildConfig.VERSION_NAME)
    }
}
