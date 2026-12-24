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
}
