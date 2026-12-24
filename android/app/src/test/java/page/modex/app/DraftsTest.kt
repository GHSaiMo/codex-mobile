package page.modex.app

import org.junit.Assert.*
import org.junit.Test

class DraftsTest {
    private val a = fields("id" to "chat", "project" to "project")
    private val b = fields("id" to "other", "project" to "project")
    private val local = fields("id" to "", "project" to "chat", "local" to true)
    private val standalone = fields("id" to "", "local" to true)
    private val message =
        MessageDraft("draft", listOf("quote"), skills = listOf(fields("id" to "skill")))

    @Test
    fun projectsIndependentDraftsAndExistingThreadsHaveSeparateKeys() {
        val drafts = Drafts()
        drafts.save(a, message)
        drafts.save(local, MessageDraft("new"))
        drafts.save(standalone, MessageDraft("private"))
        assertTrue(drafts.take(b).empty)
        assertTrue(drafts.newIn(""))
        assertTrue(drafts.newIn("chat"))
        assertEquals(message, drafts.take(Obj(a + fields("title" to "renamed"))))
        assertTrue(drafts.take(a).empty)
        assertEquals("new", drafts.take(local).text)
        assertEquals("private", drafts.take(standalone).text)
        assertFalse(drafts.newIn("chat"))
    }

    @Test
    fun emptyDraftOrNewGrantNeverRestoresAnOldMessage() {
        val first = Drafts()
        first.save(a, message)
        assertTrue(Drafts().take(a).empty)
        first.save(a, MessageDraft(" "))
        assertFalse(first.contains(a))
        first.save(b, message)
        first.forget(b)
        assertFalse(first.contains(b))
    }

    @Test
    fun cacheEvictsOldestEntriesAndKeepsTheLatestDraft() {
        val drafts = Drafts(2)
        drafts.save(a, message)
        drafts.save(b, message)
        drafts.save(a, MessageDraft("latest"))
        drafts.save(local, message)
        assertFalse(drafts.contains(b))
        assertTrue(drafts.contains(a))
        val small = Drafts(bytes = 12)
        small.save(a, MessageDraft("1"))
        small.save(b, message)
        assertFalse(small.contains(a))
        assertEquals(message, small.take(b))
    }
}
