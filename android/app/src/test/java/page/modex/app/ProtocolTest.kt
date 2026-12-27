package page.modex.app

import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test

internal fun denied(fault: Fault, operation: () -> Unit) {
    val error = assertThrows(GatewayException::class.java, operation)
    assertEquals(fault, error.fault)
}

class ProtocolTest {
    private val fp = "ac".repeat(32)
    private val key = "x".repeat(43)
    private val base = "codexmobile://pair?h=10.0.0.4%2C192.168.1.2&p=47357&v=1&fp=$fp&k=$key"
    private val host = Host(listOf("10.0.0.4", "192.168.1.2"), 47357, fp)

    @Test
    fun acceptsGatewayInviteAndSurroundingInstructions() {
        val parsed = Invitation.parse("配对链接\n$base\n五分钟内有效")
        assertEquals(host, parsed.host)
        assertEquals(key, parsed.code)
    }

    @Test
    fun restrictsAddressesToUnambiguousPrivateIpv4() {
        listOf("10.0.0.1", "172.16.1.2", "172.31.254.254", "192.168.1.8").forEach {
            assertTrue(it, Host.lan(it))
        }
        listOf(
                "127.0.0.1",
                "127.1",
                "100.64.1.2",
                "172.15.1.2",
                "172.32.1.2",
                "10.3.4.256",
                "10.00.0.1",
                "10.-1.0.4",
                "192.168.1.4.",
                "10.0.0.1:8080",
                "localhost",
                "224.1.2.3",
                "169.254.1.1",
                "0.0.0.0",
                "10.0.0.1%",
                "3.3.3.3",
                "::1",
            )
            .forEach { assertFalse(it, Host.lan(it)) }
    }

    @Test
    fun malformedOrAmbiguousInvitesCannotPair() {
        for (bad in
            listOf(
                "$base#fragment",
                "$base&v=1",
                "$base&%68=10.0.0.4",
                "$base&other=x",
                "$base\n$base",
                base.replace("v=1", "v=0"),
                base.replace(fp, fp.uppercase()),
                base.replace(fp, fp.take(63)),
                base.replace("10.0.0.4", "8.8.8.8"),
                base.replace("47357", "80"),
                base.replace("47357", "047357"),
                base.replace("47357", "65536"),
                base.replace("pair?", "pair/path?"),
                base.replace("%2C", "%"),
                base.replace(key, "+$key"),
                base.replace(key, "x".repeat(42)),
                base.replace("codexmobile", "https"),
                base.replace("10.0.0.4", List(7) { "10.0.1.1" }.joinToString(",")),
                base + " ".repeat(5000),
            )) {
            denied(Fault.LINK) { Invitation.parse(bad) }
        }
    }

    @Test
    fun profilesRoundTripWithoutGrantData() {
        val a = Device("a", host, key, "Laptop")
        val b = Device("b", host.copy(pin = "bc".repeat(32)), key, "Studio").rename("  工作机  ")
        val both = Hosts().add(a).add(b)
        val encoded = both.encode()
        assertFalse(encoded.contains("grantVersion"))
        assertFalse(encoded.contains("scope"))
        val copy = Hosts.decode(encoded)
        assertEquals(encoded, copy.encode())
        assertEquals("工作机", copy.current?.label)
        assertEquals("a", copy.remove("b").active)
        assertNull(copy.remove("a").remove("b").current)
        denied(Fault.DUPLICATE) { copy.add(a) }
        denied(Fault.DUPLICATE) { copy.add(Device("new", host, key, "Other")) }
        denied(Fault.STORE) { Hosts(listOf(a), "absent") }
    }

