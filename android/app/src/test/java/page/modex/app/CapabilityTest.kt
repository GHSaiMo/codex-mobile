package page.modex.app

import org.junit.Assert.*
import org.junit.Test

class CapabilityTest {
    private val read = Access("*", "grant", setOf("schedules"), false)
    private val admin =
        read.copy(
            permissions =
                setOf(
                    "schedules",
                    "scheduleAdmin",
                    "mcpAdmin",
                    "skillAdmin",
                    "pluginAdmin",
                    "pluginLifecycle",
                )
        )
    private val row =
        fields(
            "id" to "1".repeat(64),
            "version" to "2".repeat(64),
            "chat" to fields("id" to "example"),
            "active" to true,
        )
    private val info = fields("available" to true, "create" to true, "items" to listOf(row))

    @Test
    fun draftDoesNotImplyScheduleAdministration() {
        fun build(a: Access, op: String, timing: Timing = Timing()) =
            scheduleRequest(a, info, op, "example", null, "标题", "示例", timing)
        assertEquals("schedule", build(read, "schedule").str("kind"))
        denied(Fault.DENIED) { build(read, "createSchedule") }
        denied(Fault.DENIED) { build(admin.copy(scope = "example"), "schedule") }
        denied(Fault.DENIED) { build(admin.copy(changed = true), "createSchedule") }
        val t = Timing("weekly", hour = 13, minute = 35, weekday = 5)
        val draft = build(admin, "createSchedule", t)
        assertEquals(t, Timing.from(fields("timing" to draft["schedule"])))
        denied(Fault.REJECTED) { build(admin, "schedule", t.copy(hour = 24)) }
        denied(Fault.REJECTED) { build(admin, "schedule", t.copy(weekday = 0)) }
        assertFalse(Timing("minutes", interval = 1441).valid)
        assertFalse(Timing("custom").valid)
        assertFalse(Timing.from(Empty).valid)
        assertEquals("电脑时间 UTC−03:30", zoneName(-12600))
        assertEquals("电脑本地时间", zoneName(null))
    }

    @Test
    fun scheduleEditsRequireTheHostSnapshotAndCorrectConversation() {
        fun request(op: String, thread: String, target: Obj = row) =
            scheduleRequest(admin, info, op, thread, target, "", "", Timing())
        val change = request("pauseSchedule", "example")
        assertEquals(row.id, change.str("entry"))
        assertEquals(row.str("version"), change.str("version"))
        assertFalse("schedule" in change)
        denied(Fault.CHANGED) { request("pauseSchedule", "other") }
        denied(Fault.CHANGED) { request("resumeSchedule", "example") }
        denied(Fault.CHANGED) {
            request("pauseSchedule", "example", Obj(row + fields("version" to "3".repeat(64))))
        }
    }

    @Test
    fun pluginToggleAndInstallationUseIndependentCapabilities() {
        val plugin =
            Obj(
                row +
                    fields(
                        "plugin" to fields("package" to true, "installed" to true, "toggle" to true)
                    )
            )
        fun available(grant: Access) = resourceActions(grant, "plugins", plugin).map { it.key }
        assertTrue(available(read).isEmpty())
        assertTrue(available(admin.copy(scope = "example")).isEmpty())
        assertTrue(available(admin.copy(changed = true)).isEmpty())
        assertEquals(
            listOf("enablePlugin"),
            available(admin.copy(permissions = setOf("pluginAdmin"))),
        )
        assertEquals(
            listOf("uninstallPlugin"),
            available(admin.copy(permissions = setOf("pluginLifecycle"))),
        )
        assertEquals(2, available(admin).size)
        assertTrue(resourceActions(admin, "mcp", row).isEmpty())
        assertTrue(resourceActions(admin, "skills", Empty).isEmpty())
        assertEquals("enableSkill", resourceActions(admin, "skills", row).single().key)
    }
}
