package page.modex.app

import java.util.Locale
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

// Direct-distribution APK update models, SemVer comparison, GitHub Release & checksums.txt parser,
// and release-notes formatter adapted from Multigravity (MIT License, see assets/Multigravity-LICENSE.txt).

/**
 * Metadata for a Modex Android APK release fetched from GitHub Releases or mirror fallback.
 */
data class AppReleaseInfo(
    val tagName: String,
    val versionName: String,
    val apkFileName: String,
    val directDownloadUrl: String,
    val mirrorDownloadUrl: String,
    val mirrorDownloadUrls: List<String> = listOf(mirrorDownloadUrl),
    val expectedSha256: String? = null,
    val sizeBytes: Long = -1L,
    val releaseNotes: String = "",
    val releasePageUrl: String = "",
    val usedMirrorForCheck: Boolean = false,
)

/**
 * State machine shared by the Settings update row, Home settings badge dot, and update dialog.
 */
sealed class AppUpdateState {
    data object Idle : AppUpdateState()

    data object Checking : AppUpdateState()

    data class UpToDate(
        val currentVersion: String,
        val checkedAtMs: Long,
    ) : AppUpdateState()

    data class Available(
        val release: AppReleaseInfo,
    ) : AppUpdateState()

    data class Downloading(
        val release: AppReleaseInfo,
        val downloadedBytes: Long,
        val totalBytes: Long,
        val usingMirror: Boolean,
        val speedBytesPerSec: Long = 0L,
        val selectingChannel: Boolean = false,
    ) : AppUpdateState()

    data class ReadyToInstall(
        val release: AppReleaseInfo,
        val apkFilePath: String,
        val signatureDiffers: Boolean = false,
        val sideBySideInstall: Boolean = false,
    ) : AppUpdateState()

    data class NeedsInstallPermission(
        val release: AppReleaseInfo,
        val apkFilePath: String,
        val signatureDiffers: Boolean = false,
        val sideBySideInstall: Boolean = false,
    ) : AppUpdateState()

    data class Error(
        val message: String,
        val release: AppReleaseInfo? = null,
    ) : AppUpdateState()
}

/**
 * Pure-Kotlin helpers for SemVer comparison, GitHub Release JSON parsing (via dynamic JsonElement),
 * `checksums.txt` parsing, mirror URL generation, and bilingual/multilingual release-notes formatting.
 */
object AppUpdateParser {
    const val REPO_SLUG = "GHSaiMo/codex-mobile"
    const val GITHUB_LATEST_API_URL = "https://api.github.com/repos/$REPO_SLUG/releases/latest"
    const val GITHUB_RELEASES_LATEST_PAGE_URL = "https://github.com/$REPO_SLUG/releases/latest"
    const val GITHUB_LATEST_CHECKSUMS_URL =
        "https://github.com/$REPO_SLUG/releases/latest/download/checksums.txt"

    const val MIRROR_PREFIX = "https://ghfast.top/"
    val DOWNLOAD_MIRROR_PREFIXES: List<String> =
        listOf(
            "https://edgeone.gh-proxy.com/",
            "https://gh-proxy.org/",
            "https://ghfast.top/",
            "https://ghproxy.net/",
        )
    val RAW_MIRROR_PREFIXES: List<String> =
        listOf(
            "https://ghfast.top/",
            "https://ghproxy.net/",
            "https://edgeone.gh-proxy.com/",
            "https://gh-proxy.org/",
        )

    private val checksumLineRegex = Regex("""^\s*([0-9a-fA-F]{64})\s+\*?(\S+)\s*$""")
    private val sha256DigestRegex = Regex("""^sha256:([0-9a-fA-F]{64})$""", RegexOption.IGNORE_CASE)
    private val safeApkFileNameRegex =
        Regex("""^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\.apk$""", RegexOption.IGNORE_CASE)
    private val apkVersionRegex =
        Regex("""(?i)^modex-v?(\d+(?:\.\d+)+[a-zA-Z0-9._-]*)\.apk$""")

