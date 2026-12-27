package page.modex.app

import java.util.Base64
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class DemoGatewayTest {

    @Before
    fun setUp() {
        L10n.setLanguage(L10n.AppLang.ZH)
        DemoGateway.streamDelayMs = 8L
        DemoGateway.reset()
    }

    @After
    fun tearDown() {
        DemoGateway.streamDelayMs = 140L
        DemoGateway.reset()
        L10n.setLanguage(L10n.AppLang.SYSTEM)
    }

    @Test
    fun snapshotContainsFourScenariosAndAllAccessFlags() {
        val snap = DemoGateway.snapshot()
        assertTrue(snap.connected)
        assertEquals("darwin", snap.platform)
        assertTrue(snap.access.full)
        assertFalse(snap.access.changed)
        for (flag in Access.allFlags) {
            assertTrue("Expected access flag $flag granted in demo mode", snap.access.allows(flag))
        }

        // 3 active threads + 1 archived thread
        assertEquals(3, snap.chats.size)
        assertEquals(1, snap.archivedCount)
        assertEquals(1, snap.pendingAttention)
        assertEquals(1, snap.activeTerminals)

        val pinned = snap.chats.firstOrNull { it.id == DEMO_THREAD_E2EE }
        assertNotNull(pinned)
        assertTrue(pinned!!.pinned)
        assertEquals("approval", pinned.str("state"))

        val render = snap.chats.firstOrNull { it.id == DEMO_THREAD_RENDER }
        assertNotNull(render)
        assertTrue(render!!.flag("unread"))

        val algo = snap.chats.firstOrNull { it.id == DEMO_THREAD_ALGO }
        assertNotNull(algo)

        val archivedResp = DemoGateway.read("threads", mapOf("archived" to "1")).obj()
        val archivedRows = archivedResp["chats"].rows()
        assertEquals(1, archivedRows.size)
        assertEquals(DEMO_THREAD_ARCHIVED, archivedRows.first().id)
    }

    @Test
    fun historyLinkedDocumentAndUnifiedDiffWorkOffline() {
        val gw = Gateway(DemoGateway.createDemoDevice())
        val grant = DemoGateway.snapshot().access.version

        runBlocking {
            // Archived thread history loads cleanly
            val archHist = gw.read(grant, "history", mapOf("thread" to DEMO_THREAD_ARCHIVED, "archived" to "1")).obj()
            assertEquals(1, archHist["turns"].rows().size)

            // Linked ARCHITECTURE.md decodes from base64
            val docObj =
                gw.read(
                        grant,
                        "workspace",
                        mapOf("thread" to DEMO_THREAD_E2EE, "kind" to "document", "q" to "ARCHITECTURE.md"),
                    )
                    .obj()
            assertEquals("ARCHITECTURE.md", docObj.str("name"))
            val decoded = String(Base64.getDecoder().decode(docObj.str("data")), Charsets.UTF_8)
            assertTrue("Expected architecture markdown heading", decoded.contains("E2EE"))

            // Unified diff for E2EE thread activity
            val changes =
                gw.read(
                        grant,
                        "changes",
                        mapOf("thread" to DEMO_THREAD_E2EE, "turn" to "t1-1", "item" to "a1-3"),
                    )
                    .obj()
            val files = changes["files"].rows()
            assertEquals(1, files.size)
            assertEquals("host/relay/session.go", files.first().str("name"))
            assertTrue(files.first().str("diff").contains("NextBackoff"))

            // Rich rendering thread contains KaTeX, Mermaid, code blocks, GFM table, and checkboxes
            val renderHist = gw.read(grant, "history", mapOf("thread" to DEMO_THREAD_RENDER)).obj()
            val replyText = renderHist["turns"].rows().first()["items"].rows().last().str("text")
            assertTrue(replyText.contains("$$"))
            assertTrue(replyText.contains("```mermaid"))
            assertTrue(replyText.contains("```kotlin"))
            assertTrue(replyText.contains("```swift"))
            assertTrue(replyText.contains("```go"))
            assertTrue(replyText.contains("- [x]"))
        }
    }

    @Test
    fun sseEventsAndInteractiveSendStreamLiveDeltasAndComplete() = runBlocking {
        val gw = Gateway(DemoGateway.createDemoDevice())
        val grant = gw.state().access.version

        val received = mutableListOf<Obj>()
        val collector = launch {
            withTimeout(5_000L) {
                gw.events(DEMO_THREAD_ALGO, grant).collect { ev ->
                    received.add(ev)
                    if (
                        ev.str("kind") == "turn" &&
                            ev["turn"].obj().str("status") == "completed" &&
                            ev["turn"].obj().id != "t3-3"
                    ) {
                        throw kotlinx.coroutines.CancellationException("done")
                    }
                }
            }
        }

        // Wait briefly for initial snapshot + plan + usage
        withTimeout(2_000L) {
            while (received.none { it.str("kind") == "plan" }) {
                kotlinx.coroutines.delay(5L)
            }
        }
        assertTrue(received.any { it.str("kind") == "snapshot" })
        assertTrue(received.any { it.str("kind") == "plan" })
        assertTrue(received.any { it.str("kind") == "usage" })

        // Send interactive prompt via Gateway.write (validates checkReceipt too!)
        val receipt =
            gw.write(
                grant,
                action(
                    "start",
                    "thread" to DEMO_THREAD_ALGO,
                    "turn" to "t3-3",
                    "text" to "请分析一下 Mermaid 缓存优化方案",
                ),
            )
        val newTurnId = receipt.str("turn")
        assertTrue(newTurnId.isNotBlank() && newTurnId != "t3-3")

        collector.join()
        assertTrue(received.any { it.str("kind") == "delta" })
        val completedTurn =
            received.lastOrNull {
                it.str("kind") == "turn" && it["turn"].obj().id == newTurnId
            }
        assertNotNull(completedTurn)
        assertEquals("completed", completedTurn!!["turn"].obj().str("status"))

        // Also test creating a new draft chat
        val createReceipt =
            gw.write(
                grant,
                action(
                    "create",
                    "thread" to "",
                    "turn" to "",
                    "project" to DEMO_PROJECT_CODEX,
                    "text" to "新会话离线测试",
                ),
            )
        val createdTid = createReceipt.str("thread")
        assertTrue(createdTid.startsWith("demo-chat-"))
        assertTrue(gw.state().chats.any { it.id == createdTid })
    }

    @Test
    fun pendingApprovalResolvesLiveOnAcceptAndClearsAttention() = runBlocking {
        val gw = Gateway(DemoGateway.createDemoDevice())
        val grant = gw.state().access.version

        val events = mutableListOf<Obj>()
        val collector = launch {
            withTimeout(5_000L) {
                gw.events(DEMO_THREAD_E2EE, grant).collect { ev ->
                    events.add(ev)
                    if (
                        ev.str("kind") == "turn" &&
                            ev["turn"].obj().id == "t1-2" &&
                            ev["turn"].obj().str("status") == "completed"
                    ) {
                        throw kotlinx.coroutines.CancellationException("resolved")
                    }
                }
            }
        }

        withTimeout(2_000L) {
            while (events.none { it.str("kind") == "review" }) {
                kotlinx.coroutines.delay(5L)
            }
        }
        val review = events.first { it.str("kind") == "review" }["review"].obj()
        assertEquals("rev-demo-race", review.id)
        assertEquals("go test -race ./...", review.str("command"))

        val reply =
            fields(
                "id" to review.id,
                "version" to review.str("version"),
                "decision" to "accept",
            )
        gw.write(grant, action("review", "thread" to DEMO_THREAD_E2EE, "turn" to "t1-2", "reply" to reply))
        collector.join()

        assertTrue(events.any { it.str("kind") == "resolved" && it.str("reviewID") == "rev-demo-race" })
        val snapAfter = gw.state()
        assertEquals(0, snapAfter.pendingAttention)
        assertEquals("", snapAfter.chats.first { it.id == DEMO_THREAD_E2EE }.str("state"))
    }

    @Test
    fun pinSectionRenameArchiveUnarchiveRevertAndQueueWorkInMemory() = runBlocking {
        val gw = Gateway(DemoGateway.createDemoDevice())
        val grant = gw.state().access.version

        // Unpin & re-pin
        gw.write(grant, action("unpinThread", "thread" to DEMO_THREAD_E2EE))
        assertFalse(gw.state().chats.first { it.id == DEMO_THREAD_E2EE }.pinned)
        gw.write(grant, action("pinThread", "thread" to DEMO_THREAD_RENDER))
        assertTrue(gw.state().chats.first { it.id == DEMO_THREAD_RENDER }.pinned)

        // Create section & move
        val secReceipt = gw.write(grant, action("createSection", "text" to "发布准备"))
        val newSecId = secReceipt.outcome.orEmpty()
        assertTrue(newSecId.isNotBlank())
        gw.write(grant, action("moveSection", "thread" to DEMO_THREAD_ALGO, "turn" to "", "entry" to newSecId))
        assertEquals(newSecId, gw.state().chats.first { it.id == DEMO_THREAD_ALGO }.sectionId)

        // Rename
        gw.write(grant, action("rename", "thread" to DEMO_THREAD_ALGO, "text" to "新标题测试"))
        assertEquals("新标题测试", gw.state().chats.first { it.id == DEMO_THREAD_ALGO }.title)

        // Unarchive & Archive
        gw.write(grant, action("unarchive", "thread" to DEMO_THREAD_ARCHIVED))
        assertEquals(0, gw.state().archivedCount)
        assertTrue(gw.state().chats.any { it.id == DEMO_THREAD_ARCHIVED })
        gw.write(grant, action("archive", "thread" to DEMO_THREAD_ARCHIVED))
        assertEquals(1, gw.state().archivedCount)
        assertFalse(gw.state().chats.any { it.id == DEMO_THREAD_ARCHIVED })

        // Revert last turn of ALGO thread (3 turns -> 2 turns)
        gw.write(grant, action("revert", "thread" to DEMO_THREAD_ALGO, "turn" to "t3-3"))
        val histAfterRevert = gw.read(grant, "history", mapOf("thread" to DEMO_THREAD_ALGO)).obj()
        assertEquals(2, histAfterRevert["turns"].rows().size)

        // Queue enqueue / edit / delete
        gw.write(grant, action("enqueue", "thread" to DEMO_THREAD_E2EE, "turn" to "t1-2", "text" to "下一步检查文档"))
        val q1 = gw.read(grant, "queue", mapOf("thread" to DEMO_THREAD_E2EE)).obj()
        val qItem = q1["items"].rows().single()
        gw.write(
            grant,
            action(
                "editQueued",
                "thread" to DEMO_THREAD_E2EE,
                "turn" to "t1-2",
                "entry" to qItem.id,
                "version" to qItem.str("version"),
                "text" to "更新后的排队消息",
            ),
        )
        val q2 = gw.read(grant, "queue", mapOf("thread" to DEMO_THREAD_E2EE)).obj()
        assertEquals("更新后的排队消息", q2["items"].rows().single().str("text"))
        gw.write(
            grant,
            action(
                "deleteQueued",
                "thread" to DEMO_THREAD_E2EE,
                "turn" to "t1-2",
                "entry" to qItem.id,
                "version" to q2["items"].rows().single().str("version"),
            ),
        )
        assertTrue(gw.read(grant, "queue", mapOf("thread" to DEMO_THREAD_E2EE)).obj()["items"].rows().isEmpty())
    }

    @Test
    fun quotaResetCreditAndCockpitSwitchWorkInteractively() = runBlocking {
        val gw = Gateway(DemoGateway.createDemoDevice())
        val initialGrant = gw.state().access.version

        val limitsBefore = gw.read(initialGrant, "library", mapOf("kind" to "limits")).obj()
        assertEquals(72, limitsBefore["primary"].obj().remaining())
        assertEquals(84, limitsBefore["secondary"].obj().remaining())
        assertEquals(1L, limitsBefore.int("resets"))
        assertNotNull(limitsBefore["primary"].obj().quotaPace(System.currentTimeMillis() / 1000L))

        // Redeem reset credit
        val resetReceipt = gw.write(initialGrant, action("consumeResetCredit"))
        assertEquals("reset", resetReceipt.outcome)
        val limitsReset = gw.read(initialGrant, "library", mapOf("kind" to "limits")).obj()
        assertEquals(100, limitsReset["primary"].obj().remaining())
        assertEquals(100, limitsReset["secondary"].obj().remaining())
        assertEquals(0L, limitsReset.int("resets"))

        // Switch account via Cockpit
        val cockpit = gw.read(initialGrant, "library", mapOf("kind" to "cockpit")).obj()
        assertEquals("available", cockpit.str("status"))
        assertEquals(2, cockpit["backups"].rows().size)
        val teamHandle = cockpit["backups"].rows().last().str("switchHandle")
        val switchReceipt = gw.write(initialGrant, action("switchAccount", "entry" to teamHandle))
        val newGrant = switchReceipt.grantVersion
        assertNotNull(newGrant)
        assertNotEquals(initialGrant, newGrant)
        val cockpitAfter = gw.read(newGrant!!, "library", mapOf("kind" to "cockpit")).obj()
        assertEquals("team-ops@modex.dev", cockpitAfter.str("currentLabel"))
    }

    @Test
    fun secondaryBoardsPushChannelsAndVoiceSettingsOperateOffline() = runBlocking {
        val gw = Gateway(DemoGateway.createDemoDevice())
        val grant = gw.state().access.version

        assertEquals(3, gw.read(grant, "library", mapOf("kind" to "models")).rows().size)
        assertEquals(4, gw.read(grant, "library", mapOf("kind" to "skills")).rows().size)
        assertEquals(3, gw.read(grant, "library", mapOf("kind" to "mcp")).rows().size)
        assertEquals(2, gw.read(grant, "library", mapOf("kind" to "plugins")).rows().size)
        assertEquals(3, gw.read(grant, "library", mapOf("kind" to "market")).rows().size)
        assertEquals(3, gw.read(grant, "library", mapOf("kind" to "hooks")).rows().size)
        assertEquals(1, gw.read(grant, "library", mapOf("kind" to "memory")).rows().size)
        assertTrue(gw.read(grant, "library", mapOf("kind" to "usage")).obj()["dailyUsageBuckets"].rows().size >= 28)

        // Schedules validate cleanly with 64-hex IDs/versions
        val sched = gw.read(grant, "library", mapOf("kind" to "scheduling")).obj()
        assertEquals(2, sched["items"].rows().size)
        assertEquals(64, sched["items"].rows().first().id.length)

        // Push settings & external push channels CRUD + test
        val pushBefore = gw.requestJson(grant, "push/settings", "GET").obj()
        assertTrue(pushBefore.flag("enabled"))
        val pushAfter =
            gw.requestJson(grant, "push/settings", "PUT", body = fields("quiet_hours_enabled" to true)).obj()
        assertTrue(pushAfter.flag("quiet_hours_enabled"))
        assertTrue(gw.requestJson(grant, "push/test", "POST", body = Empty).obj().flag("ok"))

        val channelsBefore = gw.requestJson(grant, "push/channels", "GET").obj()["channels"].rows()
        assertEquals(2, channelsBefore.size)
        val createdCh =
            gw.requestJson(
                    grant,
                    "push/channels",
                    "POST",
                    body =
                        fields(
                            "type" to "webhook",
                            "name" to "Demo Hook",
                            "url" to "https://example.com/hook/demo",
                            "enabled" to true,
                        ),
                )
                .obj()["channel"]
                .obj()
        assertTrue(createdCh.id.isNotBlank())
        assertTrue(
            gw.requestJson(grant, "push/channels/${createdCh.id}/test", "POST", body = Empty)
                .obj()
                .flag("ok")
        )
        gw.requestJson(grant, "push/channels/${createdCh.id}", "DELETE")
        assertEquals(2, gw.requestJson(grant, "push/channels", "GET").obj()["channels"].rows().size)

        // Voice settings + realtime voices
        val voice =
            gw.requestJson(
                    grant,
                    "voice/settings",
                    "PUT",
                    body = fields("testConnection" to true, "trailingPunctuation" to "keep"),
                )
                .obj()
        assertTrue(voice.flag("testOk"))
        val rtVoices = gw.requestJson(grant, "realtime/voices", "GET").obj()
        assertTrue(rtVoices["voices"].rows().size >= 5)
        val rtFlow = gw.realtimeEvents("demo-rt-1", grant).take(1).toList()
        assertEquals("session.ready", rtFlow.single().str("type"))
    }

    @Test
    fun demoDeviceIsValidEphemeralAndZeroVaultMutation() {
        val realHosts = Hosts()
        val demoDevice = DemoGateway.createDemoDevice()
        assertTrue(DemoGateway.isDemoDevice(demoDevice.id))
        assertTrue(demoDevice.host.valid())
        // Real Hosts container remains completely empty/unmodified
        assertTrue(realHosts.devices.isEmpty())
        assertNull(realHosts.current)

        val gw = Gateway(demoDevice)
        val transport = gw.lastActiveTransport()
        assertNotNull(transport)
        assertTrue(transport!!.isLan)
        assertEquals(1, transport.rttMs)
    }
}