    @Test
    fun overviewAndChangedAccountGiveNoWriteAccess() {
        val overview = Access.from(fields("documents" to true))
        assertFalse(overview.full)
        assertFalse(overview.permits(""))
        assertFalse(overview.permits("any"))
        assertFalse(overview.allows("documents"))
        val grant = Access.from(fields("scope" to "only", "grantVersion" to "v", "files" to true))
        assertTrue(grant.permits("only"))
        assertFalse(grant.permits("else"))
        assertFalse(grant.permits(""))
        assertTrue(grant.allows("files"))
        assertFalse(grant.allows("workspace"))
        val changed = grant.copy(scope = "*", changed = true)
        assertFalse(changed.full || changed.permits("only") || changed.allows("files"))
        denied(Fault.INVALID) { Access.from(fields("scope" to "*")) }
    }

    @Test
    fun malformedStatesDoNotMasqueradeAsEmptyAccounts() {
        denied(Fault.INVALID) { Snapshot(fields("connected" to true)) }
        val s =
            Snapshot(
                Json.parseToJsonElement(
                        """{"connected":true,"projects":[],"chats":[{"id":"t"},{"id":"t"}]}"""
                    )
                    .obj()
            )
        assertEquals(1, s.chats.size)
        assertFalse(s.access.full)
        assertFalse("token" in s.raw)
    }

    @Test
    fun writesHaveUniqueIdsAndCannotBeReplayedByTheHttpClient() {
        val a = action("start", "thread" to "x", "mode" to null)
        val b = action("start", "thread" to "x")
        assertNotEquals(a.str("requestId"), b.str("requestId"))
        assertFalse(a.containsKey("mode"))
        assertTrue(Once(a.toString().toByteArray()).isOneShot())
        assertEquals(Fault.UNKNOWN, statusError(502, true))
        assertEquals(Fault.PAIR_UNKNOWN, statusError(500, true, true))
        assertEquals(Fault.SERVICE, statusError(503, false))
        assertEquals(Fault.DENIED, statusError(403, false))
        assertEquals(Fault.REVOKED, statusError(401, true))
        assertEquals(Fault.CHANGED, statusError(409, true))
        assertEquals(Fault.GIT, statusError(424, false))
    }

    @Test
    fun sensitiveActionsRequireExactReceiptIds() {
        val response = fields("thread" to "a", "turn" to "t")
        for (kind in
            listOf(
                "steer",
                "interrupt",
                "review",
                "enqueue",
                "editQueued",
                "deleteQueued",
                "moveQueuedUp",
                "moveQueuedDown",
            )) {
            val request = action(kind, "thread" to "a", "turn" to "t")
            assertEquals(response, checkReceipt(request, response))
            denied(Fault.UNKNOWN) { checkReceipt(request, fields("thread" to "b", "turn" to "t")) }
            denied(Fault.UNKNOWN) { checkReceipt(request, fields("thread" to "a", "turn" to "u")) }
            denied(Fault.UNKNOWN) { checkReceipt(request, Empty) }
        }
    }

    @Test
    fun acceptsOnlyDistinctStartsAndCorrectBranchOrigins() {
        val old = fields("thread" to "a", "turn" to "t")
        val next = fields("thread" to "a", "turn" to "u")
        val branch = fields("thread" to "b", "turn" to "t")
        for (kind in listOf("start", "startQueued")) {
            val req = action(kind, "thread" to "a", "turn" to "t")
            denied(Fault.UNKNOWN) { checkReceipt(req, old) }
            assertEquals(next, checkReceipt(req, next))
            denied(Fault.UNKNOWN) { checkReceipt(req, branch) }
        }
        val fork = action("fork", "thread" to "a", "turn" to "t")
        denied(Fault.UNKNOWN) { checkReceipt(fork, old) }
        denied(Fault.UNKNOWN) { checkReceipt(fork, fields("thread" to "b", "turn" to "u")) }
        assertEquals(branch, checkReceipt(fork, branch))
        denied(Fault.UNKNOWN) {
            checkReceipt(action("standalone"), fields("thread" to "x", "turn" to ""))
        }
        denied(Fault.UNKNOWN) {
            checkReceipt(action("archive", "thread" to "x"), fields("thread" to "", "turn" to ""))
        }
    }