    private val headingRegex = Regex("""^#{1,3}\s+(.+)$""")
    private val anyHeadingPrefixRegex = Regex("""^#{1,6}\s+""")
    private val releaseBannerHeadingRegex =
        Regex("""^#{1,3}\s+(?:🚀\s*)?Modex\s+v?\d+(?:\.\d+)+.*$""", RegexOption.IGNORE_CASE)
    private val markdownLinkRegex = Regex("""\[([^\]]+)\]\((https?://[^)\s]+)\)""")
    private val nestedBulletRegex = Regex("""^(\s{2,})[-*]\s+(.*)$""")
    private val topBulletRegex = Regex("""^[-*]\s+(.*)$""")
    private val blockquotePrefixRegex = Regex("""^>+\s*""")
    private val horizontalRuleRegex = Regex("""^[-*_]{3,}$""")
    private val cjkCharRegex = Regex("""[\u4E00-\u9FFF]""")
    private val latinWordRegex = Regex("""[A-Za-z]{3,}""")

    /**
     * Validates that an APK asset filename is a clean single-segment basename with no path traversal
     * (`..`, `/`, `\`) or control characters.
     */
    internal fun sanitizeApkFileName(raw: String?): String? {
        val candidate = raw?.trim().orEmpty()
        if (
            candidate.isEmpty() ||
                candidate.contains("..") ||
                candidate.contains('/') ||
                candidate.contains('\\')
        ) {
            return null
        }
        return candidate.takeIf { safeApkFileNameRegex.matches(it) }
    }

    fun normalizeVersion(raw: String): String =
        raw.trim().removePrefix("v").removePrefix("V").trim()

    private fun isValidSemVer(raw: String): Boolean {
        val norm = normalizeVersion(raw)
        if (norm.isBlank()) return false
        val (core, pre) = splitPreRelease(norm)
        if (parseCoreNumbers(core).isEmpty()) return false
        if (pre != null && pre.isBlank()) return false
        return true
    }

    /**
     * Returns true iff [raw] is a valid SemVer pre-release (e.g. `0.3.4-preview`, `0.4.0-beta.1`).
     * Build metadata (`0.3.4+12`) without a `-prerelease` segment is not treated as pre-release.
     */
    fun isPreReleaseVersion(raw: String): Boolean {
        val norm = normalizeVersion(raw)
        if (norm.isBlank()) return false
        val (core, pre) = splitPreRelease(norm)
        return parseCoreNumbers(core).isNotEmpty() && !pre.isNullOrBlank()
    }

    /**
     * Returns true iff [remote] is strictly newer than [current] under SemVer 2.0.0 rules.
     * Examples: "v0.3.5" > "0.3.4", "0.10.0" > "0.9.9", "0.3.4" > "0.3.4-preview".
     */
    fun isNewerVersion(remote: String, current: String): Boolean {
        val rNorm = normalizeVersion(remote)
        val cNorm = normalizeVersion(current)
        if (rNorm.isBlank() || cNorm.isBlank() || rNorm.equals(cNorm, ignoreCase = true)) {
            return false
        }

        val (rCore, rPre) = splitPreRelease(rNorm)
        val (cCore, cPre) = splitPreRelease(cNorm)
        val rNums = parseCoreNumbers(rCore)
        val cNums = parseCoreNumbers(cCore)
        if (rNums.isEmpty() || cNums.isEmpty()) return false

        val maxLen = maxOf(rNums.size, cNums.size)
        for (i in 0 until maxLen) {
            val rv = rNums.getOrElse(i) { 0 }
            val cv = cNums.getOrElse(i) { 0 }
            if (rv != cv) return rv > cv
        }

        // Same numeric core: stable release is newer than a pre-release.
        if (rPre == null && cPre != null) return true
        if (rPre != null && cPre == null) return false
        if (rPre != null && cPre != null) return comparePreRelease(rPre, cPre) > 0
        return false
    }

    private fun comparePreRelease(a: String, b: String): Int {
        val aParts = a.split('.')
        val bParts = b.split('.')
        val minLen = minOf(aParts.size, bParts.size)
        for (i in 0 until minLen) {
            val ap = aParts[i]
            val bp = bParts[i]
            if (ap == bp) continue
            val an = ap.toLongOrNull()
            val bn = bp.toLongOrNull()
            return when {
                an != null && bn != null -> an.compareTo(bn)
                an != null -> -1
                bn != null -> 1
                else -> ap.compareTo(bp)
            }
        }
        return aParts.size.compareTo(bParts.size)
    }

