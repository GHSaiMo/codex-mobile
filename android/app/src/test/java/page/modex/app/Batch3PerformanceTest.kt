package page.modex.app

import android.content.ComponentCallbacks2
import android.content.SharedPreferences
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import page.modex.app.markdown.MarkdownParser

class Batch3PerformanceTest {
    @get:Rule val temp = TemporaryFolder()

    private class InMemorySharedPreferences : SharedPreferences {
        private val map = LinkedHashMap<String, Any?>()

        override fun getAll(): MutableMap<String, *> = LinkedHashMap(map)

        override fun getString(key: String?, defValue: String?): String? =
            (map[key] as? String) ?: defValue

        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            defValues

        override fun getInt(key: String?, defValue: Int): Int = (map[key] as? Int) ?: defValue

        override fun getLong(key: String?, defValue: Long): Long = (map[key] as? Long) ?: defValue

        override fun getFloat(key: String?, defValue: Float): Float =
            (map[key] as? Float) ?: defValue

        override fun getBoolean(key: String?, defValue: Boolean): Boolean =
            (map[key] as? Boolean) ?: defValue

        override fun contains(key: String?): Boolean = map.containsKey(key)

        override fun edit(): SharedPreferences.Editor =
            object : SharedPreferences.Editor {
                private val pending = LinkedHashMap<String, Any?>()
                private val removals = HashSet<String>()
                private var cleared = false

                override fun putString(key: String?, value: String?) = apply {
                    if (key != null) {
                        removals.remove(key)
                        pending[key] = value
                    }
                }

                override fun putStringSet(key: String?, values: MutableSet<String>?) = this

                override fun putInt(key: String?, value: Int) = apply {
                    if (key != null) pending[key] = value
                }

                override fun putLong(key: String?, value: Long) = apply {
                    if (key != null) pending[key] = value
                }

                override fun putFloat(key: String?, value: Float) = apply {
                    if (key != null) pending[key] = value
                }

                override fun putBoolean(key: String?, value: Boolean) = apply {
                    if (key != null) pending[key] = value
                }

                override fun remove(key: String?) = apply {
                    if (key != null) {
                        pending.remove(key)
                        removals.add(key)
                    }
                }

                override fun clear() = apply {
                    cleared = true
                    pending.clear()
                    removals.clear()
                }

                override fun commit(): Boolean {
                    if (cleared) map.clear()
                    removals.forEach { map.remove(it) }
                    map.putAll(pending)
                    return true
                }

                override fun apply() {
                    commit()
                }
            }

        override fun registerOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener?
        ) = Unit

