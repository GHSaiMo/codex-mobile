package page.modex.app

import java.io.File
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SecurityHardeningTest {
    @get:Rule val temp = TemporaryFolder()

    private class TestAesGcmDraftCipher(
        private val keyBytes: ByteArray = ByteArray(32) { (it + 19).toByte() },
    ) : DraftCipher {
        private val rng = SecureRandom()

        override fun encrypt(plaintext: ByteArray): ByteArray {
            val iv = ByteArray(12).also { rng.nextBytes(it) }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(128, iv))
            return iv + cipher.doFinal(plaintext)
        }

        override fun decrypt(ciphertext: ByteArray): ByteArray {
            if (ciphertext.size < 28) error("truncated")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(keyBytes, "AES"),
                GCMParameterSpec(128, ciphertext, 0, 12),
            )
            return cipher.doFinal(ciphertext, 12, ciphertext.size - 12)
        }
    }

    @Test
    fun htmlPreviewCspAndRequestPolicyBlockExternalNetworkAndLanProbes() {
        // CSP allows self/data/blob images only and forbids all external network fetches.
        assertTrue(HTML_STRICT_CSP.contains("img-src 'self' data: blob:"))
        assertTrue(HTML_STRICT_CSP.contains("connect-src 'none'"))
        assertTrue(HTML_STRICT_CSP.contains("object-src 'none'"))
        assertTrue(HTML_STRICT_CSP.contains("base-uri 'none'"))
        assertTrue(HTML_STRICT_CSP.contains("form-action 'none'"))
        assertFalse(HTML_STRICT_CSP.contains("https:"))
        assertFalse(HTML_STRICT_CSP.contains("http:"))

        val host = "modex-preview.invalid"
        val path = "/abc-123/index.html"

        assertEquals(
            HtmlPreviewRequestAction.SERVE_PREVIEW_FILE,
            classifyHtmlPreviewRequest("https", host, path, host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.PASS_LOCAL_SCHEME,
            classifyHtmlPreviewRequest("data", null, null, host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.PASS_LOCAL_SCHEME,
            classifyHtmlPreviewRequest("blob", host, "/uuid", host, path),
        )

        // All external HTTPS/HTTP, LAN/loopback, file, content, and wrong-path fetches are blocked.
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest("https", "evil.example", "/beacon.png", host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest("https", "192.168.1.1", "/admin", host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest("https", "127.0.0.1", "/v1/state", host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest("http", "evil.example", "/img.png", host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest("https", host, "/other-token/index.html", host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest("file", null, "/etc/passwd", host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest("content", "page.modex.app.exports", "/x", host, path),
        )
        assertEquals(
            HtmlPreviewRequestAction.BLOCK,
            classifyHtmlPreviewRequest(null, null, null, host, path),
        )
    }

    @Test
    fun encryptedDraftStoreEncryptsAtRestSupportsClearDeviceAndRecoversFromCorruption() {
        val storeFile = File(temp.root, "drafts.v1")
        val cipher = TestAesGcmDraftCipher()
        val store = EncryptedDraftFileStore(storeFile, cipher, maxStored = 3)

        val secretText = "confidential-deployment-token-draft-9942"
        store.save("dev-alpha", "thread-1", secretText, confirm = true)
        store.save("dev-alpha", "thread-2", "second-alpha-draft", confirm = false)
        store.save("dev-beta", "thread-9", "beta-host-draft", confirm = false)

        assertTrue(storeFile.isFile)
        val rawDiskText = storeFile.readBytes().toString(Charsets.ISO_8859_1)
        assertFalse("Draft body must not appear in plaintext on disk", rawDiskText.contains(secretText))
        assertFalse("Device ID must not appear in plaintext on disk", rawDiskText.contains("dev-alpha"))
        assertFalse("Thread ID must not appear in plaintext on disk", rawDiskText.contains("thread-1"))

        // Fresh instance decrypts cleanly from disk.
        val reloaded = EncryptedDraftFileStore(storeFile, cipher, maxStored = 3)
        assertEquals(secretText, reloaded.load("dev-alpha", "thread-1"))
        assertTrue(reloaded.needsConfirmation("dev-alpha", "thread-1"))
        assertEquals("beta-host-draft", reloaded.load("dev-beta", "thread-9"))
        assertFalse(reloaded.needsConfirmation("dev-beta", "thread-9"))

        // LRU eviction keeps newest entries bounded by maxStored.
        reloaded.save("dev-gamma", "thread-3", "gamma-draft", confirm = false)
        assertEquals("", reloaded.load("dev-alpha", "thread-1"))
        assertEquals("second-alpha-draft", reloaded.load("dev-alpha", "thread-2"))
        assertEquals("beta-host-draft", reloaded.load("dev-beta", "thread-9"))
        assertEquals("gamma-draft", reloaded.load("dev-gamma", "thread-3"))

        // clearDevice removes only the revoked/unpaired host's drafts.
        reloaded.clearDevice("dev-alpha")
        val afterDeviceClear = EncryptedDraftFileStore(storeFile, cipher, maxStored = 3)
        assertEquals("", afterDeviceClear.load("dev-alpha", "thread-2"))
        assertEquals("beta-host-draft", afterDeviceClear.load("dev-beta", "thread-9"))
        assertEquals("gamma-draft", afterDeviceClear.load("dev-gamma", "thread-3"))

        // Clearing all remaining devices removes the encrypted file completely.
        afterDeviceClear.clearDevice("dev-beta")
        afterDeviceClear.clearDevice("dev-gamma")
        assertFalse(storeFile.exists())

        // Corrupt / wrong-key file fails gracefully without crashing and allows subsequent saves.
        storeFile.writeBytes("corrupted-non-gcm-data-0123456789abcdef".encodeToByteArray())
        val recovered = EncryptedDraftFileStore(storeFile, cipher, maxStored = 3)
        assertEquals("", recovered.load("dev-alpha", "thread-1"))
        assertFalse(storeFile.exists())
        recovered.save("dev-alpha", "thread-1", "fresh-after-recovery", confirm = false)
        assertEquals("fresh-after-recovery", EncryptedDraftFileStore(storeFile, cipher, maxStored = 3).load("dev-alpha", "thread-1"))
    }

    @Test
    fun externalDemoIntentIsBlockedForPairedReleaseBuilds() {
        assertFalse(shouldAllowExternalDemoIntent(isDebugBuild = false, hasPairedHosts = true))
        assertTrue(shouldAllowExternalDemoIntent(isDebugBuild = false, hasPairedHosts = false))
        assertTrue(shouldAllowExternalDemoIntent(isDebugBuild = true, hasPairedHosts = true))
        assertTrue(shouldAllowExternalDemoIntent(isDebugBuild = true, hasPairedHosts = false))
    }
}
