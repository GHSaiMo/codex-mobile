package page.modex.app

import java.io.ByteArrayInputStream
import java.nio.charset.CharacterCodingException
import org.junit.Assert.*
import org.junit.Test

class InputTest {
    @Test
    fun textImportsPreserveCodeAndRejectBinaryAndOversizeContent() {
        val code = "class Demo {\n    // 原文\n}\n"
        assertEquals(code, readDraft(("\ufeff" + code).byteInputStream()))
        assertEquals("请检查\n\n" + code, insertDraft("请检查", code, emptyList()))
        assertThrows(CharacterCodingException::class.java) {
            readDraft(ByteArrayInputStream(byteArrayOf(0xc3.toByte())))
        }
        for (input in listOf("  \r\n", "a\u0000b", "文".repeat(21334))) {
            assertThrows(IllegalArgumentException::class.java) {
                readDraft(input.byteInputStream())
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            insertDraft("test", "a".repeat(63000), listOf("文".repeat(500)))
        }
        val large = ByteArrayInputStream(ByteArray(256000))
        assertThrows(IllegalArgumentException::class.java) { readDraft(large) }
        assertEquals(192000, large.available())
    }

    @Test
    fun mentionsQuoteFileNamesWithSpaces() {
        assertEquals("@src/main.kt ", fileMention("src/main.kt"))
        assertEquals("@\"docs/quick start.md\" ", fileMention("docs/quick start.md"))
        assertEquals("@\"say \\\"ok\\\".md\" ", fileMention("say \"ok\".md"))
    }

    @Test
    fun filteredCreationFallsBackToPickerIfProjectIsGone() {
        fun snapshot(partial: Boolean) =
            Snapshot(
                fields(
                    "projectsPartial" to partial,
                    "projects" to
                        listOf(
                            fields("id" to "mobile"),
                            fields("id" to "missing", "unavailable" to true),
                        ),
                    "connected" to true,
                    "chats" to emptyList<String>(),
                )
            )
        val s = snapshot(false)
        assertNull(s.newChatTarget(null))
        assertNull(s.newChatTarget("missing"))
        assertNull(s.newChatTarget("no-longer-listed"))
        assertEquals("", s.newChatTarget(""))
        assertEquals("mobile", s.newChatTarget("mobile"))
        assertNull(snapshot(true).newChatTarget(""))
    }

    @Test
    fun aVerticalOrDisallowedSwipeNeverOpensActions() {
        fun lock(x: Float, y: Float, left: Boolean = true) =
            classifySwipeDirectionLock(x, y, 16f, 8f, true, left)
        assertEquals(SwipeDirectionLock.UNDECIDED, lock(15f, 1f))
        assertEquals(SwipeDirectionLock.YIELD_VERTICAL, lock(20f, 20f))
        assertEquals(SwipeDirectionLock.YIELD_VERTICAL, lock(-50f, 2f, false))
        assertEquals(SwipeDirectionLock.LOCK_HORIZONTAL, lock(-40f, 4f))
        assertEquals(SwipeDirectionLock.LOCK_HORIZONTAL, lock(33f, 4f))
        assertEquals(0f to 90f, resolveConversationSwipeDragBounds(90f, true, 90f, 90f))
        assertEquals(-90f to 0f, resolveConversationSwipeDragBounds(-90f, true, 90f, 90f))
        fun end(offset: Float, speed: Float = 0f) =
            resolveConversationSwipeTargetOffset(0f, offset, speed, true, 90f, 90f, 1f)
        assertEquals(0f, end(20f), 0f)
        assertEquals(-90f, end(-52f), 0f)
        assertEquals(90f, end(40f, 900f), 0f)
    }
}
