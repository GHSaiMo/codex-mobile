package page.modex.app

import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class PermissionTest {
    private val previousLanguage = L10n.getLanguagePreference()

    @Before
    fun pinSimplifiedChineseLocale() {
        L10n.setLanguage(L10n.AppLang.ZH)
    }

    @After
    fun restoreLocale() {
        L10n.setLanguagePreference(previousLanguage)
    }

    @Test
    fun grantsAreIndependentAndChangesOnlyGoOnDirectStarts() {
        val legacy = fields("scope" to "*", "grantVersion" to "a", "review" to true)
        val standard = Access.from(Obj(legacy + fields("permissionModes" to true)))
        val full = standard.copy(permissions = standard.permissions + "fullAccess")
        val change = PermissionChange(PermissionMode.Full, "a".repeat(64))
        assertFalse(PermissionMode.Workspace.allowed(Access.from(legacy)))
        assertTrue(PermissionMode.ReadOnly.allowed(standard))
        denied(Fault.DENIED) { change.forMessage("start", standard) }
        denied(Fault.DENIED) { change.forMessage("start", full.copy(scope = "thread")) }
        denied(Fault.DENIED) { change.forMessage("start", full.copy(changed = true)) }
        denied(Fault.CHANGED) { change.copy(version = "").forMessage("start", full) }
        for (kind in listOf("start", "standalone", "create"))
            assertEquals(fields("mode" to "full", "version" to change.version), change.forMessage(kind, full))
        for (kind in listOf("enqueue", "interrupt", "steer", "review", "compact"))
            assertNull(change.forMessage(kind, full))
    }

    @Test
    fun staleSelectionRequiresAnExplicitChoiceAndDraftsRetainNoAuthority() {
        val requested = PermissionChange(PermissionMode.ReadOnly, "a".repeat(64))
        val pending = PermissionDraft.Pending(requested)
        assertEquals(requested, pending.change)
        val expired = pending.invalidate()
        assertEquals(PermissionDraft.Expired, expired)
        assertNull(expired.change)
        assertEquals(expired, expired.invalidate())
        assertEquals(PermissionDraft.Inherit, PermissionDraft.Inherit.invalidate())
        val row = fields("id" to "chat")
        val drafts = Drafts()
        drafts.save(row, MessageDraft("draft", checkPermission = true))
        val restored = drafts.take(row)
        assertEquals("draft", restored.text)
        assertTrue(restored.checkPermission)
        assertFalse(drafts.take(row).checkPermission)
    }

    @Test
    fun desktopPermissionFollowsSnapshotsAndLiveUpdates() {
        val t =
            Timeline().receive(
                fields(
                    "kind" to "snapshot",
                    "settings" to fields("permission" to "readOnly"),
                    "history" to fields("turns" to emptyList<Obj>(), "cursor" to ""),
                )
            )
        assertEquals("只读", permissionTitle(t.settings.str("permission")))
        val updated = t.receive(fields("kind" to "settings", "settings" to fields("permission" to "workspace")))
        assertEquals("默认权限", permissionTitle(updated.settings.str("permission")))
        assertEquals("会话权限", permissionTitle("unknown"))
    }
}
