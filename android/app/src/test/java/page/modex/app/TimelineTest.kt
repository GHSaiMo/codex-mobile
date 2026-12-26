package page.modex.app

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class TimelineTest {
    private fun msg(id: String, role: String, text: String) =
        fields("id" to id, "role" to role, "text" to text)

    private fun turn(id: String, state: String, vararg items: Obj) =
        fields("id" to id, "status" to state, "items" to items.toList(), "startedAt" to 120)

    private fun event(kind: String, id: String, item: Obj) =
        fields("kind" to kind, "turnId" to id, "item" to item)

    private fun snapshot(vararg turns: Obj, cursor: String = "") =
        fields(
            "kind" to "snapshot",
            "canReadWorkspace" to true,
            "canCompact" to true,
            "history" to fields("turns" to turns.toList(), "cursor" to cursor),
        )

    private val saved =
        turn(
            "old",
            "completed",
            msg("prompt", "user", "older"),
            msg("same", "assistant", "finished"),
        )
    private val active =
        turn(
            "now",
            "inProgress",
            msg("prompt", "user", "initial"),
            msg("same", "assistant", "starting"),
        )

    private fun connected() = Timeline().receive(snapshot(saved, active))

    private fun update(t: Obj) = fields("kind" to "turn", "turn" to t)

    private fun delta(id: String, text: String) = event("delta", id, msg("same", "assistant", text))

    @Test
    fun deltasRequireAnActiveAuthorizedSnapshot() {
        assertEquals(Timeline(), Timeline().receive(delta("now", "after")))
        val online = connected()
        val offline = online.disconnected()
        assertFalse(offline.online)
        assertTrue(offline.features.isEmpty())
        assertEquals(offline, offline.receive(delta("now", "after")))
        denied(Fault.CHANGED) { offline.validate("steer", "now") }
        denied(Fault.INVALID) { Timeline().receive(fields("kind" to "snapshot")) }
    }

    @Test
    fun streamingOnlyMutatesTheMatchingTurnAndRole() {
        val t = connected().receive(delta("now", " more"))
        assertEquals("starting more", t.turns.last().reply)
        assertEquals("finished", t.turns.first().reply)
        assertEquals(t, t.receive(delta("old", "late")))
        assertEquals(t, t.receive(delta("unknown", "unexpected")))
        assertEquals(t, t.receive(event("textStart", "now", msg("prompt", "assistant", ""))))
        assertEquals(t, t.receive(event("item", "old", msg("same", "assistant", "late"))))
        assertEquals(t, t.receive(event("item", "now", msg("same", "user", "replacement"))))
    }

    @Test
    fun recycledItemStartsAfterTheNewPrompt() {
        val t =
            connected()
                .receive(event("item", "now", msg("follow", "user", "steer")))
                .receive(event("textStart", "now", msg("same", "assistant", "")))
                .receive(delta("now", "replacement"))
        assertEquals(
            listOf("initial", "steer", "replacement"),
            t.turns.last().items.map { it.str("text") },
        )
        val begin =
            Obj(event("item", "now", msg("same", "assistant", "new")) + fields("textStart" to true))
        assertEquals("new", t.receive(begin).turns.last().reply)
    }

    @Test
    fun reasoningAndActivityToolOutputDeltasMergeCleanly() {
        val r1 = event("delta", "now", msg("r1", "reasoning", "Step 1"))
        val r2 = event("delta", "now", msg("r1", "reasoning", " -> Step 2"))
        val aStart =
            event(
                "item",
                "now",
                fields(
                    "id" to "act1",
                    "role" to "activity",
                    "text" to "运行命令",
                    "toolKind" to "command",
                    "toolDetail" to "./gradlew test",
                    "status" to "inProgress",
                ),
            )
        val aDelta1 =
            event(
                "delta",
                "now",
                fields(
                    "id" to "act1",
                    "role" to "activity",
                    "toolKind" to "command",
                    "toolOutput" to "line1\n",
                ),
            )
        val aDelta2 =
            event(
                "delta",
                "now",
                fields(
                    "id" to "act1",
                    "role" to "activity",
                    "toolKind" to "command",
                    "toolOutput" to "line2\n",
                    "toolQuery" to "query-a",
                ),
            )
        val aDone =
            event(
                "item",
                "now",
                fields(
                    "id" to "act1",
                    "role" to "activity",
                    "text" to "运行命令",
                    "toolKind" to "command",
                    "toolDetail" to "./gradlew test",
                    "status" to "completed",
                    "toolExitCode" to 0,
                    "toolDurationMs" to 1250,
                ),
            )
        val t =
            connected()
                .receive(r1)
                .receive(r2)
                .receive(aStart)
                .receive(aDelta1)
                .receive(aDelta2)
                .receive(aDone)
        val reasoning = t.turns.last().items.first { it.id == "r1" }
        assertEquals("Step 1 -> Step 2", reasoning.str("text"))
        val activity = t.turns.last().items.first { it.id == "act1" }
        assertEquals("line1\nline2\n", activity.str("toolOutput"))
        assertEquals("command", activity.str("toolKind"))
        assertEquals("./gradlew test", activity.str("toolDetail"))
        assertEquals("query-a", activity.str("toolQuery"))
        assertEquals(0L, activity.int("toolExitCode"))
        assertEquals(1250L, activity.int("toolDurationMs"))
        assertEquals("completed", activity.str("status"))
    }

    @Test
    fun planRoleErrorKindChangedTitleForkParentAndRevertWork() {
        val planTurn =
            fields(
                "id" to "t_plan",
                "status" to "completed",
                "startedAt" to 200,
                "errorKind" to "context_overflow",
                "items" to listOf(msg("u1", "user", "make plan"), msg("p1", "plan", "1. Build")),
            )
        val snap =
            Obj(
                snapshot(saved, planTurn) +
                    fields("title" to "Initial Title", "forkParentId" to "parent-12345678")
            )
        val t = Timeline().receive(snap)
        assertEquals("Initial Title", t.liveTitle)
        assertEquals("parent-12345678", t.forkParentId)
        assertEquals("1. Build", t.turns.last().reply)
        assertEquals("context_overflow", t.turns.last().errorKind)

        val renamed = t.receive(fields("kind" to "changed", "title" to "Live Updated Title"))
        assertEquals("Live Updated Title", renamed.liveTitle)

        // Revert requires idle & non-empty turn
        renamed.validate("revert", "t_plan")
        val truncated = renamed.truncatedBefore("t_plan")
        assertEquals(listOf("old"), truncated.turns.map { it.id })

        // Live turn blocks revert
        denied(Fault.CHANGED) { connected().validate("revert", "now") }

        // Archived timeline loads read-only and blocks mutations
        val archived =
            Timeline().archived(fields("turns" to listOf(saved), "cursor" to "c1"))
        assertTrue(archived.online)
        assertTrue(archived.archived)
        assertEquals("c1", archived.cursor)
        denied(Fault.CHANGED) { archived.validate("start", "old") }
        denied(Fault.CHANGED) { archived.validate("revert", "old") }
    }

    @Test
    fun settledPartialEventsPreservePriorMessages() {
        val t =
            connected().receive(update(turn("now", "completed", msg("same", "assistant", "done"))))
        assertEquals("initial", t.turns.last().prompt)
        assertEquals("done", t.turns.last().reply)
        assertEquals(t, t.receive(update(active)))
        assertFalse(t.live)
        assertEquals(t, t.receive(event("textStart", "ghost", msg("same", "assistant", ""))))
        denied(Fault.CHANGED) { t.validate("steer", "now") }
        t.validate("start", "now")
    }

    @Test
    fun reconnectionUsesFreshBodyAndRetainsOlderPagesOnlyWithAnAnchor() {
        val earlier = turn("first", "completed")
        val t =
            Timeline()
                .receive(snapshot(saved, active, cursor = "p"))
                .older(fields("turns" to listOf(earlier, saved), "cursor" to ""), "p")
        val recovered =
            t.disconnected().receive(snapshot(saved, turn("now", "completed"), cursor = "p"))
        assertEquals(listOf("first", "old", "now"), recovered.turns.map { it.id })
        assertEquals("", recovered.cursor)
        assertTrue(recovered.online)
        assertFalse(recovered.live)
        val reset = recovered.receive(snapshot(turn("replacement", "completed")))
        assertEquals(listOf("replacement"), reset.turns.map { it.id })
    }

    @Test
    fun paginationRejectsStaleAndSelfReferentialCursors() {
        val t = Timeline().receive(snapshot(active, cursor = "good"))
        val page = fields("turns" to listOf(saved, saved), "cursor" to "good")
        assertEquals(t, t.older(page, "bad"))
        assertEquals("", t.older(page, "good").cursor)
        assertEquals(listOf("old", "now"), t.older(page, "good").turns.map { it.id })
    }

    @Test
    fun outlineDeduplicatesBoundariesAndNeverAssumesPartialTotals() = runBlocking {
        val rows =
            collectOutline("a") { token ->
                when (token) {
                    "a" -> fields("items" to listOf(active, saved), "cursor" to "b")
                    else -> fields("items" to listOf(saved, turn("first", "completed")))
                }
            }
        assertEquals(listOf("first", "old", "now"), rows?.map { it.id })
        assertNull(collectOutline("a") { fields("items" to listOf(saved), "cursor" to it) })
        assertNull(collectOutline("a") { Empty })
        var requests = 0
        assertNull(
            collectOutline("0") {
                fields("items" to listOf(saved), "cursor" to (++requests).toString())
            }
        )
        assertEquals(32, requests)
    }

    @Test
    fun desktopAdvancingDuringConfirmationInvalidatesAllOldActions() {
        val t = connected()
        for (kind in listOf("interrupt", "steer", "review", "enqueue")) {
            t.validate(kind, "now")
            denied(Fault.CHANGED) { t.validate(kind, "old") }
            val advanced =
                t.receive(update(turn("now", "completed")))
                    .receive(update(turn("next", "inProgress")))
            denied(Fault.CHANGED) { advanced.validate(kind, "now") }
        }
        for (kind in listOf("start", "startQueued", "compact", "fork", "revert")) denied(Fault.CHANGED) {
            t.validate(kind, "now")
        }
    }

    @Test
    fun approvalsOnlyLiveOnCurrentTurnAndResolveOnDesktop() {
        fun review(turn: String, v: String) =
            fields(
                "kind" to "review",
                "review" to fields("turn" to turn, "version" to v, "id" to "r"),
            )
        val t = connected().receive(review("old", "v0"))
        assertTrue(t.reviews.isEmpty())
        val r = t.receive(review("now", "v1")).receive(review("now", "v2"))
        assertEquals("v2", r.reviews.single().str("version"))
        assertTrue(r.receive(fields("kind" to "resolved", "reviewID" to "r")).reviews.isEmpty())
        assertTrue(r.disconnected().reviews.isEmpty())
        assertTrue(r.receive(update(turn("now", "interrupted"))).reviews.isEmpty())
    }

    @Test
    fun usageAndPlansAreScopedAndMissingUsageHasNoInventedPercent() {
        val u = fields("kind" to "usage", "turnId" to "now", "tokens" to 120, "window" to 500)
        val t = connected().receive(u)
        assertEquals(24, t.usage.usagePercent())
        assertNull(fields("window" to 0, "tokens" to 0).usagePercent())
        assertEquals(u, t.receive(Obj(u + fields("turnId" to "old"))).usage)
        assertTrue(
            t.receive(fields("kind" to "settings", "settings" to fields("model" to "changed")))
                .usage
                .isEmpty()
        )
        val plan =
            fields("kind" to "plan", "turnId" to "old", "steps" to listOf(fields("step" to "test")))
        assertTrue(t.receive(plan).steps.isEmpty())
        assertEquals(1, t.receive(Obj(plan + fields("turnId" to "now"))).steps["now"]?.size)
    }

    @Test
    fun compactionRequiresASettledChatAndAnEmptyKnownQueue() {
        val t = connected()
        val none = fields("items" to emptyList<String>(), "more" to false)
        assertNotNull(compactBlocked(t, none, null))
        val settled = t.receive(update(turn("now", "completed")))
        assertNull(compactBlocked(settled, none, null))
        assertNotNull(compactBlocked(settled, none, "now"))
        assertNotNull(compactBlocked(settled, Empty, null))
        assertNotNull(compactBlocked(settled, fields("items" to listOf(saved)), null))
        assertNotNull(compactBlocked(settled, Obj(none + fields("more" to true)), null))
    }

    @Test
    fun optimisticQueueMutationsBindBothEntryAndOrder() {
        val a = fields("id" to "one", "version" to "v1", "editable" to true)
        val b = fields("id" to "two", "version" to "v2", "editable" to false)
        val q = fields("order" to "original", "items" to listOf(a, b))
        fun edit(kind: String, row: Obj, order: String = "original", text: String = "") =
            queueEdit(q, "t", kind, "u", row, order, text)
        assertEquals("original", edit("moveQueuedUp", b).str("version"))
        assertEquals("v1", edit("editQueued", a, text = "next").str("version"))
        denied(Fault.CHANGED) { edit("moveQueuedDown", a, "stale") }
        denied(Fault.CHANGED) { edit("moveQueuedUp", a) }
        denied(Fault.CHANGED) { edit("deleteQueued", Obj(a + fields("version" to "changed"))) }
        denied(Fault.REJECTED) { edit("editQueued", a, text = " ") }
        denied(Fault.REJECTED) { edit("editQueued", b, text = "next") }
    }
}