        override fun unregisterOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener?
        ) = Unit
    }

    @Test
    fun pinnedOkHttpClientsShareDispatcherPreservePerPinIsolationAndEvictCleanly() {
        val pinA = "11".repeat(32)
        val pinB = "22".repeat(32)
        val hostA = Host(listOf("192.168.1.10"), 47357, pinA)
        val hostB = Host(listOf("192.168.1.11"), 47357, pinB)
        try {
            val clientA1 = pinned(hostA)
            val clientA2 = pinned(hostA)
            val clientB = pinned(hostB)

            // Same dispatcher shared process-wide (no leaked ThreadPoolExecutor per Gateway).
            assertSame(sharedOkHttpBase.dispatcher, clientA1.dispatcher)
            assertSame(clientA1.dispatcher, clientB.dispatcher)

            // Same pin reuses cached client & connection pool.
            assertSame(clientA1, clientA2)

            // Distinct pins strictly isolate TLS socket factory, verifier, and connection pool.
            assertNotSame(clientA1, clientB)
            assertNotSame(clientA1.connectionPool, clientB.connectionPool)
            assertNotSame(clientA1.hostnameVerifier, clientB.hostnameVerifier)
            assertNotSame(clientA1.sslSocketFactory, clientB.sslSocketFactory)

            // Invalidating pinA evicts only pinA while leaving pinB intact.
            Gateway.invalidatePin(pinA)
            val clientA3 = pinned(hostA)
            assertNotSame(clientA1, clientA3)
            assertSame(clientB, pinned(hostB))
        } finally {
            Gateway.invalidatePin(pinA)
            Gateway.invalidatePin(pinB)
        }
    }

    @Test
    fun perKeyPreferencesOnlyInvalidatesMutatedKeysAndSkipsNoOpWrites() {
        val prefs = Preferences(InMemorySharedPreferences())
        assertEquals(0, prefs.keyRevision("theme"))
        assertEquals(0, prefs.keyRevision("fontSizeScale"))
        assertEquals(0, prefs.keyRevision("lastProjectId"))

        // Mutating an unrelated preference must NOT invalidate root theme or fontScale observers.
        prefs.lastProjectId = "proj-1"
        assertEquals(1, prefs.keyRevision("lastProjectId"))
        assertEquals(0, prefs.keyRevision("theme"))
        assertEquals(0, prefs.keyRevision("fontSizeScale"))

        // Writing the identical value again is a no-op (0 extra invalidations).
        prefs.lastProjectId = "proj-1"
        assertEquals(1, prefs.keyRevision("lastProjectId"))

        // Host-scoped clearHost only bumps keys for that specific host.
        prefs.set("devA/favorites", "gpt-5")
        prefs.set("devB/favorites", "gpt-5")
        val themeBefore = prefs.keyRevision("theme")
        val devBBefore = prefs.keyRevision("devB/favorites")
        val devABefore = prefs.keyRevision("devA/favorites")

        prefs.clearHost("devA")
        assertEquals(devABefore + 1, prefs.keyRevision("devA/favorites"))
        assertEquals(devBBefore, prefs.keyRevision("devB/favorites"))
        assertEquals(themeBefore, prefs.keyRevision("theme"))
        assertEquals("", prefs.text("devA/favorites"))
        assertEquals("gpt-5", prefs.text("devB/favorites"))
    }

    @Suppress("DEPRECATION")
    @Test
    fun modexCacheOnTrimMemoryHonorsGraduatedLevelsWithoutDuplicateFullWipes() {
        assertEquals(
            ModexCache.TrimAction.NONE,
            ModexCache.classifyTrimMemoryAction(ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE),
        )
        assertEquals(
            ModexCache.TrimAction.NONE,
            ModexCache.classifyTrimMemoryAction(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN),
        )
        assertEquals(
            ModexCache.TrimAction.NONE,
            ModexCache.classifyTrimMemoryAction(ComponentCallbacks2.TRIM_MEMORY_BACKGROUND),
        )
        assertEquals(
            ModexCache.TrimAction.HALF,
            ModexCache.classifyTrimMemoryAction(ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW),
        )
        assertEquals(
            ModexCache.TrimAction.HALF,
            ModexCache.classifyTrimMemoryAction(ComponentCallbacks2.TRIM_MEMORY_MODERATE),
        )
        assertEquals(
            ModexCache.TrimAction.FULL,
            ModexCache.classifyTrimMemoryAction(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL),
        )
        assertEquals(
            ModexCache.TrimAction.FULL,
            ModexCache.classifyTrimMemoryAction(ComponentCallbacks2.TRIM_MEMORY_COMPLETE),
        )

        val cacheDir = temp.newFolder("modex_cache_trim")
        ModexCache.initForTest(cacheDir)
        try {
            val trimCalls = mutableListOf<Int>()
            val fullClearCalls = AtomicInteger(0)
            ModexCache.registerExtraCache(
                id = "test_graduated_hook",
                clearMemory = { fullClearCalls.incrementAndGet() },
                trimMemory = { level -> trimCalls.add(level) },
            )

            for (i in 1..6) {
                ModexCache.saveSession("dev-trim", "thread-$i", fields("id" to "thread-$i"))
            }
            assertEquals(6, ModexCache.memSessionCountForTest())

            // Mild UI_HIDDEN preserves all 6 in-memory sessions and never invokes full clearMemory().
            ModexCache.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN)
            assertEquals(6, ModexCache.memSessionCountForTest())
            assertEquals(0, fullClearCalls.get())
            assertEquals(listOf(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN), trimCalls)

            // RUNNING_LOW trims oldest 50% (6 -> 3) and notifies hook once with RUNNING_LOW.
            ModexCache.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW)
            assertEquals(3, ModexCache.memSessionCountForTest())
            assertEquals(0, fullClearCalls.get())
            assertEquals(
                listOf(
                    ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN,
                    ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW,
                ),
                trimCalls,
            )

            // RUNNING_CRITICAL performs full eviction.
            ModexCache.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL)
            assertEquals(0, ModexCache.memSessionCountForTest())
            assertEquals(
                listOf(
                    ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN,
                    ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW,
                    ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL,
                ),
                trimCalls,
            )
        } finally {
            ModexCache.unregisterExtraCache("test_graduated_hook")
            ModexCache.clearMemoryOnly()
        }
    }

    @Test
    fun relayPoolRaceFirstNonNullReturnsImmediatelyAndCancelsSlowCandidates() = runBlocking {
        val slowCancelled = AtomicBoolean(false)
        val startedMs = System.nanoTime() / 1_000_000L
        val winner =
            RelayPoolResolver.raceFirstNonNull(
                listOf(
                    suspend {
                        try {
                            delay(5_000L)
                            "https://r-slow.hk1.modex.page"
                        } catch (ce: CancellationException) {
                            slowCancelled.set(true)
                            throw ce
                        }
                    },
                    suspend {
                        delay(20L)
                        "https://r-fast.sg1.modex.page"
                    },
                    suspend {
                        delay(5L)
                        null
                    },
                )
            )
        val elapsedMs = (System.nanoTime() / 1_000_000L) - startedMs
        assertEquals("https://r-fast.sg1.modex.page", winner)
        assertTrue("Expected immediate winner return (< 1000ms), got ${elapsedMs}ms", elapsedMs < 1_000L)
        assertTrue("Slow candidate should be cancelled after fast winner", slowCancelled.get())

        val none = RelayPoolResolver.raceFirstNonNull(listOf(suspend { null }, suspend { null }))
        assertNull(none)
    }

    @Suppress("DEPRECATION")
    @Test
    fun dateTimeFormatterAndMarkdownLruCacheAvoidRedundantWork() {
        assertSame(cachedDateTimeFormatter("HH:mm"), cachedDateTimeFormatter("HH:mm"))
        assertNotSame(cachedDateTimeFormatter("HH:mm"), cachedDateTimeFormatter("MM-dd"))

        MarkdownParser.clearParsedCache()
        val md = "# Heading\n\nParagraph with **bold** and `inline code`."
        assertNull(MarkdownParser.peekParsedCache(md))

        // Streaming parse does not populate the non-streaming LRU cache.
        MarkdownParser.parse(md, MarkdownParser.Stream())
        assertNull(MarkdownParser.peekParsedCache(md))

        // Non-streaming parse populates LRU and subsequent peek/parse hit synchronously.
        val first = MarkdownParser.parse(md)
        val peeked = MarkdownParser.peekParsedCache(md)
        assertNotNull(peeked)
        assertSame(first, peeked)
        assertSame(first, MarkdownParser.parse(md))

        // Oversized markdown documents bypass the cache to protect RAM.
        val oversized = "a".repeat(MarkdownParser.MAX_PARSED_CACHE_TEXT_LEN + 10)
        MarkdownParser.parse(oversized)
        assertNull(MarkdownParser.peekParsedCache(oversized))

        // Graduated trim on MarkdownParser LRU cache.
        MarkdownParser.clearParsedCache()
        for (i in 1..6) {
            MarkdownParser.parse("Cached paragraph #$i")
        }
        assertEquals(6, MarkdownParser.parsedCacheSizeForTest())
        MarkdownParser.trimParsedCache(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN)
        assertEquals(6, MarkdownParser.parsedCacheSizeForTest())
        MarkdownParser.trimParsedCache(ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW)
        assertEquals(3, MarkdownParser.parsedCacheSizeForTest())
        MarkdownParser.trimParsedCache(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL)
        assertEquals(0, MarkdownParser.parsedCacheSizeForTest())
    }

    @Test
    fun streamingDeltaCoalescerMergesRapidTokensLosslesslyBeforeTurnCompletion() {
        val baseTurn =
            fields(
                "id" to "turn-1",
                "status" to "inProgress",
                "startedAt" to 1000L,
                "items" to
                    listOf(
                        fields("id" to "u1", "role" to "user", "text" to "hi"),
                    ),
            )
        val initialSnapshot =
            fields(
                "kind" to "snapshot",
                "canReadWorkspace" to true,
                "canCompact" to true,
                "history" to fields("turns" to listOf(baseTurn), "cursor" to ""),
                "reviews" to emptyList<Any>(),
                "settings" to fields("model" to "gpt-5"),
            )

        val rawDeltas = mutableListOf<Obj>()
        for (i in 0 until 50) {
            rawDeltas +=
                fields(
                    "kind" to "delta",
                    "turnId" to "turn-1",
                    "item" to fields("id" to "a1", "role" to "assistant", "text" to "tok$i "),
                )
        }
        rawDeltas +=
            fields(
                "kind" to "delta",
                "turnId" to "turn-1",
                "item" to
                    fields(
                        "id" to "act1",
                        "role" to "activity",
                        "toolKind" to "cmd",
                        "status" to "running",
                        "toolOutput" to "line1\n",
                    ),
            )
        rawDeltas +=
            fields(
                "kind" to "delta",
                "turnId" to "turn-1",
                "item" to
                    fields(
                        "id" to "act1",
                        "role" to "activity",
                        "status" to "completed",
                        "toolExitCode" to 0L,
                        "toolOutput" to "line2\n",
                    ),
            )
        rawDeltas +=
            fields(
                "kind" to "delta",
                "turnId" to "turn-1",
                "item" to fields("id" to "a1", "role" to "assistant", "text" to "FINAL"),
            )

        val turnComplete =
            fields(
                "kind" to "turn",
                "turn" to
                    fields(
                        "id" to "turn-1",
                        "status" to "completed",
                        "startedAt" to 1000L,
                        "items" to emptyList<Any>(),
                    ),
            )

        // Reference: uncoalesced application.
        var uncoalesced = Timeline().receive(initialSnapshot)
        for (d in rawDeltas) uncoalesced = uncoalesced.receive(d)
        uncoalesced = uncoalesced.receive(turnComplete)

        // Coalesced application: 53 raw deltas merge into 2 events, flushed right before turnComplete.
        val coalescer = StreamingDeltaCoalescer()
        assertFalse(coalescer.hasPending)
        for (d in rawDeltas) coalescer.enqueue(d)
        assertTrue(coalescer.hasPending)
        val drained = coalescer.drain()
        assertFalse(coalescer.hasPending)
        assertEquals(2, drained.size)

        var coalesced = Timeline().receive(initialSnapshot)
        for (d in drained) coalesced = coalesced.receive(d)
        coalesced = coalesced.receive(turnComplete)

        val expectedAssistant = uncoalesced.turns.single().items.first { it.id == "a1" }.str("text")
        val actualAssistant = coalesced.turns.single().items.first { it.id == "a1" }.str("text")
        assertEquals(expectedAssistant, actualAssistant)
        assertTrue(actualAssistant.endsWith("tok49 FINAL"))

        val expectedAct = uncoalesced.turns.single().items.first { it.id == "act1" }
        val actualAct = coalesced.turns.single().items.first { it.id == "act1" }
        assertEquals("line1\nline2\n", actualAct.str("toolOutput"))
        assertEquals(expectedAct.str("toolOutput"), actualAct.str("toolOutput"))
        assertEquals("completed", actualAct.str("status"))
        assertEquals(0L, actualAct.int("toolExitCode"))
        assertFalse(coalesced.live)
    }
}