    private fun splitPreRelease(version: String): Pair<String, String?> {
        val clean = version.substringBefore('+')
        val dashIdx = clean.indexOf('-')
        return if (dashIdx >= 0) {
            clean.substring(0, dashIdx) to clean.substring(dashIdx + 1)
        } else {
            clean to null
        }
    }

    private fun parseCoreNumbers(core: String): List<Int> {
        val parts = core.split('.')
        val nums = ArrayList<Int>(parts.size)
        for (part in parts) {
            val v = part.toIntOrNull() ?: return emptyList()
            if (v < 0) return emptyList()
            nums.add(v)
        }
        return nums
    }

    fun buildMirrorUrl(githubUrl: String, prefix: String = MIRROR_PREFIX): String {
        val trimmed = githubUrl.trim()
        return if (trimmed.startsWith(prefix)) trimmed else "$prefix$trimmed"
    }

    fun buildMirrorUrls(githubUrl: String): List<String> {
        val trimmed = githubUrl.trim()
        if (trimmed.isBlank()) return emptyList()
        return DOWNLOAD_MIRROR_PREFIXES.map { prefix -> buildMirrorUrl(trimmed, prefix) }.distinct()
    }

    fun buildLatestChecksumsMirrorUrls(): List<String> =
        buildMirrorUrls(GITHUB_LATEST_CHECKSUMS_URL)

    fun buildReleaseNotesMirrorUrls(tagName: String): List<String> {
        val normalizedTag = tagName.trim().takeIf { it.isNotBlank() } ?: return emptyList()
        val rawUrls =
            listOf(
                "https://raw.githubusercontent.com/$REPO_SLUG/$normalizedTag/docs/releases/$normalizedTag.md",
                "https://raw.githubusercontent.com/$REPO_SLUG/main/docs/releases/$normalizedTag.md",
            )
        return rawUrls
            .flatMap { rawUrl ->
                RAW_MIRROR_PREFIXES.map { prefix -> buildMirrorUrl(rawUrl, prefix) }
            }
            .distinct()
    }

    fun parseGitHubAssetDigest(digest: String?): String? {
        val raw = digest?.trim() ?: return null
        val match = sha256DigestRegex.matchEntire(raw) ?: return null
        return match.groupValues[1].lowercase(Locale.ROOT)
    }

    fun extractVersionFromApkFileName(apkFileName: String): String? {
        val base = apkFileName.substringAfterLast('/').substringAfterLast('\\')
        val match = apkVersionRegex.matchEntire(base) ?: return null
        return normalizeVersion(match.groupValues[1])
    }

    /**
     * Parses `checksums.txt` and returns `(apkFileName, lowercaseSha256)` for the Android APK line.
     * When [preferredFileName] is provided, only that exact APK entry is accepted (fail-closed).
     */
    fun parseApkChecksum(
        checksumsText: String,
        preferredFileName: String? = null,
    ): Pair<String, String>? {
        val targetName = preferredFileName?.trim()?.takeIf { it.isNotBlank() }
        var best: Pair<String, String>? = null
        var bestVersion: String? = null
        for (line in checksumsText.lineSequence()) {
            val match = checksumLineRegex.matchEntire(line) ?: continue
            val hash = match.groupValues[1].lowercase(Locale.ROOT)
            val rawName = match.groupValues[2].substringAfterLast('/').substringAfterLast('\\')
            val fileName = sanitizeApkFileName(rawName) ?: continue
            if (targetName != null) {
                if (fileName.equals(targetName, ignoreCase = true)) {
                    return fileName to hash
                }
                continue
            }
            val candidateVersion = extractVersionFromApkFileName(fileName) ?: continue
            if (
                best == null ||
                    bestVersion == null ||
                    isNewerVersion(candidateVersion, bestVersion)
            ) {
                best = fileName to hash
                bestVersion = candidateVersion
            }
        }
        return best
    }

