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

    @Test
    fun extractLeadingQuotesParsesMultipleBlocksAndTrimsTrailingBlankLines() {
        val raw = "> line1\n> line2\n\n> second quote\n\nActual prompt body  \n\n"
        val parsed = QuotedText.extractLeadingQuotes(raw)
        assertEquals(listOf("line1\nline2", "second quote"), parsed.quotes)
        assertEquals("Actual prompt body", parsed.body)

        val plain = "Hello Modex\n\n"
        val parsedPlain = QuotedText.extractLeadingQuotes(plain)
        assertTrue(parsedPlain.quotes.isEmpty())
        assertEquals("Hello Modex", parsedPlain.body)

        // > without space is not a quote block
        val nonQuote = ">not a quote"
        val parsedNon = QuotedText.extractLeadingQuotes(nonQuote)
        assertTrue(parsedNon.quotes.isEmpty())
        assertEquals(">not a quote", parsedNon.body)

        // Quote-only message
        val quoteOnly = "> just quoted\n"
        val parsedOnly = QuotedText.extractLeadingQuotes(quoteOnly)
        assertEquals(listOf("just quoted"), parsedOnly.quotes)
        assertEquals("", parsedOnly.body)
    }

    @Test
    fun dictationPunctuationAndAssemblerFollowContract() {
        val stripped = DictationPunctuation.stripTrailingPunctuation("你好世界。")
        assertEquals("你好世界", stripped.body)
        assertEquals("。", stripped.stripped)

        // Preserve ellipsis
        val ellipsis = DictationPunctuation.stripTrailingPunctuation("wait...")
        assertEquals("wait...", ellipsis.body)
        assertEquals("", ellipsis.stripped)

        assertEquals("第一句。第二句", DictationPunctuation.joinSegments("第一句", "第二句"))
        assertEquals("Hello. World", DictationPunctuation.joinSegments("Hello", "World"))
        assertEquals("/review check tests", DictationPunctuation.joinSegments("/review", "check tests"))
        assertEquals("你好？继续", DictationPunctuation.joinSegments("你好", "继续", "？"))

        val assembler = DictationTranscriptAssembler()
        assembler.beginSession("")
        assertNull(assembler.applyFinal("。。。", keepTrailingPunctuation = false))
        assertEquals("你好世界", assembler.applyFinal("你好世界！", keepTrailingPunctuation = false))
        // Second session restores stripped exclamation mark before joining
        assembler.beginSession("你好世界")
        assertEquals("你好世界！继续测试", assembler.applyFinal("继续测试。", keepTrailingPunctuation = false))

        // Auto-send strict guard
        assertTrue(
            DictationFlushResult("ok", recognizedNewSpeech = true, failed = false, completedCleanly = true, userEditedManually = false).canAutoSend
        )
        assertFalse(
            DictationFlushResult("ok", recognizedNewSpeech = true, failed = true, completedCleanly = true, userEditedManually = false).canAutoSend
        )
        assertFalse(
            DictationFlushResult("ok", recognizedNewSpeech = true, failed = false, completedCleanly = true, userEditedManually = true).canAutoSend
        )
        assertFalse(
            DictationFlushResult("   ", recognizedNewSpeech = true, failed = false, completedCleanly = true, userEditedManually = false).canAutoSend
        )

        // Draft store key stability
        val k1 = ModexDraftStore.storageKey("dev1", "thr1")
        val k2 = ModexDraftStore.storageKey("dev1", "thr1")
        val k3 = ModexDraftStore.storageKey("dev1", "thr2")
        assertEquals(k1, k2)
        assertNotEquals(k1, k3)
        assertEquals(26, k1.length) // "d_" + 24 hex chars
    }
}
