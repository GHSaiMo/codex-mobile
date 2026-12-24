package page.modex.app

import java.time.LocalDate
import org.junit.Assert.*
import org.junit.Test

class InteractionTest {
    @Test
    fun effortMenuTracksTheModelWhereTheFingerEntered() {
        val sizes = listOf(2, 1, 3, 2)
        fun Hover.drag(x: Int, y: Int) = move(x.toFloat(), y.toFloat(), 160f, 160f, 40f, sizes)
        val third = Hover().drag(50, 94)
        assertEquals(Hover(2), third)
        assertEquals(Hover(2, 0), third.drag(191, 48))
        assertEquals(Hover(2, 2), third.drag(225, 137))
        assertEquals(Hover(1), third.drag(50, 58))
        assertEquals(Hover(), third.drag(-30, 80))
        assertEquals(Hover(), third.drag(120, 190))
        assertEquals(44f, pickerLeft(95f, 410f, 310f, 1f), .01f)
        assertEquals(736f, pickerLeft(1175f, 1200f, 455f, 1.5f), .01f)
    }

    @Test
    fun switchingWhileRunningOnlyOverridesTheNextManualStart() {
        val active = Choice("active", "low")
        val next = Choice("next", "high")
        val selected = MessageModels(active, next)
        assertEquals(next, selected.display)
        assertEquals(active, selected.input(live = true))
        assertEquals(next, selected.input(live = false))
        assertEquals(next, selected.overrideFor("start"))
        listOf("steer", "interrupt", "enqueue", "startQueued", "review").forEach {
            assertNull(selected.overrideFor(it))
        }
        val inherited = MessageModels(active, null)
        assertNull(inherited.overrideFor("start"))
        assertEquals(active, inherited.display)
    }

    @Test
    fun modelEffortsFollowTheHostsAdvertisedSet() {
        val m =
            fields(
                "id" to "demo",
                "options" to listOf("high", "bad", "low", "low"),
                "preferred" to "high",
            )
        assertEquals(listOf("low", "high"), m.variants().map { it.effort })
        assertEquals("high", m.preferred().effort)
        assertEquals("", fields("id" to "demo").preferred().effort)
    }

    @Test
    fun localLinksKeepLineNumbersWindowsDrivesAndLiteralPlus() {
        assertEquals("src/a+b.kt", documentPath("./src/a+b.kt#L41-L42"))
        assertEquals("D:/项目/README.md", documentPath("D:\\项目\\README.md"))
        assertEquals("C:/hello world/code.kt", documentPath("file:///C:/hello%20world/code.kt#L7"))
        assertEquals("/mnt/data/结果.pdf", documentPath("sandbox:/mnt/data/结果.pdf"))
        assertEquals(41, documentLine("src/a+b.kt#L41-L42"))
        assertNull(documentLine("file.md#L0"))
        assertNull(documentLine("file.md#L99999"))
        assertNull(documentLine("file.md#L9999999999999999"))
    }

    @Test
    fun documentLinksNeverOpenNetworkPathsOrParentPaths() {
        listOf(
                "file://host/notes.md",
                "https://example.test/a.md",
                "../x.md",
                "p/%2E%2E/x.md",
                "./.git/config.md",
                "//host/a.md",
                "\\\\server\\a.md",
                "a.md?q=z",
                "data:text/plain,.md",
                "bad%ZZ.pdf",
                "a%00.png",
                "%2f%2fserver/photo.png",
                "file://localhost/x.jpg",
                "archive",
                "a/./b.png",
            )
            .forEach { assertNull(it, documentPath(it)) }
        assertEquals("readme.txt", safeName("../tmp\\read\u202eme.txt"))
        assertEquals("Modex", safeName(".."))
    }

    @Test
    fun quotesKeepParagraphsAndSelectedWhitespace() {
        val sentence = "Hello,  Modex\n\n你好 安卓 👋"
        val words = wordRanges(sentence)
        assertTrue(words.isNotEmpty())
        assertEquals(sentence, joinedWords(sentence, words, words.indices.toSet()))
        val data = "red green blue"
        assertEquals("red blue", joinedWords(data, wordRanges(data), setOf(0, 2)))
        assertEquals("> one\n> two\n\n> 三\n\nOK", composeMessage("  OK ", listOf("one\ntwo", "三")))
        assertEquals("Modex", plainText("**Modex**"))
        assertTrue(wordRanges("x".repeat(12001)).isEmpty())
    }

    @Test
    fun patchesKeepEachSidesLineNumbersAcrossHunks() {
        val rows =
            patchLines(
                fields(
                    "kind" to "update",
                    "diff" to
                        "@@ -3,2 +6,2 @@\r\n shared\r\n-before\r\n+after\r\n@@ -8 +20 @@\n+new\n-end\n",
                )
            )
        assertEquals(listOf(null, 6, 4, 7, null, 20, 8), rows.map { it.line })
        assertEquals("after", rows[3].text)
        assertEquals(
            listOf(1, 2),
            patchLines(fields("kind" to "add", "diff" to "+code\ncode\n")).map { it.line },
        )
    }

    @Test
    fun usageDoesNotTreatMissingOrNegativeMeasurementsAsZero() {
        assertNull(UsageSeries(Empty).week)
        fun day(date: String, tokens: Int) = fields("startDate" to date, "tokens" to tokens)
        val usage =
            UsageSeries(
                fields(
                    "dailyUsageBuckets" to
                        listOf(
                            day("2025-03-01", 50),
                            day("2025-03-08", 0),
                            day("2025-03-02", 9),
                            day("2025-02-30", 51),
                            day("2025-03-12", -1),
                            fields("startDate" to "2025-04-01"),
                        )
                ),
                LocalDate.of(2025, 3, 8),
            )
        assertEquals(LocalDate.of(2025, 3, 8), usage.end)
        assertEquals(9L, usage.week)
        assertEquals(3, usage.days.size)
        assertEquals(50L, usage.peak)
        assertEquals(14, usage.chart.size)
    }
}