    /**
     * Parses a GitHub Releases `/releases/latest` JSON payload into `(AppReleaseInfo, checksumsUrl)`.
     * Drafts, pre-releases, SemVer pre-release versions, unsafe APK names, and non-HTTPS URLs are
     * strictly rejected.
     */
    fun parseGitHubRelease(jsonBody: String): Pair<AppReleaseInfo, String?>? {
        val root =
            runCatching { Json.parseToJsonElement(jsonBody) as? JsonObject }.getOrNull()
                ?: return null

        val draft = root["draft"]?.jsonPrimitive?.booleanOrNull ?: false
        val prerelease = root["prerelease"]?.jsonPrimitive?.booleanOrNull ?: false
        if (draft || prerelease) return null

        val assetsArray = root["assets"] as? JsonArray ?: return null
        data class ParsedAsset(
            val name: String,
            val size: Long,
            val digest: String?,
            val url: String,
        )

        val assets =
            assetsArray.mapNotNull { elem ->
                val obj = elem as? JsonObject ?: return@mapNotNull null
                val name = obj["name"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
                val url =
                    obj["browser_download_url"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
                if (name.isEmpty() || !url.startsWith("https://")) return@mapNotNull null
                val size = obj["size"]?.jsonPrimitive?.longOrNull ?: -1L
                val digest = obj["digest"]?.jsonPrimitive?.contentOrNull
                ParsedAsset(name = name, size = size, digest = digest, url = url)
            }

        val apkAsset =
            assets
                .filter { asset ->
                    sanitizeApkFileName(asset.name) != null &&
                        extractVersionFromApkFileName(asset.name) != null
                }
                .reduceOrNull { best, candidate ->
                    val bestVer = extractVersionFromApkFileName(best.name)
                    val candVer = extractVersionFromApkFileName(candidate.name)
                    when {
                        candVer != null && bestVer == null -> candidate
                        candVer != null &&
                            bestVer != null &&
                            isNewerVersion(candVer, bestVer) -> candidate
                        else -> best
                    }
                } ?: return null

        val safeApkName = sanitizeApkFileName(apkAsset.name) ?: return null
        val apkVersion = extractVersionFromApkFileName(safeApkName)
        val rawTag = root["tag_name"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
        val tag = rawTag.ifBlank { apkVersion?.let { "v$it" } ?: return null }
        val normalizedTag = normalizeVersion(tag)
        val version =
            when {
                isValidSemVer(normalizedTag) -> normalizedTag
                apkVersion != null && isValidSemVer(apkVersion) -> apkVersion
                else -> return null
            }
        if (isPreReleaseVersion(version)) return null

        val checksumsUrl =
            assets.firstOrNull { it.name.equals("checksums.txt", ignoreCase = true) }?.url

        val rawHtmlUrl = root["html_url"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
        val safeReleasePageUrl =
            rawHtmlUrl.takeIf { it.startsWith("https://", ignoreCase = true) }
                ?: "https://github.com/$REPO_SLUG/releases/tag/$tag"
        val body = root["body"]?.jsonPrimitive?.contentOrNull.orEmpty().trim()

        val release =
            AppReleaseInfo(
                tagName = tag,
                versionName = version,
                apkFileName = safeApkName,
                directDownloadUrl = apkAsset.url,
                mirrorDownloadUrl = buildMirrorUrl(apkAsset.url),
                mirrorDownloadUrls = buildMirrorUrls(apkAsset.url),
                expectedSha256 = parseGitHubAssetDigest(apkAsset.digest),
                sizeBytes = apkAsset.size,
                releaseNotes = body,
                releasePageUrl = safeReleasePageUrl,
                usedMirrorForCheck = false,
            )
        return release to checksumsUrl
    }

    /**
     * Builds an [AppReleaseInfo] purely from `checksums.txt` when GitHub API is unreachable.
     */
    fun buildReleaseFromChecksums(
        checksumsText: String,
        releaseNotes: String = "",
    ): AppReleaseInfo? {
        val (apkFileName, sha256) = parseApkChecksum(checksumsText) ?: return null
        val version = extractVersionFromApkFileName(apkFileName) ?: return null
        if (!isValidSemVer(version) || isPreReleaseVersion(version)) return null
        val tag = "v$version"
        val directUrl = "https://github.com/$REPO_SLUG/releases/download/$tag/$apkFileName"
        return AppReleaseInfo(
            tagName = tag,
            versionName = version,
            apkFileName = apkFileName,
            directDownloadUrl = directUrl,
            mirrorDownloadUrl = buildMirrorUrl(directUrl),
            mirrorDownloadUrls = buildMirrorUrls(directUrl),
            expectedSha256 = sha256,
            sizeBytes = -1L,
            releaseNotes = releaseNotes.trim(),
            releasePageUrl = "https://github.com/$REPO_SLUG/releases/tag/$tag",
            usedMirrorForCheck = true,
        )
    }

    private enum class NoteLang {
        ZH,
        ZH_HANT,
        EN,
        JA,
    }

    private fun isBoilerplateSectionHeading(trimmedLine: String): Boolean {
        val match = headingRegex.matchEntire(trimmedLine) ?: return false
        val title = match.groupValues[1].trim()
        val lower = title.lowercase(Locale.ROOT)
        return title.contains("下载") ||
            title.contains("下載") ||
            title.contains("网关") ||
            title.contains("網關") ||
            lower.contains("downloads") ||
            lower.contains("gateway")
    }

    private fun detectSectionHeadingLang(
        trimmedLine: String,
        includeFallbackEnglishKeywords: Boolean,
    ): NoteLang? {
        val headingMatch = headingRegex.matchEntire(trimmedLine) ?: return null
        val title = headingMatch.groupValues[1].trim()
        val lower = title.lowercase(Locale.ROOT)
        return when {
            title.contains("🇯🇵") ||
                title.contains("日本語") ||
                title.contains("リリースノート") ||
                lower.contains("japanese") -> NoteLang.JA
            title.contains("🇹🇼") ||
                title.contains("🇭🇰") ||
                title.contains("繁體中文") ||
                title.contains("正體中文") ||
                lower.contains("zh-hant") ||
                lower.contains("traditional chinese") -> NoteLang.ZH_HANT
            title.contains("🇨🇳") ||
                title.contains("简体中文") ||
                title.contains("中文") ||
                title.contains("更新说明") ||
                title.contains("更新日志") ||
                title.contains("新增更新") -> NoteLang.ZH
            title.contains("🇺🇸") ||
                title.contains("🇬🇧") ||
                lower.contains("english") ||
                lower.contains("release notes") ||
                lower.contains("what's new") -> NoteLang.EN
            includeFallbackEnglishKeywords && lower.contains("highlights") -> NoteLang.EN
            else -> null
        }
    }

    private fun splitLanguageSections(
        lines: List<String>,
        includeFallbackEnglishKeywords: Boolean,
    ): Pair<List<String>, Map<NoteLang, List<String>>> {
        val preamble = mutableListOf<String>()
        val sections = LinkedHashMap<NoteLang, MutableList<String>>()
        var currentLang: NoteLang? = null

        for (line in lines) {
            val detected = detectSectionHeadingLang(line.trim(), includeFallbackEnglishKeywords)
            if (detected != null) {
                currentLang = detected
                sections.getOrPut(detected) { mutableListOf() }
                continue
            }
            if (currentLang == null) {
                preamble.add(line)
            } else {
                sections.getOrPut(currentLang) { mutableListOf() }.add(line)
            }
        }
        return preamble to sections
    }

    private fun cleanNoteLine(rawLine: String): String {
        val trimmed = rawLine.trim()
        if (
            trimmed.isBlank() ||
                horizontalRuleRegex.matches(trimmed) ||
                releaseBannerHeadingRegex.matches(trimmed) ||
                trimmed.startsWith("<!--") ||
                trimmed.startsWith("![") ||
                trimmed.startsWith("|")
        ) {
            return ""
        }

        val withoutQuote = blockquotePrefixRegex.replace(trimmed, "").trim()
        if (withoutQuote.isBlank() || horizontalRuleRegex.matches(withoutQuote)) {
            return ""
        }

        val isNestedBullet = !trimmed.startsWith(">") && nestedBulletRegex.matches(rawLine)
        val normalizedStructure =
            when {
                isNestedBullet -> {
                    val content =
                        nestedBulletRegex.matchEntire(rawLine)?.groupValues?.getOrNull(2).orEmpty()
                            .trim()
                    "  · $content"
                }
                topBulletRegex.matches(withoutQuote) -> {
                    val content =
                        topBulletRegex.matchEntire(withoutQuote)?.groupValues?.getOrNull(1)
                            .orEmpty()
                            .trim()
                    "• $content"
                }
                else -> anyHeadingPrefixRegex.replace(withoutQuote, "")
            }

        return markdownLinkRegex
            .replace(normalizedStructure, "$1")
            .replace("**", "")
            .replace("`", "")
            .trimEnd()
    }

    private fun filterInlineBilingualLines(
        cleanedLines: List<String>,
        preferChinese: Boolean,
    ): List<String> {
        val cjkLines = cleanedLines.filter { cjkCharRegex.containsMatchIn(it) }
        val nonCjkLatinLines =
            cleanedLines.filter {
                !cjkCharRegex.containsMatchIn(it) && latinWordRegex.containsMatchIn(it)
            }
        if (cjkLines.isEmpty() || nonCjkLatinLines.isEmpty()) {
            return cleanedLines
        }
        return if (preferChinese) cjkLines else nonCjkLatinLines
    }

    /**
     * Extracts a clean, mobile-friendly release note snippet in the user's active language.
     *
     * Handles both:
     * 1. Modex's standard `docs/releases/vX.Y.Z.md` & GitHub Release body (truncating trailing
     *    `## 下载 · Downloads` / `## 网关 · Gateway` boilerplate and splitting inline Chinese +
     *    English bullet blocks cleanly by active language);
     * 2. Explicit multi-language headings (`## 简体中文`, `## 繁體中文`, `## English`, `## 日本語`).
     */
    fun formatReleaseNotes(
        raw: String,
        lang: L10n.AppLang,
        maxLines: Int = 60,
    ): String {
        val normalized = raw.replace("\r\n", "\n").replace('\r', '\n').trim()
        if (normalized.isBlank()) return ""

        // Strip trailing Downloads / Gateway sections appended by scripts/release/publish.py.
        val bodyLines = ArrayList<String>()
        for (line in normalized.split('\n')) {
            if (isBoilerplateSectionHeading(line.trim())) break
            bodyLines.add(line)
        }
        if (bodyLines.isEmpty()) return ""

        var (preamble, sections) =
            splitLanguageSections(bodyLines, includeFallbackEnglishKeywords = false)
        if (NoteLang.EN !in sections) {
            val retry = splitLanguageSections(bodyLines, includeFallbackEnglishKeywords = true)
            if (NoteLang.EN in retry.second) {
                preamble = retry.first
                sections = retry.second
            }
        }

        val nonEmptySections =
            sections.filterValues { lines -> lines.any { cleanNoteLine(it).isNotBlank() } }
        val hasUsablePreamble = preamble.any { cleanNoteLine(it).isNotBlank() }
        val hasForeignSection = NoteLang.EN in nonEmptySections || NoteLang.JA in nonEmptySections
        val preferChinese = lang == L10n.AppLang.ZH || lang == L10n.AppLang.ZH_HANT

        if (nonEmptySections.isNotEmpty()) {
            val targetLines: List<String> =
                when (lang) {
                    L10n.AppLang.ZH_HANT ->
                        nonEmptySections[NoteLang.ZH_HANT]
                            ?: nonEmptySections[NoteLang.ZH]
                            ?: if (hasUsablePreamble && hasForeignSection) {
                                preamble
                            } else {
                                nonEmptySections[NoteLang.EN]
                                    ?: nonEmptySections.values.firstOrNull()
                                    ?: bodyLines
                            }
                    L10n.AppLang.ZH ->
                        nonEmptySections[NoteLang.ZH]
                            ?: nonEmptySections[NoteLang.ZH_HANT]
                            ?: if (hasUsablePreamble && hasForeignSection) {
                                preamble
                            } else {
                                nonEmptySections[NoteLang.EN]
                                    ?: nonEmptySections.values.firstOrNull()
                                    ?: bodyLines
                            }
                    L10n.AppLang.JA ->
                        nonEmptySections[NoteLang.JA]
                            ?: nonEmptySections[NoteLang.EN]
                            ?: nonEmptySections.values.firstOrNull()
                            ?: bodyLines
                    L10n.AppLang.EN,
                    L10n.AppLang.SYSTEM ->
                        nonEmptySections[NoteLang.EN]
                            ?: if (hasUsablePreamble && nonEmptySections.isEmpty()) {
                                preamble
                            } else {
                                nonEmptySections.values.firstOrNull() ?: bodyLines
                            }
                }

            return targetLines
                .asSequence()
                .map(::cleanNoteLine)
                .filter { it.isNotBlank() }
                .take(maxLines)
                .joinToString("\n")
        }

        val cleanedAll = bodyLines.map(::cleanNoteLine).filter { it.isNotBlank() }
        val filtered = filterInlineBilingualLines(cleanedAll, preferChinese = preferChinese)
        return filtered.take(maxLines).joinToString("\n")
    }
}
