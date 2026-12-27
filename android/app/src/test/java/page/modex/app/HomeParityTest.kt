package page.modex.app

import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.LaptopMac
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class HomeParityTest {
    @Before
    fun pinSimplifiedChineseLocale() {
        L10n.setLanguage(L10n.AppLang.ZH)
    }

    @After
    fun resetLocale() {
        L10n.setLanguage(L10n.AppLang.SYSTEM)
    }
    private fun makeHost(pinChar: Char): Host =
        Host(
            addresses = listOf("192.168.50.10"),
            port = 8443,
            pin = pinChar.toString().repeat(64),
        )

    private fun makeDevice(id: String, name: String, pinChar: Char): Device =
        Device(
            id = id,
            host = makeHost(pinChar),
            token = "a".repeat(43),
            name = name,
        )

    private fun makeSnapshot(
        chats: List<Obj> = emptyList(),
        projects: List<Obj> = emptyList(),
        sections: List<Obj>? = null,
        pendingAttention: Int = 0,
        activeTerminals: Int = 0,
        archivedCount: Int? = null,
        platform: String = "darwin",
        cursor: String = "",
        projectsPartial: Boolean = false,
    ): Snapshot =
        Snapshot(
            fields(
                "connected" to true,
                "scope" to "*",
                "grantVersion" to "v1",
                "platform" to platform,
                "cursor" to cursor,
                "chats" to chats,
                "projects" to projects,
                "sections" to sections,
                "pendingAttention" to pendingAttention,
                "activeTerminals" to activeTerminals,
                "archivedCount" to archivedCount,
                "projectsPartial" to projectsPartial,
            )
        )

    @Test
    fun singleHostNeverShowsChevronOrAmberPendingDotAndHonorsHostTitleToggle() {
        assertEquals("Modex", resolveHomeTitleText(useHostTitle = false, activeLabel = "Mac Studio"))
        assertEquals("Mac Studio", resolveHomeTitleText(useHostTitle = true, activeLabel = "Mac Studio"))
        assertEquals("Modex", resolveHomeTitleText(useHostTitle = true, activeLabel = "   "))

        assertFalse(shouldShowHostChevron(0))
        assertFalse(shouldShowHostChevron(1))
        assertTrue(shouldShowHostChevron(2))

        // Single host must NEVER display inactive pending dot even if collapsed
        assertFalse(shouldShowInactiveHostPendingDot(hostCount = 1, collapsed = true, hasInactivePending = true))
        assertFalse(shouldShowInactiveHostPendingDot(hostCount = 2, collapsed = false, hasInactivePending = true))
        assertTrue(shouldShowInactiveHostPendingDot(hostCount = 2, collapsed = true, hasInactivePending = true))
    }

    @Test
    fun hostSummaryCacheTracksInactivePendingActionsAndOsIcons() {
        HostSummaryCache.clear()
        val d1 = makeDevice("d1", "MacBook", '1')
        val d2 = makeDevice("d2", "WinBox", '2')
        val singleHost = Hosts(listOf(d1), active = "d1")
        val multiHost = Hosts(listOf(d1, d2), active = "d1")

        val snapWithPending =
            makeSnapshot(
                chats = listOf(fields("id" to "c1", "state" to "approval", "active" to true)),
                pendingAttention = 2,
                platform = "windows",
            )
        HostSummaryCache.record("d2", snapWithPending)

        assertFalse(HostSummaryCache.hasPendingActionOnInactiveHost(singleHost))
        assertTrue(HostSummaryCache.hasPendingActionOnInactiveHost(multiHost))
        assertEquals(2, HostSummaryCache.summary("d2")?.action)

        assertEquals(RI.LaptopMac, HostSummaryCache.platformIcon("darwin"))
        assertEquals(RI.LaptopMac, HostSummaryCache.platformIcon("macOS"))
        assertEquals(RI.DesktopWindows, HostSummaryCache.platformIcon("win32"))
        assertEquals(RI.Dns, HostSummaryCache.platformIcon("linux"))
        HostSummaryCache.clear()
    }

    @Test
    fun conversationBadgesAndRunningCommandDifferentiateCleanly() {
        assertEquals("待回答", fields("state" to "question", "active" to true).badge())
        assertEquals("待审批", fields("state" to "approval", "active" to true).badge())
        assertEquals("异常", fields("state" to "error").badge())
        assertEquals("执行命令", fields("active" to true, "runningCommand" to true).badge())
        assertEquals("运行中", fields("active" to true, "runningCommand" to false).badge())
        assertEquals("", fields("active" to false).badge())

        assertEquals("GPT-5.3-Codex", formatModelLabel("gpt-5.3-codex"))
        assertEquals("GPT-5-Mini", formatModelLabel("gpt-5-mini-latest"))
        assertNull(formatModelLabel("   "))
        assertEquals("Clean Title", sanitizeSingleLineTitle("  Clean\r\nTitle \n "))
    }

    @Test
    fun homeSortingHonorsServerSectionPositionAndCreatedOrder() {
        val c1 =
            fields(
                "id" to "c1",
                "pinned" to true,
                "sectionId" to PINNED_SECTION_ID,
                "sectionPosition" to 2,
                "created" to 100,
                "updated" to 500,
            )
        val c2 =
            fields(
                "id" to "c2",
                "pinned" to true,
                "sectionId" to PINNED_SECTION_ID,
                "sectionPosition" to 0,
                "created" to 50,
                "updated" to 200,
            )
        val c3 = fields("id" to "c3", "created" to 400, "updated" to 300)
        val c4 = fields("id" to "c4", "created" to 250, "updated" to 600)

        val byCreated =
            sortConversationsForHome(
                chats = listOf(c1, c2, c3, c4),
                sortOrder = "created",
                hasServerSections = true,
                isPinned = { it.pinned },
            )
        // Pinned ordered by 0-based sectionPosition (c2 then c1), followed by unpinned by created desc (c3 then c4)
        assertEquals(listOf("c2", "c1", "c3", "c4"), byCreated.map { it.id })
    }

    @Test
    fun crossProjectAttentionGroupingFlatteningAndDefaultNewTargetWork() {
        val chats =
            listOf(
                fields("id" to "a", "project" to "p1", "state" to "approval"),
                fields("id" to "b", "project" to "p2", "state" to "question"),
                fields("id" to "c", "project" to "p2", "state" to "idle"),
            )
        assertEquals(1, computeCrossProjectAttentionCount(chats, "p1", serverPendingAttention = 1))
        assertEquals(3, computeCrossProjectAttentionCount(chats, "p1", serverPendingAttention = 4))

        assertEquals("不分组", resolveEffectiveGrouping("项目", query = "foo", projectFilter = null))
        assertEquals("不分组", resolveEffectiveGrouping("项目", query = "", projectFilter = "p1"))
        assertEquals("状态", resolveEffectiveGrouping("状态", query = "", projectFilter = "p1"))
        assertEquals("项目", resolveEffectiveGrouping("项目", query = "", projectFilter = null))

        val snap =
            makeSnapshot(
                projects =
                    listOf(
                        fields("id" to "p1", "name" to "Alpha"),
                        fields("id" to "p2", "name" to "Beta", "unavailable" to true),
                    )
            )
        assertEquals("", resolveDefaultNewChatTarget(snap, null, "independent", "p1"))
        assertEquals("p1", resolveDefaultNewChatTarget(snap, null, "lastProject", "p1"))
        assertNull(resolveDefaultNewChatTarget(snap, null, "lastProject", "p2"))
        assertNull(resolveDefaultNewChatTarget(snap, null, "ask", "p1"))
    }

    @Test
    fun archiveTitleAndDraftLaunchpadStarterBehaveAsExpected() {
        assertEquals("已归档会话 (12)", formatArchiveSheetTitle("", 12, 5, hasMoreCursor = false))
        assertEquals("已归档会话 (12+)", formatArchiveSheetTitle("", 12, 5, hasMoreCursor = true))
        assertEquals("已归档会话 (3)", formatArchiveSheetTitle("bug", 12, 3, hasMoreCursor = false))
        assertEquals("已归档会话", formatArchiveSheetTitle("", 0, 0, hasMoreCursor = false))

        val starter = "请帮我审查：\n"
        assertEquals(starter, applyLaunchpadStarter("   ", starter))
        assertEquals(starter + "hello", applyLaunchpadStarter("hello", starter))
        assertEquals(starter + "hello", applyLaunchpadStarter(starter + "hello", starter))
    }

    @Test
    fun quotaThresholdsPaceWindowSelectorAndResetCreditsMatchMgyAndIos() {
        // MGY/iOS thresholds: <20 red, <50 orange, >=50 green
        assertEquals(QuotaSeverity.CRITICAL, quotaSeverity(0))
        assertEquals(QuotaSeverity.CRITICAL, quotaSeverity(19))
        assertEquals(QuotaSeverity.WARNING, quotaSeverity(20))
        assertEquals(QuotaSeverity.WARNING, quotaSeverity(49))
        assertEquals(QuotaSeverity.HEALTHY, quotaSeverity(50))
        assertEquals(QuotaSeverity.HEALTHY, quotaSeverity(100))
        assertEquals(QuotaSeverity.UNKNOWN, quotaSeverity(null))

        // Pace needle: 5h window (300m = 18000s), halfway through -> expected 50% remaining
        val now = 1_700_000_000L
        val overPacingWindow =
            fields(
                "usedPercent" to 60, // 40% remaining (< 50 - 5)
                "windowDurationMins" to 300,
                "resetsAt" to (now + 9_000L),
            )
        val paceOver = overPacingWindow.quotaPace(now)!!
        assertEquals(50.0, paceOver.expectedRemainingPercent, 0.01)
        assertTrue(paceOver.isOverPacing)

        val healthyPaceWindow =
            fields(
                "usedPercent" to 40, // 60% remaining
                "windowDurationMins" to 300,
                "resetsAt" to (now + 9_000L),
            )
        assertFalse(healthyPaceWindow.quotaPace(now)!!.isOverPacing)
        assertNull(fields("usedPercent" to 20, "windowDurationMins" to 30, "resetsAt" to (now + 600)).quotaPace(now))

        // Window selection (auto / 5h / weekly)
        val limits =
            fields(
                "primary" to fields("usedPercent" to 30, "windowDurationMins" to 300), // 70% rem
                "secondary" to fields("usedPercent" to 65, "windowDurationMins" to 10080), // 35% rem
                "resetCredits" to
                    listOf(
                        fields("index" to 1, "expiresAt" to (now + 10L * 86400L) * 1000L, "resetType" to "codexRateLimits"),
                        fields("index" to 2, "expiresAt" to (now + 2L * 86400L), "resetType" to "codexRateLimits"),
                    ),
            )
        assertEquals(35, limits.selectQuotaWindow("auto")?.remaining())
        assertEquals(70, limits.selectQuotaWindow("5h")?.remaining())
        assertEquals(35, limits.selectQuotaWindow("weekly")?.remaining())

        val earliest = earliestResetCredit(limits)!!
        assertEquals(2, earliest.index)
        assertTrue(earliest.isExpiringSoon(now))
        assertTrue(hasQuotaToSpare(limits))
        assertTrue(resetCreditOutcomeMessage("reset").second)
        assertFalse(resetCreditOutcomeMessage("nothingToReset").second)
        assertFalse(resetCreditOutcomeMessage("alreadyRedeemed").second)
        assertFalse(resetCreditOutcomeMessage("noCredit").second)
    }

    @Test
    fun deduplicateQuotaAccountsMergesUniqueSilentSessionsAndPreservesMultiWorkspace() {
        val native =
            listOf(
                NativeSessionEntry(1, "me@ex.com", "Personal", "personal", current = true, switchHandle = "h0"),
                NativeSessionEntry(2, "backup1@ex.com", null, "personal", current = false, switchHandle = "h1"),
                NativeSessionEntry(3, "shared@ex.com", "WS-A", "workspace", current = false, switchHandle = "h2"),
                NativeSessionEntry(4, "shared@ex.com", "WS-B", "workspace", current = false, switchHandle = "h3"),
            )
        val cockpit =
            fields(
                "status" to "available",
                "currentLabel" to "me@ex.com",
                "backups" to
                    listOf(
                        fields("number" to 1, "label" to "me@ex.com", "status" to "available", "switchHandle" to "c0"),
                        fields("number" to 2, "label" to "backup1@ex.com", "status" to "available", "switchHandle" to "c1"),
                        fields("number" to 3, "label" to "shared@ex.com", "status" to "available", "switchHandle" to "c2"),
                    ),
            )
        val result = deduplicateQuotaAccounts(native, cockpit, showBackups = true)
        // backup1@ex.com is uniquely matched and merged onto Cockpit card as native silent switch!
        // shared@ex.com has 2 workspaces so BOTH stay in standaloneNative, and Cockpit card uses c2!
        assertEquals(2, result.standaloneNative.size)
        assertEquals(listOf("WS-A", "WS-B"), result.standaloneNative.map { it.workspace })
        assertEquals(2, result.cockpitBackups.size)

        val merged = result.cockpitBackups.first { it.label == "backup1@ex.com" }
        assertTrue(merged.isNativeSilent)
        assertEquals("h1", merged.effectiveHandle)

        val unmerged = result.cockpitBackups.first { it.label == "shared@ex.com" }
        assertFalse(unmerged.isNativeSilent)
        assertEquals("c2", unmerged.effectiveHandle)
    }

    @Test
    fun usageExportThemesContainZeroMagentaPurpleOrPinkHues() {
        fun hueDegrees(argb: Int): Double? {
            val r = ((argb shr 16) and 0xff) / 255.0
            val g = ((argb shr 8) and 0xff) / 255.0
            val b = (argb and 0xff) / 255.0
            val maxC = maxOf(r, g, b)
            val minC = minOf(r, g, b)
            val delta = maxC - minC
            if (delta < 0.04) return null // near-neutral
            val raw =
                when (maxC) {
                    r -> ((g - b) / delta) % 6.0
                    g -> ((b - r) / delta) + 2.0
                    else -> ((r - g) / delta) + 4.0
                }
            val deg = raw * 60.0
            return if (deg < 0.0) deg + 360.0 else deg
        }

        fun assertNoMagentaOrPink(label: String, argb: Int) {
            val hue = hueDegrees(argb) ?: return
            assertFalse(
                "$label (#%08x) hue=%.1f° violates zero-magenta/purple/pink redline".format(
                    argb,
                    hue,
                ),
                hue in 255.0..350.0,
            )
        }

        for (theme in UsageExportTheme.entries) {
            val stops = usageExportSkyStops(theme)
            stops.forEachIndexed { i, argb -> assertNoMagentaOrPink("${theme.key}.stop$i", argb) }
            // Also verify linear midpoints between adjacent gradient stops stay free of dusty violet/pink
            for (i in 0 until stops.lastIndex) {
                val c1 = stops[i]
                val c2 = stops[i + 1]
                val midR = (((c1 shr 16) and 0xff) + ((c2 shr 16) and 0xff)) / 2
                val midG = (((c1 shr 8) and 0xff) + ((c2 shr 8) and 0xff)) / 2
                val midB = ((c1 and 0xff) + (c2 and 0xff)) / 2
                val mid = (0xff shl 24) or (midR shl 16) or (midG shl 8) or midB
                assertNoMagentaOrPink("${theme.key}.mid$i", mid)
            }
            assertNoMagentaOrPink("${theme.key}.accent", usageExportAccentArgb(theme))
        }

        assertEquals(UsageExportTheme.NIGHT, UsageExportTheme.fromKey("midnight"))
        assertEquals(UsageExportTheme.DUSK, UsageExportTheme.fromKey("dusk"))
        assertEquals(UsageExportTheme.DAY, UsageExportTheme.fromKey("day"))
    }

    @Test
    fun swipeTrayDimensionsMatchMgySpecs() {
        assertEquals(72f, CARD_SWIPE_LEFT_TRAY_DP, 0.01f)
        assertEquals(124f, CARD_SWIPE_RIGHT_TRAY_DP, 0.01f)
        assertEquals(10f, CARD_SWIPE_ACTION_GAP_DP, 0.01f)
    }

    @Test
    fun quotaStripStateHintDistinguishesServiceUnavailableFromOffline() {
        // HTTP 503 (Fault.SERVICE): gateway is online, waiting for desktop Codex recovery.
        assertEquals(
            "等待共享桌面",
            resolveQuotaStripStateHint(
                accountChanged = false,
                online = false,
                issue = Fault.SERVICE.note,
                issueFault = Fault.SERVICE,
            ),
        )
        // True connectivity loss (Fault.OFFLINE / Fault.CERTIFICATE / unknown null fault) shows 网关离线.
        assertEquals(
            "网关离线",
            resolveQuotaStripStateHint(
                accountChanged = false,
                online = false,
                issue = Fault.OFFLINE.note,
                issueFault = Fault.OFFLINE,
            ),
        )
        assertEquals(
            "网关离线",
            resolveQuotaStripStateHint(
                accountChanged = false,
                online = false,
                issue = Fault.CERTIFICATE.note,
                issueFault = Fault.CERTIFICATE,
            ),
        )
        assertEquals(
            "网关离线",
            resolveQuotaStripStateHint(
                accountChanged = false,
                online = false,
                issue = "网络异常",
                issueFault = null,
            ),
        )
        // Account change takes precedence over transient issues.
        assertEquals(
            "账号已切换",
            resolveQuotaStripStateHint(
                accountChanged = true,
                online = false,
                issue = Fault.SERVICE.note,
                issueFault = Fault.SERVICE,
            ),
        )
        assertEquals(
            "账号已切换",
            resolveQuotaStripStateHint(
                accountChanged = false,
                online = false,
                issue = Fault.CHANGED.note,
                issueFault = Fault.CHANGED,
            ),
        )
        // Online & idle-waiting states.
        assertEquals(
            "已连接共享服务",
            resolveQuotaStripStateHint(
                accountChanged = false,
                online = true,
                issue = null,
                issueFault = null,
            ),
        )
        assertEquals(
            "等待共享桌面",
            resolveQuotaStripStateHint(
                accountChanged = false,
                online = false,
                issue = null,
                issueFault = null,
            ),
        )
    }

    @Test
    fun codexPlanBadgesAndEmailMaskingMatchCockpitSpecs() {
        assertEquals("PRO 200", codexPlanDisplayLabel("pro"))
        assertEquals("PRO 200", codexPlanDisplayLabel("pro_200"))
        assertEquals("PRO 100", codexPlanDisplayLabel("prolite"))
        assertEquals("PRO 100", codexPlanDisplayLabel("pro-5x"))
        assertEquals("PRO 500", codexPlanDisplayLabel("promax"))
        assertEquals("PRO 500", codexPlanDisplayLabel("pro_500"))
        assertEquals("PLUS", codexPlanDisplayLabel("plus"))
        assertEquals("FREE", codexPlanDisplayLabel("free"))
        assertEquals("API", codexPlanDisplayLabel("API_KEY"))
        assertEquals("TEAM", codexPlanDisplayLabel("team"))
        assertEquals("BUSINESS", codexPlanDisplayLabel("business"))
        assertEquals("ENTERPRISE", codexPlanDisplayLabel("enterprise"))

        assertEquals(CodexPlanBadgeVariant.PRO_200, CodexPlanBadgeVariant.resolve("pro"))
        assertEquals(CodexPlanBadgeVariant.PRO_100, CodexPlanBadgeVariant.resolve("prolite"))
        assertEquals(CodexPlanBadgeVariant.PRO_500, CodexPlanBadgeVariant.resolve("promax"))
        assertEquals(CodexPlanBadgeVariant.PLUS, CodexPlanBadgeVariant.resolve("plus"))
        assertEquals(CodexPlanBadgeVariant.API, CodexPlanBadgeVariant.resolve("API_KEY"))
        assertEquals(CodexPlanBadgeVariant.FREE, CodexPlanBadgeVariant.resolve("free"))

        assertEquals("a******n@g***l.com", maskAccountEmail("alice.chen@gmail.com"))
        assertEquals("a*@b*.io", maskAccountEmail("a@b.io"))
        assertEquals("plain-label", maskAccountEmail("plain-label"))

        // Verify zero magenta/bright-purple/pink hues across all badge variants in light & dark mode.
        fun hueDegrees(color: androidx.compose.ui.graphics.Color): Double? {
            val r = color.red.toDouble()
            val g = color.green.toDouble()
            val b = color.blue.toDouble()
            val maxC = maxOf(r, g, b)
            val minC = minOf(r, g, b)
            val delta = maxC - minC
            if (delta < 0.04) return null
            val raw =
                when (maxC) {
                    r -> ((g - b) / delta) % 6.0
                    g -> ((b - r) / delta) + 2.0
                    else -> ((r - g) / delta) + 4.0
                }
            val deg = raw * 60.0
            return if (deg < 0.0) deg + 360.0 else deg
        }

        for (dark in listOf(false, true)) {
            for (variant in CodexPlanBadgeVariant.entries) {
                val tokens = codexPlanBadgeTokens(variant, dark)
                val colors = tokens.gradientStops + listOf(tokens.textColor, tokens.borderColor)
                for (c in colors) {
                    val hue = hueDegrees(c) ?: continue
                    assertFalse(
                        "${variant.name} (dark=$dark) hue=%.1f° violates zero-magenta redline".format(hue),
                        hue in 255.0..350.0,
                    )
                }
            }
        }
    }
}
