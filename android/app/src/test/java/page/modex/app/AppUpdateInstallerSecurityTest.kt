package page.modex.app

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AppUpdateInstallerSecurityTest {

    private val officialCert = "508208bcccc53a35b725a08a0916d732c328c552bdb789869c0a65975f577e97"
    private val localDebugCert = "1111111111111111111111111111111111111111111111111111111111111111"
    private val attackerCert = "deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef"

    @Test
    fun officialReleaseCertSha256MatchesRepoReleaseCertFile() {
        val candidates =
            listOf(
                File("../release-cert.sha256"),
                File("release-cert.sha256"),
                File("android/release-cert.sha256"),
            )
        val certFile =
            candidates.firstOrNull { it.isFile && it.canRead() }
                ?: error("Could not locate android/release-cert.sha256 from ${File(".").absolutePath}")
        val expectedFromFile = certFile.readText(Charsets.UTF_8).trim().lowercase()
        assertEquals(expectedFromFile, AppUpdateInstaller.OFFICIAL_RELEASE_CERT_SHA256)
        assertEquals(officialCert, AppUpdateInstaller.OFFICIAL_RELEASE_CERT_SHA256)
    }

    @Test
    fun normalizeValidSha256Hex_failsClosedOnMissingOrMalformedHashes() {
        assertNull(AppUpdateInstaller.normalizeValidSha256Hex(null))
        assertNull(AppUpdateInstaller.normalizeValidSha256Hex(""))
        assertNull(AppUpdateInstaller.normalizeValidSha256Hex("   "))
        assertNull(AppUpdateInstaller.normalizeValidSha256Hex("short"))
        assertNull(AppUpdateInstaller.normalizeValidSha256Hex("z".repeat(64)))
        assertNull(AppUpdateInstaller.normalizeValidSha256Hex("a".repeat(63)))
        assertNull(AppUpdateInstaller.normalizeValidSha256Hex("a".repeat(65)))

        assertEquals(
            officialCert,
            AppUpdateInstaller.normalizeValidSha256Hex("  ${officialCert.uppercase()}  "),
        )
    }

    @Test
    fun evaluateArchivePackageName_enforcesOfficialIdAndFlagsSideBySideForPreviewOrDebug() {
        // Production install strictly requires exact page.modex.app match.
        val prodOk =
            AppUpdateInstaller.evaluateArchivePackageName(
                archivePackageName = "page.modex.app",
                installedPackageName = "page.modex.app",
                isDebugBuild = false,
            )
        assertTrue(prodOk.isAllowed)
        assertFalse(prodOk.sideBySideInstall)

        val prodMismatch =
            AppUpdateInstaller.evaluateArchivePackageName(
                archivePackageName = "com.evil.modex",
                installedPackageName = "page.modex.app",
                isDebugBuild = false,
            )
        assertFalse(prodMismatch.isAllowed)

        val prodNull =
            AppUpdateInstaller.evaluateArchivePackageName(
                archivePackageName = null,
                installedPackageName = "page.modex.app",
                isDebugBuild = false,
            )
        assertFalse(prodNull.isAllowed)

        // Local preview install can install official page.modex.app side-by-side.
        val previewToOfficial =
            AppUpdateInstaller.evaluateArchivePackageName(
                archivePackageName = "page.modex.app",
                installedPackageName = "page.modex.app.preview",
                isDebugBuild = false,
            )
        assertTrue(previewToOfficial.isAllowed)
        assertTrue(previewToOfficial.sideBySideInstall)

        // Local preview install still rejects unrelated package names.
        val previewEvil =
            AppUpdateInstaller.evaluateArchivePackageName(
                archivePackageName = "com.evil.modex",
                installedPackageName = "page.modex.app.preview",
                isDebugBuild = false,
            )
        assertFalse(previewEvil.isAllowed)

        // Debug install allows either matching .debug or official page.modex.app (side-by-side).
        val debugSelf =
            AppUpdateInstaller.evaluateArchivePackageName(
                archivePackageName = "page.modex.app.debug",
                installedPackageName = "page.modex.app.debug",
                isDebugBuild = true,
            )
        assertTrue(debugSelf.isAllowed)
        assertFalse(debugSelf.sideBySideInstall)

        val debugToOfficial =
            AppUpdateInstaller.evaluateArchivePackageName(
                archivePackageName = "page.modex.app",
                installedPackageName = "page.modex.app.debug",
                isDebugBuild = true,
            )
        assertTrue(debugToOfficial.isAllowed)
        assertTrue(debugToOfficial.sideBySideInstall)
    }

    @Test
    fun evaluateArchiveSigningCertificates_failsClosedWhenArchiveSignersMissingOrUntrusted() {
        val emptyRelease =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = emptySet(),
                installedDigests = setOf(officialCert),
                isDebugBuild = false,
            )
        assertFalse(emptyRelease.isTrusted)
        assertFalse(emptyRelease.signatureDiffersFromInstalled)

        val emptyDebug =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = emptySet(),
                installedDigests = setOf(localDebugCert),
                isDebugBuild = true,
            )
        assertFalse(emptyDebug.isTrusted)

        // Attacker-signed APK must NEVER be trusted in release or preview builds.
        val attackerRelease =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(attackerCert),
                installedDigests = setOf(officialCert),
                isDebugBuild = false,
            )
        assertFalse(attackerRelease.isTrusted)
        assertFalse(attackerRelease.signatureDiffersFromInstalled)

        val attackerSelfSignedRelease =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(attackerCert),
                installedDigests = setOf(attackerCert),
                isDebugBuild = false,
            )
        assertFalse(attackerSelfSignedRelease.isTrusted)

        // Side-by-side install from preview/debug into page.modex.app still requires official cert.
        val debugSideBySideUntrusted =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(localDebugCert),
                installedDigests = setOf(localDebugCert),
                isDebugBuild = true,
                sideBySideInstall = true,
            )
        assertFalse(debugSideBySideUntrusted.isTrusted)
    }

    @Test
    fun evaluateArchiveSigningCertificates_acceptsPinnedOfficialCertAndHandlesMigrationAndSideBySide() {
        // Normal in-place release upgrade (same pinned official cert).
        val sameOfficial =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(officialCert.uppercase()),
                installedDigests = setOf(officialCert),
                isDebugBuild = false,
            )
        assertTrue(sameOfficial.isTrusted)
        assertFalse(sameOfficial.signatureDiffersFromInstalled)

        // Side-by-side upgrade from preview (.preview signed by local debug key) to official release.
        val previewSideBySideOfficial =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(officialCert),
                installedDigests = setOf(localDebugCert),
                isDebugBuild = false,
                sideBySideInstall = true,
            )
        assertTrue(previewSideBySideOfficial.isTrusted)
        assertFalse(previewSideBySideOfficial.signatureDiffersFromInstalled)

        // In-place upgrade where installed build had a legacy cert -> official cert trusted + differs flagged.
        val legacyInPlace =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(officialCert),
                installedDigests = setOf(localDebugCert),
                isDebugBuild = false,
                sideBySideInstall = false,
            )
        assertTrue(legacyInPlace.isTrusted)
        assertTrue(legacyInPlace.signatureDiffersFromInstalled)

        // Debug in-place self-match allowed for local testing, unrelated attacker still rejected.
        val debugSelfMatch =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(localDebugCert),
                installedDigests = setOf(localDebugCert),
                isDebugBuild = true,
                sideBySideInstall = false,
            )
        assertTrue(debugSelfMatch.isTrusted)
        assertFalse(debugSelfMatch.signatureDiffersFromInstalled)

        val debugUnmatchedAttacker =
            AppUpdateInstaller.evaluateArchiveSigningCertificates(
                archiveDigests = setOf(attackerCert),
                installedDigests = setOf(localDebugCert),
                isDebugBuild = true,
                sideBySideInstall = false,
            )
        assertFalse(debugUnmatchedAttacker.isTrusted)
    }

    @Test
    fun updaterClientsDisableSslDowngradeRedirectsAndContainApkPathsInsideUpdatesDir() {
        assertFalse(
            "probeClient must forbid HTTPS -> HTTP downgrade redirects",
            AppUpdateInstaller.probeClient.followSslRedirects,
        )
        assertFalse(
            "downloadClient must forbid HTTPS -> HTTP downgrade redirects",
            AppUpdateInstaller.downloadClient.followSslRedirects,
        )

        val updatesDir =
            File(System.getProperty("java.io.tmpdir"), "modex-updater-sec-test").apply { mkdirs() }
        try {
            assertNull(AppUpdateInstaller.resolveSafeUpdateFile(updatesDir, "../escape.apk"))
            assertNull(AppUpdateInstaller.resolveSafeUpdateFile(updatesDir, "nested/app.apk"))
            assertNull(AppUpdateInstaller.resolveSafeUpdateFile(updatesDir, "nested\\app.apk"))
            assertNull(AppUpdateInstaller.resolveSafeUpdateFile(updatesDir, ".."))
            val safe = AppUpdateInstaller.resolveSafeUpdateFile(updatesDir, "Modex-v0.3.5.apk")
            assertTrue(safe != null && safe.canonicalFile.parentFile == updatesDir.canonicalFile)
        } finally {
            updatesDir.deleteRecursively()
        }
    }

    @Test
    fun updaterEnforcesBoundedMetadataSizeAndHttpsExternalUrls() {
        assertEquals(256L * 1024L * 1024L, AppUpdateInstaller.MAX_APK_DOWNLOAD_BYTES)
        assertEquals(2 * 1024 * 1024, AppUpdateInstaller.MAX_METADATA_BODY_BYTES)

        val small = "hello-checksum".toByteArray(Charsets.UTF_8)
        assertEquals(
            "hello-checksum",
            AppUpdateInstaller.readBoundedUtf8Body(ByteArrayInputStream(small), maxBytes = 64),
        )

        val oversized = ByteArray(129) { 'a'.code.toByte() }
        var threw = false
        try {
            AppUpdateInstaller.readBoundedUtf8Body(ByteArrayInputStream(oversized), maxBytes = 128)
        } catch (_: IOException) {
            threw = true
        }
        assertTrue("Expected IOException when metadata response exceeds maxBytes", threw)

        assertTrue(
            AppUpdateInstaller.isSafeExternalUpdateUrl(
                "https://github.com/GHSaiMo/codex-mobile/releases/latest"
            )
        )
        assertFalse(
            AppUpdateInstaller.isSafeExternalUpdateUrl(
                "http://github.com/GHSaiMo/codex-mobile/releases/latest"
            )
        )
        assertFalse(AppUpdateInstaller.isSafeExternalUpdateUrl("javascript:alert(1)"))
        assertFalse(AppUpdateInstaller.isSafeExternalUpdateUrl("file:///etc/passwd"))
        assertFalse(AppUpdateInstaller.isSafeExternalUpdateUrl("https://example.com/a b"))
    }

    @Test
    fun evaluateArchiveVersion_blocksRollbackSpoofedChecksumAndSameVersionLoops() {
        // Normal in-place upgrade: versionName matches release, newer SemVer & higher versionCode.
        val validInPlace =
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = "0.3.6",
                archiveVersionCode = 14L,
                expectedReleaseVersionName = "v0.3.6",
                installedVersionName = "0.3.5",
                installedVersionCode = 13L,
                sideBySideInstall = false,
            )
        assertTrue(validInPlace.isAllowed)

        // Side-by-side preview -> official release upgrade with same versionCode is allowed.
        val validPreviewSideBySide =
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = "0.3.5",
                archiveVersionCode = 13L,
                expectedReleaseVersionName = "0.3.5",
                installedVersionName = "0.3.5-preview",
                installedVersionCode = 13L,
                sideBySideInstall = true,
            )
        assertTrue(validPreviewSideBySide.isAllowed)

        // Malicious mirror maps modex-v9.9.9.apk checksum to an older officially signed 0.3.4 APK.
        val spoofedRollback =
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = "0.3.4",
                archiveVersionCode = 12L,
                expectedReleaseVersionName = "9.9.9",
                installedVersionName = "0.3.5",
                installedVersionCode = 13L,
                sideBySideInstall = false,
            )
        assertFalse(spoofedRollback.isAllowed)

        // Even if release metadata claims 0.3.4, downgrading below installed 0.3.5 is rejected.
        val directDowngrade =
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = "0.3.4",
                archiveVersionCode = 12L,
                expectedReleaseVersionName = "0.3.4",
                installedVersionName = "0.3.5",
                installedVersionCode = 13L,
                sideBySideInstall = false,
            )
        assertFalse(directDowngrade.isAllowed)

        // Same version triggers endless update loop and must be rejected.
        val sameVersion =
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = "0.3.5",
                archiveVersionCode = 14L,
                expectedReleaseVersionName = "0.3.5",
                installedVersionName = "0.3.5",
                installedVersionCode = 13L,
                sideBySideInstall = false,
            )
        assertFalse(sameVersion.isAllowed)

        // In-place upgrade with non-increasing versionCode must be rejected.
        val nonIncreasingCode =
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = "0.3.6",
                archiveVersionCode = 13L,
                expectedReleaseVersionName = "0.3.6",
                installedVersionName = "0.3.5",
                installedVersionCode = 13L,
                sideBySideInstall = false,
            )
        assertFalse(nonIncreasingCode.isAllowed)

        // Missing or invalid archive metadata fails closed.
        assertFalse(
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = null,
                archiveVersionCode = 14L,
                expectedReleaseVersionName = "0.3.6",
                installedVersionName = "0.3.5",
                installedVersionCode = 13L,
                sideBySideInstall = false,
            ).isAllowed
        )
        assertFalse(
            AppUpdateInstaller.evaluateArchiveVersion(
                archiveVersionName = "0.3.6",
                archiveVersionCode = 0L,
                expectedReleaseVersionName = "0.3.6",
                installedVersionName = "0.3.5",
                installedVersionCode = 13L,
                sideBySideInstall = false,
            ).isAllowed
        )
    }
}
