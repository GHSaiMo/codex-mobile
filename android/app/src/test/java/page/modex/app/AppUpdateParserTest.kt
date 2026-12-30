package page.modex.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AppUpdateParserTest {

    @Test
    fun `isNewerVersion compares semantic versions and preview builds accurately`() {
        assertTrue(AppUpdateParser.isNewerVersion("v0.3.5", "0.3.4"))
        assertTrue(AppUpdateParser.isNewerVersion("0.10.0", "0.9.9"))
        assertTrue(AppUpdateParser.isNewerVersion("1.0.0", "0.99.99"))
        assertTrue(AppUpdateParser.isNewerVersion("0.3.4", "0.3.4-preview"))
        assertTrue(AppUpdateParser.isNewerVersion("0.3.5", "0.3.4-preview"))
        assertTrue(AppUpdateParser.isNewerVersion("0.3.5-beta.10", "0.3.5-beta.2"))

        assertFalse(AppUpdateParser.isNewerVersion("0.3.4", "0.3.4"))
        assertFalse(AppUpdateParser.isNewerVersion("v0.3.4", "0.3.4"))
        assertFalse(AppUpdateParser.isNewerVersion("0.3.3", "0.3.4"))
        assertFalse(AppUpdateParser.isNewerVersion("0.3.4-preview", "0.3.4"))
        assertFalse(AppUpdateParser.isNewerVersion("", "0.3.4"))
        assertFalse(AppUpdateParser.isNewerVersion("invalid", "0.3.4"))
    }

    @Test
    fun `parseApkChecksum extracts Modex apk filename and fails closed on mismatch or traversal`() {
        val sample =
            """
            2BAE92979B4E7419AF59695920B55F5E5CB8715B67127F5726E3798D2AA7A19A  Modex-v0.3.4.apk
            0f4c5668559392ea5f9e95a13e12b82da8095914a7cb0e5556074fac51d81523  Modex-v0.3.4-unsigned.ipa
            d699a584bf0d141d311186c2943b145911484959e2c6110cc03729f0c99419e5  modex-darwin-arm64.tar.gz
            """.trimIndent()

        val parsed = AppUpdateParser.parseApkChecksum(sample)
        assertNotNull(parsed)
        assertEquals("Modex-v0.3.4.apk", parsed!!.first)
        assertEquals(
            "2bae92979b4e7419af59695920b55f5e5cb8715b67127f5726e3798d2aa7a19a",
            parsed.second,
        )
        assertEquals("0.3.4", AppUpdateParser.extractVersionFromApkFileName(parsed.first))

        // Exact filename match succeeds; absent preferred filename fails closed.
        assertEquals(
            "2bae92979b4e7419af59695920b55f5e5cb8715b67127f5726e3798d2aa7a19a",
            AppUpdateParser.parseApkChecksum(sample, preferredFileName = "Modex-v0.3.4.apk")
                ?.second,
        )
        assertNull(
            AppUpdateParser.parseApkChecksum(sample, preferredFileName = "Modex-v0.3.5.apk")
        )

        // Path traversal entries are rejected.
        assertNull(AppUpdateParser.sanitizeApkFileName("../Modex-v0.3.5.apk"))
        assertNull(AppUpdateParser.sanitizeApkFileName("sub/Modex-v0.3.5.apk"))
        assertNull(AppUpdateParser.sanitizeApkFileName("sub\\Modex-v0.3.5.apk"))
    }

    @Test
    fun `buildReleaseFromChecksums builds complete mirror fallback release and rejects prerelease`() {
        val checksums =
            """
            2bae92979b4e7419af59695920b55f5e5cb8715b67127f5726e3798d2aa7a19a  Modex-v0.3.5.apk
            0f4c5668559392ea5f9e95a13e12b82da8095914a7cb0e5556074fac51d81523  Modex-v0.3.5-unsigned.ipa
            """.trimIndent()

        val release =
            AppUpdateParser.buildReleaseFromChecksums(
                checksums,
                "## Modex 0.3.5\n\n- 新增安卓应用内更新",
            )
        assertNotNull(release)
        assertEquals("v0.3.5", release!!.tagName)
        assertEquals("0.3.5", release.versionName)
        assertEquals("Modex-v0.3.5.apk", release.apkFileName)
        assertEquals(
            "https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.5/Modex-v0.3.5.apk",
            release.directDownloadUrl,
        )
        assertEquals(
            "https://ghfast.top/https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.5/Modex-v0.3.5.apk",
            release.mirrorDownloadUrl,
        )
        assertTrue(
            release.mirrorDownloadUrls.contains(
                "https://edgeone.gh-proxy.com/https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.5/Modex-v0.3.5.apk"
            )
        )
        assertTrue(
            release.mirrorDownloadUrls.contains(
                "https://gh-proxy.org/https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.5/Modex-v0.3.5.apk"
            )
        )
        assertTrue(
            release.mirrorDownloadUrls.contains(
                "https://ghproxy.net/https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.5/Modex-v0.3.5.apk"
            )
        )
        assertEquals(
            "2bae92979b4e7419af59695920b55f5e5cb8715b67127f5726e3798d2aa7a19a",
            release.expectedSha256,
        )
        assertTrue(release.usedMirrorForCheck)

        val noteUrls = AppUpdateParser.buildReleaseNotesMirrorUrls("v0.3.5")
        assertTrue(
            noteUrls.contains(
                "https://ghfast.top/https://raw.githubusercontent.com/GHSaiMo/codex-mobile/v0.3.5/docs/releases/v0.3.5.md"
            )
        )
        assertTrue(
            noteUrls.contains(
                "https://ghfast.top/https://raw.githubusercontent.com/GHSaiMo/codex-mobile/main/docs/releases/v0.3.5.md"
            )
        )

        // Pre-release checksums must fail closed on stable release channel.
        val preChecksums =
            "2bae92979b4e7419af59695920b55f5e5cb8715b67127f5726e3798d2aa7a19a  Modex-v0.3.5-beta.1.apk"
        assertNull(AppUpdateParser.buildReleaseFromChecksums(preChecksums))
    }

    @Test
    fun `parseGitHubRelease parses real Modex release json and rejects draft or prerelease`() {
        val json =
            """
            {
              "tag_name": "v0.3.4",
              "html_url": "https://github.com/GHSaiMo/codex-mobile/releases/tag/v0.3.4",
              "draft": false,
              "prerelease": false,
              "body": "## Modex 0.3.4\n\n- **网络稳定性与性能全面优化**：新增轻量探活接口。\n- **Android 增量同步**：无感续期。\n\n- **Network Stability & Performance**: Added lightweight ping endpoint.\n- **Android Incremental Sync**: Seamless renewal.\n\n## 下载 · Downloads\n\n| 平台 · Platform | 文件 · Asset |\n| --- | --- |\n| Android 10+ | [Modex-v0.3.4.apk](https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.4/Modex-v0.3.4.apk) |\n\n## 网关 · Gateway\n\n> Read install.md",
              "assets": [
                {
                  "name": "checksums.txt",
                  "size": 449,
                  "browser_download_url": "https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.4/checksums.txt"
                },
                {
                  "name": "Modex-v0.3.4.apk",
                  "size": 7039057,
                  "digest": "sha256:2BAE92979B4E7419AF59695920B55F5E5CB8715B67127F5726E3798D2AA7A19A",
                  "browser_download_url": "https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.4/Modex-v0.3.4.apk"
                }
              ]
            }
            """.trimIndent()

        val result = AppUpdateParser.parseGitHubRelease(json)
        assertNotNull(result)
        val (release, checksumsUrl) = result!!
        assertEquals("v0.3.4", release.tagName)
        assertEquals("0.3.4", release.versionName)
        assertEquals("Modex-v0.3.4.apk", release.apkFileName)
        assertEquals(7039057L, release.sizeBytes)
        assertFalse(release.usedMirrorForCheck)
        assertEquals(
            "2bae92979b4e7419af59695920b55f5e5cb8715b67127f5726e3798d2aa7a19a",
            release.expectedSha256,
        )
        assertEquals(
            "https://github.com/GHSaiMo/codex-mobile/releases/download/v0.3.4/checksums.txt",
            checksumsUrl,
        )
        assertTrue(release.mirrorDownloadUrls.size >= 4)

        // Inline bilingual Modex release notes split cleanly and strip Downloads / Gateway sections.
        val zhNotes = AppUpdateParser.formatReleaseNotes(release.releaseNotes, L10n.AppLang.ZH)
        assertTrue(zhNotes.contains("• 网络稳定性与性能全面优化：新增轻量探活接口。"))
        assertTrue(zhNotes.contains("• Android 增量同步：无感续期。"))
        assertFalse(zhNotes.contains("Network Stability"))
        assertFalse(zhNotes.contains("Modex 0.3.4"))
        assertFalse(zhNotes.contains("Downloads"))
        assertFalse(zhNotes.contains("Gateway"))
        assertFalse(zhNotes.contains("install.md"))

        val enNotes = AppUpdateParser.formatReleaseNotes(release.releaseNotes, L10n.AppLang.EN)
        assertTrue(enNotes.contains("• Network Stability & Performance: Added lightweight ping endpoint."))
        assertTrue(enNotes.contains("• Android Incremental Sync: Seamless renewal."))
        assertFalse(enNotes.contains("网络稳定性"))
        assertFalse(enNotes.contains("Downloads"))
        assertFalse(enNotes.contains("Gateway"))

        val jaNotes = AppUpdateParser.formatReleaseNotes(release.releaseNotes, L10n.AppLang.JA)
        assertTrue(jaNotes.contains("Network Stability"))
        assertFalse(jaNotes.contains("网络稳定性"))

        // Draft and prerelease payloads are strictly rejected.
        assertNull(
            AppUpdateParser.parseGitHubRelease(
                json.replace("\"prerelease\": false", "\"prerelease\": true")
            )
        )
        assertNull(
            AppUpdateParser.parseGitHubRelease(
                json.replace("\"draft\": false", "\"draft\": true")
            )
        )
        // Non-HTTPS download URLs are strictly rejected.
        assertNull(
            AppUpdateParser.parseGitHubRelease(
                json.replace("https://github.com", "http://github.com")
            )
        )
    }

    @Test
    fun `formatReleaseNotes supports explicit multilingual headings across all four app languages`() {
        val notes =
            """
            ## 🇨🇳 简体中文
            - 新增应用内自动检查更新，详见 [使用指南](https://modex.page)

            ---

            ## 🇹🇼 繁體中文
            - 新增應用程式內自動檢查更新

            ---

            ## 🇺🇸 English Release Notes
            - Added in-app self-update with SHA-256 verification

            ---

            ## 🇯🇵 日本語リリースノート
            - アプリ内自動アップデート機能を追加

            ## 下载 · Downloads
            | Platform | Asset |
            | Android | Modex-v0.3.5.apk |
            """.trimIndent()

        val zh = AppUpdateParser.formatReleaseNotes(notes, L10n.AppLang.ZH)
        assertEquals("• 新增应用内自动检查更新，详见 使用指南", zh)

        val hant = AppUpdateParser.formatReleaseNotes(notes, L10n.AppLang.ZH_HANT)
        assertEquals("• 新增應用程式內自動檢查更新", hant)

        val en = AppUpdateParser.formatReleaseNotes(notes, L10n.AppLang.EN)
        assertEquals("• Added in-app self-update with SHA-256 verification", en)

        val ja = AppUpdateParser.formatReleaseNotes(notes, L10n.AppLang.JA)
        assertEquals("• アプリ内自動アップデート機能を追加", ja)
    }

    @Test
    fun `parseGitHubAssetDigest validates sha256 format`() {
        assertEquals(
            "2bae92979b4e7419af59695920b55f5e5cb8715b67127f5726e3798d2aa7a19a",
            AppUpdateParser.parseGitHubAssetDigest(
                "sha256:2BAE92979B4E7419AF59695920B55F5E5CB8715B67127F5726E3798D2AA7A19A"
            ),
        )
        assertNull(AppUpdateParser.parseGitHubAssetDigest("md5:123456"))
        assertNull(AppUpdateParser.parseGitHubAssetDigest("sha256:short"))
        assertNull(AppUpdateParser.parseGitHubAssetDigest(null))
    }
}