    @Test
    fun accessFlagsIncludeAccountSwitchAndResetCreditWith25Total() {
        assertEquals(25, Access.allFlags.size)
        assertTrue("permissionModes" in Access.allFlags)
        assertTrue("fullAccess" in Access.allFlags)
        assertTrue("accountSwitch" in Access.allFlags)
        assertTrue("resetCredit" in Access.allFlags)
        val grant =
            Access.from(
                fields(
                    "scope" to "*",
                    "grantVersion" to "gv2",
                    "accountSwitch" to true,
                    "resetCredit" to true,
                )
            )
        assertTrue(grant.full)
        assertTrue(grant.allows("accountSwitch"))
        assertTrue(grant.allows("resetCredit"))
    }

    @Test
    fun snapshotAndChatTypedAccessorsParseWave2Fields() {
        val raw =
            Json.parseToJsonElement(
                    """
                    {
                      "host": "MacBook-Pro",
                      "platform": "darwin",
                      "gatewayVersion": "0.9.4",
                      "connected": true,
                      "scope": "*",
                      "grantVersion": "gv9",
                      "projects": [{"id":"p1","name":"Modex"}],
                      "projectsPartial": true,
                      "sections": [
                        {"id":"$PINNED_SECTION_ID","name":"Pinned","color":"indigo","icon":"pin"},
                        {"id":"sec-1","name":"Work","color":"teal","icon":"folder"}
                      ],
                      "archivedCount": 14,
                      "activeTerminals": 2,
                      "pendingAttention": 3,
                      "pushReady": true,
                      "voiceReady": true,
                      "chats": [
                        {
                          "id": "t1",
                          "title": "Build",
                          "project": "p1",
                          "active": true,
                          "created": 1700000100,
                          "updated": 1700000200,
                          "queuedCount": 2,
                          "runningCommand": true,
                          "isArchived": false,
                          "pinned": false,
                          "sectionId": "$PINNED_SECTION_ID",
                          "sectionPosition": 0
                        },
                        {
                          "id": "t2",
                          "title": "Archived",
                          "project": "p1",
                          "active": false,
                          "isArchived": true,
                          "sectionId": "sec-1",
                          "sectionPosition": 4
                        }
                      ]
                    }
                    """.trimIndent()
                )
                .obj()
        val snap = Snapshot(raw)
        assertEquals("MacBook-Pro", snap.host)
        assertEquals("darwin", snap.platform)
        assertEquals("0.9.4", snap.gatewayVersion)
        assertTrue(snap.projectsPartial)
        assertTrue(snap.hasSections)
        assertEquals(2, snap.sections.size)
        assertEquals(ThreadSection("sec-1", "Work", "teal", "folder"), snap.sections[1])
        assertEquals(14, snap.archivedCount)
        assertEquals(2, snap.activeTerminals)
        assertEquals(3, snap.pendingAttention)
        assertTrue(snap.pushReady)
        assertTrue(snap.voiceReady)

        val c1 = snap.chats[0]
        assertEquals(1700000100L, c1.created)
        assertEquals(2, c1.queuedCount)
        assertTrue(c1.runningCommand)
        assertFalse(c1.isArchived)
        assertTrue(c1.pinned)
        assertEquals(PINNED_SECTION_ID, c1.sectionId)
        assertEquals(0, c1.sectionPosition)

        val c2 = snap.chats[1]
        assertTrue(c2.isArchived)
        assertFalse(c2.pinned)
        assertEquals("sec-1", c2.sectionId)
        assertEquals(4, c2.sectionPosition)
    }

