package page.modex.app

import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ShareAndAttachmentTest {
    @get:Rule val temp = TemporaryFolder()

    @Before
    fun pinSimplifiedChineseLocale() {
        L10n.setLanguage(L10n.AppLang.ZH)
    }

    @After
    fun resetLocale() {
        L10n.setLanguage(L10n.AppLang.SYSTEM)
    }

    private fun writeZip(name: String, entries: Map<String, ByteArray>): File {
        val file = temp.newFile(name)
        ZipOutputStream(FileOutputStream(file)).use { zos ->
            for ((entryName, data) in entries) {
                zos.putNextEntry(ZipEntry(entryName))
                zos.write(data)
                zos.closeEntry()
            }
        }
        return file
    }

    @Test
    fun `ShareZipArchiveValidator detects WeChat archive and rejects zip-slip`() {
        val weChatLog =
            """
            群聊的聊天记录
            —————— 2026-12-26 ——————
            张三 2026-12-26 10:00:00
            请看这个需求文档
            李四 2026-12-26 10:02:11
            好的，我马上处理
            """.trimIndent().toByteArray(StandardCharsets.UTF_8)

        val validZip =
            writeZip(
                "exported_chat.zip",
                mapOf(
                    "聊天记录.txt" to weChatLog,
                    "images/pic1.jpg" to byteArrayOf(1, 2, 3, 4),
                ),
            )
        val ok = ShareZipArchiveValidator.inspect(validZip, "exported_chat.zip")
        assertTrue(ok is ShareZipArchiveValidator.InspectionResult.Valid)
        val valid = ok as ShareZipArchiveValidator.InspectionResult.Valid
        assertTrue(valid.isWeChatChatArchive)
        assertEquals(2, valid.entryCount)
        assertEquals(1, valid.textEntryCount)
        assertEquals(1, valid.mediaEntryCount)

        // Zip-slip rejection
        assertFalse(ShareZipArchiveValidator.isSafeEntryPath("../evil.txt"))
        assertFalse(ShareZipArchiveValidator.isSafeEntryPath("/etc/passwd"))
        assertFalse(ShareZipArchiveValidator.isSafeEntryPath("C:\\Windows\\win.ini"))
        assertFalse(ShareZipArchiveValidator.isSafeEntryPath("dir/../../escape.txt"))
        assertTrue(ShareZipArchiveValidator.isSafeEntryPath("images/photo.jpg"))

        val evilZip = writeZip("evil.zip", mapOf("../escape.txt" to "boom".toByteArray()))
        val rejected = ShareZipArchiveValidator.inspect(evilZip, "evil.zip")
        assertTrue(rejected is ShareZipArchiveValidator.InspectionResult.Rejected)
    }

    @Test
    fun `ShareInbox enforces external URI safety and filename sanitization`() {
        val pkg = "page.modex.app"
        assertTrue(
            ShareInbox.isSafeExternalShareUri(
                scheme = "content",
                authority = "com.tencent.mm.external.fileprovider",
                hostPackageName = pkg,
                resolvedProviderPackage = "com.tencent.mm",
            )
        )
        assertFalse(
            ShareInbox.isSafeExternalShareUri(
                scheme = "file",
                authority = "com.tencent.mm.external.fileprovider",
                hostPackageName = pkg,
            )
        )
        assertFalse(
            ShareInbox.isSafeExternalShareUri(
                scheme = "content",
                authority = "$pkg.exports",
                hostPackageName = pkg,
            )
        )
        assertFalse(
            ShareInbox.isSafeExternalShareUri(
                scheme = "content",
                authority = "$pkg.fileprovider",
                hostPackageName = pkg,
            )
        )
        assertFalse(
            ShareInbox.isSafeExternalShareUri(
                scheme = "content",
                authority = "some.alias.provider",
                hostPackageName = pkg,
                resolvedProviderPackage = pkg,
            )
        )

        assertEquals("file", ShareInbox.sanitizeSharedFileName(".."))
        assertEquals("file", ShareInbox.sanitizeSharedFileName("   "))
        assertEquals("a_b_聊天记录.zip", ShareInbox.sanitizeSharedFileName("a/b\\聊天记录.zip"))
    }

    @Test
    fun `AttachmentRules validates limits and parses localized attachment blocks`() {
        AttachmentRules.setConfiguredMaxUploadMB(200)
        assertTrue(AttachmentRules.isWeChatChatArchive("聊天记录.zip"))
        assertTrue(AttachmentRules.isWeChatChatArchive("聊天记录(产品群).ZIP"))
        assertFalse(AttachmentRules.isWeChatChatArchive("report.zip"))

        assertNotNull(AttachmentRules.validate("empty.zip", 0L, emptyList(), isRelay = false))
        assertNotNull(
            AttachmentRules.validate("huge.zip", 70L * 1024 * 1024, emptyList(), isRelay = true)
        )
        assertNull(
            AttachmentRules.validate("聊天记录.zip", 5L * 1024 * 1024, emptyList(), isRelay = true)
        )

        val text =
            """
            帮我总结讨论结论

            📎 附件（已上传到本机，可直接读取）：
            - ~/Modex/Inbox/2026-12/0123456789abcdef-聊天记录.zip (zip, 3.2 MB)
            - ~/Modex/Inbox/2026-12/abcdef0123456789-架构图.pdf (pdf, 820 KB)
            """.trimIndent()
        val parsed = AttachmentRules.parseBlock(text)
        assertEquals("帮我总结讨论结论", parsed.body)
        assertEquals(2, parsed.files.size)
        assertEquals("0123456789abcdef", parsed.files[0].attachmentId)
        assertEquals("聊天记录.zip", parsed.files[0].name)
        assertEquals("zip", parsed.files[0].ext)
        assertEquals("3.2 MB", parsed.files[0].sizeLabel)
        assertEquals("abcdef0123456789", parsed.files[1].attachmentId)
        assertEquals("架构图.pdf", parsed.files[1].name)
    }

    @Test
    fun `Drafts preserves AttachmentFile list across room switches`() {
        val drafts = Drafts()
        val row = fields("id" to "t-1", "project" to "p-1")
        val file =
            AttachmentFile(
                id = "f-1",
                name = "聊天记录.zip",
                size = 2048L,
                localPath = "/tmp/fake.zip",
                state = UploadState.DONE,
                attachmentId = "0123456789abcdef",
            )
        val draft = MessageDraft(text = "", files = listOf(file))
        assertFalse(draft.empty)
        drafts.save(row, draft)
        assertTrue(drafts.contains(row))
        val restored = drafts.take(row)
        assertEquals(1, restored.files.size)
        assertEquals("聊天记录.zip", restored.files[0].name)
    }

    @Test
    fun `DemoGateway uploads attachment, injects block on write, and serves wechat archive`() {
        DemoGateway.reset()
        val zipFile = writeZip("聊天记录.zip", mapOf("聊天记录.txt" to "hello".toByteArray()))
        val uploaded = DemoGateway.uploadAttachment(zipFile, "聊天记录.zip")
        assertEquals(16, uploaded.id.length)
        assertTrue(uploaded.line.contains("聊天记录.zip"))

        val snap = DemoGateway.snapshot()
        assertTrue(snap.attachments)
        assertEquals(200, snap.maxUploadMB)
        assertEquals(64, snap.relayMaxUploadMB)

        val receipt =
            DemoGateway.write(
                action(
                    "standalone",
                    "text" to "总结聊天记录",
                    "attachments" to listOf(uploaded.id),
                )
            )
        val newTid = receipt.str("thread")
        assertTrue(newTid.isNotBlank())

        val hist = DemoGateway.read("history", mapOf("thread" to newTid)).obj()
        val firstTurn = hist["turns"].rows().first()
        val userText = firstTurn["items"].rows().first().str("text")
        val parsed = AttachmentRules.parseBlock(userText)
        assertEquals("总结聊天记录", parsed.body)
        assertEquals(1, parsed.files.size)
        assertEquals(uploaded.id, parsed.files[0].attachmentId)

        val archiveObj =
            DemoGateway.requestJson("attachments/${uploaded.id}/wechat-archive", "GET", emptyMap(), null).obj()
        val archive = WeChatChatArchive.fromObj(archiveObj)
        assertTrue(archive.isWeChatArchive)
        assertTrue(archive.messages.isNotEmpty())

        val rawBytes =
            DemoGateway.requestRaw("attachments/${uploaded.id}", "GET", emptyMap(), null, "application/json")
        assertTrue(rawBytes.isNotEmpty())
    }

    @Test
    fun `AttachmentRules blocks APK install bypass validates attachmentId and contains preview paths`() {
        // Installer extensions and package-archive MIME types are blocked from ACTION_VIEW
        // and downgraded to application/octet-stream for ACTION_SEND.
        assertTrue(
            AttachmentRules.isBlockedExternalViewFile(
                "update.apk",
                "application/vnd.android.package-archive",
            )
        )
        assertTrue(AttachmentRules.isBlockedExternalViewFile("bundle.APK ", null))
        assertTrue(AttachmentRules.isBlockedExternalViewFile("split.apks", null))
        assertTrue(AttachmentRules.isBlockedExternalViewFile("split.xapk", null))
        assertTrue(
            AttachmentRules.isBlockedExternalViewFile(
                "disguised.bin",
                "application/vnd.android.package-archive; charset=binary",
            )
        )
        assertEquals(
            "application/octet-stream",
            AttachmentRules.safeExternalMimeType(
                "update.apk",
                "application/vnd.android.package-archive",
            ),
        )
        assertFalse(AttachmentRules.isBlockedExternalViewFile("report.pdf", "application/pdf"))
        assertEquals("application/pdf", AttachmentRules.safeExternalMimeType("report.pdf", "application/pdf"))

        // attachmentId validation prevents path traversal and query injection.
        assertTrue(AttachmentRules.isValidAttachmentId("0123456789abcdef"))
        assertTrue(AttachmentRules.isValidAttachmentId("att_123-abc.bin"))
        assertFalse(AttachmentRules.isValidAttachmentId(""))
        assertFalse(AttachmentRules.isValidAttachmentId("../state"))
        assertFalse(AttachmentRules.isValidAttachmentId("a/b"))
        assertFalse(AttachmentRules.isValidAttachmentId("a\\b"))
        assertFalse(AttachmentRules.isValidAttachmentId("id?grant=x"))
        assertFalse(AttachmentRules.isValidAttachmentId("id#frag"))
        assertThrows(GatewayException::class.java) {
            AttachmentRules.requireValidAttachmentId("../device")
        }

        // resolveSafePreviewFile neutralizes traversal in attachmentId and filename.
        val previewDir = temp.newFolder("attachment_preview")
        val safe = AttachmentRules.resolveSafePreviewFile(previewDir, "../../evil", "../../bad/name.apk")
        assertNotNull(safe)
        assertEquals(previewDir.canonicalFile, safe!!.canonicalFile.parentFile)
        assertFalse(safe.name.contains(".."))
        assertFalse(safe.name.contains('/'))
    }

    @Test
    fun `AttachmentRules custom relay max MB clamps self-hosted and locks official host to 64 MB`() {
        val mb = 1024L * 1024L
        try {
            AttachmentRules.setConfiguredMaxUploadMB(256)

            assertEquals(200, AttachmentRules.setConfiguredRelayMaxUploadMB(200, officialHost = false))
            assertEquals(200L * mb, AttachmentRules.maxFileBytes(isRelay = true))
            assertNull(AttachmentRules.validate("clip.mp4", 190L * mb, emptyList(), isRelay = true))

            assertEquals(256, AttachmentRules.setConfiguredRelayMaxUploadMB(999, officialHost = false))
            assertEquals(256L * mb, AttachmentRules.maxFileBytes(isRelay = true))

            assertEquals(10, AttachmentRules.setConfiguredRelayMaxUploadMB(3, officialHost = false))
            assertEquals(10L * mb, AttachmentRules.maxFileBytes(isRelay = true))

            // Official *.modex.page relay host always clamps at 64 MB.
            assertEquals(64, AttachmentRules.setConfiguredRelayMaxUploadMB(200, officialHost = true))
            assertEquals(64L * mb, AttachmentRules.maxFileBytes(isRelay = true))
            assertNotNull(AttachmentRules.validate("big.zip", 70L * mb, emptyList(), isRelay = true))
        } finally {
            AttachmentRules.setConfiguredMaxUploadMB(AttachmentRules.DEFAULT_MAX_UPLOAD_MB)
            AttachmentRules.setConfiguredRelayMaxUploadMB(AttachmentRules.DEFAULT_RELAY_MAX_UPLOAD_MB)
        }
    }
}