    @Test
    fun checkReceiptValidatesWave2ActionsAndExposesGrantVersionAndOutcome() {
        // revert requires exact (thread, turn)
        val revReq = action("revert", "thread" to "a", "turn" to "t2")
        val revReply = fields("thread" to "a", "turn" to "t2")
        assertEquals(revReply, checkReceipt(revReq, revReply))
        denied(Fault.UNKNOWN) { checkReceipt(revReq, fields("thread" to "a", "turn" to "t3")) }
        denied(Fault.UNKNOWN) { checkReceipt(revReq, fields("thread" to "b", "turn" to "t2")) }

        // pinThread / unpinThread / moveSection accept empty or matching thread id
        for (kind in listOf("pinThread", "unpinThread", "moveSection")) {
            val req = action(kind, "thread" to "a")
            assertEquals(fields("thread" to "a", "turn" to ""), checkReceipt(req, fields("thread" to "a", "turn" to "")))
            assertEquals(fields("thread" to "", "turn" to ""), checkReceipt(req, fields("thread" to "", "turn" to "")))
            denied(Fault.UNKNOWN) { checkReceipt(req, fields("thread" to "other", "turn" to "")) }
        }

        // Threadless admin & account mutations + receipt metadata helpers
        for (kind in
            listOf(
                "createSection",
                "updateSection",
                "deleteSection",
                "reorderProject",
                "renameProject",
                "deleteProject",
                "reloadMCP",
                "consumeResetCredit",
                "switchAccount",
            )) {
            val req = action(kind)
            val reply =
                fields(
                    "thread" to "",
                    "turn" to "",
                    "grantVersion" to "gv-next",
                    "outcome" to "reset",
                )
            val verified = checkReceipt(req, reply)
            assertEquals("gv-next", verified.grantVersion)
            assertEquals("reset", verified.outcome)
        }
    }

    @Test
    fun gatewayExceptionPreservesServerErrorDetail() {
        val detail = extractServerError("""{"error":"API key is required"}""".toByteArray())
        assertEquals("API key is required", detail)
        val ex = GatewayException(Fault.REJECTED, detail = detail, httpCode = 400)
        assertEquals("API key is required", ex.notice())
        assertEquals(400, ex.httpCode)
        val deniedEx = GatewayException(Fault.DENIED, detail = "forbidden", httpCode = 403)
        assertEquals(Fault.DENIED.note, deniedEx.notice())
        assertEquals("forbidden", deniedEx.detail)
    }

    @Test
    fun l10nFallbackZeroIoForZhAndOverrideLoading() {
        val prevLang = L10n.getLanguagePreference()
        val tempDir = java.nio.file.Files.createTempDirectory("modex-l10n-test").toFile()
        try {
            L10n.setOverrideDirectoryForTest(tempDir)
            // ZH must return verbatim with ZERO dictionary IO
            L10n.setLanguage(L10n.AppLang.ZH)
            assertEquals("设置", "设置".loc)
            assertTrue(L10n.loadedLangsForTest().isEmpty())

            // Empty override pack falls back gracefully to source Chinese
            java.io.File(tempDir, "en.json").writeText("{}")
            L10n.clearPackCache()
            L10n.setLanguage(L10n.AppLang.EN)
            assertEquals("设置", "设置".loc)
            assertEquals("第 3 轮", "第 %d 轮".loc(3))

            // Override JSON files load and JA falls back to EN when missing in JA
            java.io.File(tempDir, "en.json").writeText("""{"设置":"Settings","第 %d 轮":"Turn %d"}""")
            java.io.File(tempDir, "ja.json").writeText("""{"设置":"設定"}""")
            L10n.clearPackCache()

            L10n.setLanguage(L10n.AppLang.EN)
            assertEquals("Settings", "设置".loc)
            assertEquals("Turn 5", "第 %d 轮".loc(5))

            L10n.setLanguage(L10n.AppLang.JA)
            assertEquals("設定", "设置".loc)
            assertEquals("Turn 2", "第 %d 轮".loc(2))
            assertEquals("未翻译键", "未翻译键".loc)
        } finally {
            L10n.setOverrideDirectoryForTest(null)
            L10n.setLanguagePreference(prevLang)
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun modexCacheSessionMediaAndExtraHooksWorkEndToEnd() {
        val tempDir = java.nio.file.Files.createTempDirectory("modex-cache-test").toFile()
        try {
            ModexCache.initForTest(tempDir)
            ModexCache.updatePolicy(retentionDays = 7, mediaLimitMB = 64)
            assertEquals(7, ModexCache.retentionDays)
            assertEquals(64, ModexCache.mediaLimitMB)

            var extraBytes = 4096L
            var extraMemoryCleared = false
            var extraDiskCleared = false
            ModexCache.registerExtraCache(
                id = "katex-test",
                sizeProvider = { extraBytes },
                clearMemory = { extraMemoryCleared = true },
                clearAll = {
                    extraDiskCleared = true
                    extraBytes = 0L
                },
            )

            val payload = fields("thread" to "t1", "cursor" to "c1")
            ModexCache.saveSession("dev1", "t1", payload, isStreaming = false)
            assertEquals(payload, ModexCache.loadSessionMemory("dev1", "t1"))

            kotlinx.coroutines.runBlocking {
                ModexCache.flushPendingWritesNow()
                ModexCache.clearMemoryOnly()
                assertTrue(extraMemoryCleared)
                assertNull(ModexCache.loadSessionMemory("dev1", "t1"))
                assertEquals(payload, ModexCache.loadSession("dev1", "t1"))

                val img = ByteArray(1024) { 0x5A }
                ModexCache.storeMediaNow("dev1", "img-key", img)
                assertArrayEquals(img, ModexCache.readMedia("dev1", "img-key"))

                val usage = ModexCache.totalDiskUsageBytes()
                assertTrue("Expected disk usage >= 5120, got $usage", usage >= 5120L)

                ModexCache.clearAllLocalCaches()
                assertTrue(extraDiskCleared)
                assertNull(ModexCache.loadSession("dev1", "t1"))
                assertNull(ModexCache.readMedia("dev1", "img-key"))
                assertEquals(0L, ModexCache.totalDiskUsageBytes())
            }
        } finally {
            ModexCache.unregisterExtraCache("katex-test")
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun paletteAndUserBubbleStylesHaveZeroMagentaPurplePink() {
        fun assertNoMagenta(label: String, color: androidx.compose.ui.graphics.Color) {
            val r = color.red
            val g = color.green
            val b = color.blue
            val max = maxOf(r, g, b)
            val min = minOf(r, g, b)
            val delta = max - min
            if (delta < 0.01f) return
            val l = (max + min) / 2f
            val s = delta / (1f - kotlin.math.abs(2f * l - 1f))
            var h =
                when (max) {
                    r -> 60f * (((g - b) / delta) % 6f)
                    g -> 60f * (((b - r) / delta) + 2f)
                    else -> 60f * (((r - g) / delta) + 4f)
                }
            if (h < 0f) h += 360f
            assertFalse(
                "$label has forbidden magenta/purple/pink hue=$h sat=$s",
                h in 270f..335f && s > 0.25f,
            )
        }

        for (dark in listOf(false, true)) {
            val p = Palette(dark)
            assertNoMagenta("accent/$dark", p.accent)
            assertNoMagenta("brand/$dark", p.brand)
            assertNoMagenta("blue/$dark", p.blue)
            assertNoMagenta("teal/$dark", p.teal)
            assertNoMagenta("green/$dark", p.green)
            assertNoMagenta("amber/$dark", p.amber)
            assertNoMagenta("orange/$dark", p.orange)
            assertNoMagenta("red/$dark", p.red)
            assertNoMagenta("slate/$dark", p.slate)
            for (name in listOf("blue", "teal", "green", "orange", "red", "slate", "purple", "pink", null)) {
                assertNoMagenta("sectionTint($name)/$dark", p.sectionTint(name))
            }
            for (style in UserBubbleStyle.entries) {
                val c = style.colors(dark)
                assertNoMagenta("${style.name}.bg/$dark", c.background)
                assertNoMagenta("${style.name}.fg/$dark", c.foreground)
                c.border?.let { assertNoMagenta("${style.name}.border/$dark", it) }
            }
        }
        assertEquals(7, UserBubbleStyle.entries.size)
        assertEquals(UserBubbleStyle.INDIGO, UserBubbleStyle.fromKey(null))
        assertEquals(UserBubbleStyle.INDIGO, UserBubbleStyle.fromKey("unknown"))
    }
}
