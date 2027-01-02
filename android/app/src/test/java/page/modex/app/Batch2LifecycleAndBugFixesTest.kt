package page.modex.app

import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class Batch2LifecycleAndBugFixesTest {
    @get:Rule val temp = TemporaryFolder()

    @Test
    fun midStreamErrorClassificationDistinguishesTlsFromNetworkDrop() {
        assertEquals(Fault.CERTIFICATE, classifyMidStreamError(SSLHandshakeException("pin mismatch")))
        assertEquals(Fault.CERTIFICATE, classifyMidStreamError(SSLException("tls alert")))
        assertEquals(Fault.OFFLINE, classifyMidStreamError(IOException("connection reset by peer")))
    }

    @Test
    fun realtimeVoiceSampleRateClampingAndResamplerPreventOom() {
        assertEquals(24000, ModexRealtimeVoiceManager.normalizeSampleRate(null))
        assertEquals(24000, ModexRealtimeVoiceManager.normalizeSampleRate(0))
        assertEquals(24000, ModexRealtimeVoiceManager.normalizeSampleRate(-16000))
        assertEquals(
            ModexRealtimeVoiceManager.MIN_SAMPLE_RATE,
            ModexRealtimeVoiceManager.normalizeSampleRate(1),
        )
        assertEquals(
            ModexRealtimeVoiceManager.MIN_SAMPLE_RATE,
            ModexRealtimeVoiceManager.normalizeSampleRate(4000),
        )
        assertEquals(16000, ModexRealtimeVoiceManager.normalizeSampleRate(16000))
        assertEquals(
            ModexRealtimeVoiceManager.MAX_SAMPLE_RATE,
            ModexRealtimeVoiceManager.normalizeSampleRate(500_000),
        )

        // Malicious tiny sample rate (1 Hz) is clamped to 8000 Hz instead of allocating 240 MB.
        val tinyRateInput = ByteArray(1024)
        val resampledTiny = ModexRealtimeVoiceManager.resamplePcm16Mono(tinyRateInput, 1, 24000)
        assertEquals(1024 * 3, resampledTiny.size)

        // Huge input is hard-capped at MAX_RESAMPLED_BYTES.
        val hugeInput = ByteArray(ModexRealtimeVoiceManager.MAX_RESAMPLED_BYTES)
        val resampledHuge = ModexRealtimeVoiceManager.resamplePcm16Mono(hugeInput, 8000, 24000)
        assertEquals(ModexRealtimeVoiceManager.MAX_RESAMPLED_BYTES, resampledHuge.size)

        // Same rate short-circuits without reallocating.
        val passthrough = byteArrayOf(0x01, 0x02, 0x03, 0x04)
        assertArrayEquals(
            passthrough,
            ModexRealtimeVoiceManager.resamplePcm16Mono(passthrough, 24000, 24000),
        )

        // 16kHz -> 24kHz produces 1.5x sample count cleanly.
        val pcm16k = ByteArray(320) // 160 samples
        val pcm24k = ModexRealtimeVoiceManager.resamplePcm16Mono(pcm16k, 16000, 24000)
        assertEquals(480, pcm24k.size)
    }

    @Test
    fun e2eeClearPersistHandlerOnlyClearsMatchingOwner() {
        val h1Calls = AtomicInteger(0)
        val h2Calls = AtomicInteger(0)
        val h1: (String, ModexE2EE.RuntimeRelayState) -> Unit = { _, _ -> h1Calls.incrementAndGet() }
        val h2: (String, ModexE2EE.RuntimeRelayState) -> Unit = { _, _ -> h2Calls.incrementAndGet() }
        val state =
            ModexE2EE.RuntimeRelayState(
                pin = "ab".repeat(32),
                relayUrl = "https://r-a1b2c3d4.hk1.modex.page",
                e2eePub = null,
                gatewayId = null,
                e2eeKey = null,
            )
        try {
            ModexE2EE.setPersistHandler(h1)
            ModexE2EE.setPersistHandler(h2)
            // Clearing stale owner h1 must NOT detach active owner h2.
            ModexE2EE.clearPersistHandlerIfMatches(h1)
            ModexE2EE.updateState("dev-persist-test", state)
            assertEquals(0, h1Calls.get())
            assertEquals(1, h2Calls.get())

            // Clearing active owner h2 detaches it cleanly.
            ModexE2EE.clearPersistHandlerIfMatches(h2)
            ModexE2EE.updateState("dev-persist-test", state)
            assertEquals(1, h2Calls.get())
        } finally {
            ModexE2EE.clearPersistHandlerIfMatches(h2)
            ModexE2EE.forgetDevice("dev-persist-test")
        }
    }

    @Test
    fun commitLockedHostChangeDoesNotRaceWithConcurrentPersistRelayState() = runBlocking {
        val lock = Mutex()
        val fpA = "aa".repeat(32)
        val fpB = "bb".repeat(32)
        val tok = "t".repeat(43)
        val devA = Device("dev-a", Host(listOf("192.168.1.10"), 47357, fpA), tok, "Mac A")
        val devB = Device("dev-b", Host(listOf("192.168.1.20"), 47357, fpB), tok, "Mac B")

        var inMemoryHosts = Hosts(listOf(devA, devB), active = "dev-a")
        var vaultedEncoded = inMemoryHosts.encode()

        val prepareEntered = CompletableDeferred<Unit>()
        val relayUpdated = CompletableDeferred<Unit>()

        // Simulate slow network revoke() in prepare() while persistRelayState updates devB concurrently.
        val removeJob = async {
            commitLockedHostChange(
                lock = lock,
                readCurrent = { inMemoryHosts },
                writeCurrent = { inMemoryHosts = it },
                replaceInVault = { before, after ->
                    // Exact same CAS invariant enforced by Vault.replace():
                    if (vaultedEncoded != before.encode()) fail(Fault.STORE)
                    vaultedEncoded = after.encode()
                },
                prepare = {
                    prepareEntered.complete(Unit)
                    relayUpdated.await()
                    "revoked-remote"
                },
                commit = { latest, _ -> latest.remove("dev-a") },
            )
        }

        prepareEntered.await()
        // Concurrent persistRelayState runs while prepare() is in flight (lock is NOT held by prepare!).
        lock.withLock {
            val before = inMemoryHosts
            val updatedB =
                devB.copyWithAddresses(listOf("10.0.0.55"))
            val after = before.copy(devices = before.devices.map { if (it.id == "dev-b") updatedB else it })
            if (vaultedEncoded != before.encode()) fail(Fault.STORE)
            vaultedEncoded = after.encode()
            inMemoryHosts = after
        }
        relayUpdated.complete(Unit)

        val (prepared, activeChanged) = removeJob.await()
        assertEquals("revoked-remote", prepared)
        assertTrue(activeChanged)
        assertEquals(listOf("dev-b"), inMemoryHosts.devices.map { it.id })
        assertEquals(listOf("10.0.0.55"), inMemoryHosts.current?.host?.addresses)
        assertEquals("dev-b", inMemoryHosts.active)
    }

    private fun Device.copyWithAddresses(addrs: List<String>): Device =
        Device(id, host.copy(addresses = addrs), token, name, alias, e2eeKey)

    @Test
    fun attachmentPreviewTextGuardAndShareInboxMissingFilesDoNotCrash() {
        assertEquals("hello modex", AttachmentRules.decodePreviewTextIfSafe("hello modex".encodeToByteArray()))
        assertNull(AttachmentRules.decodePreviewTextIfSafe(byteArrayOf(0x41, 0x00, 0x42)))
        assertNull(AttachmentRules.decodePreviewTextIfSafe(ByteArray(512 * 1024 + 1) { 'x'.code.toByte() }))

        val existingFile = temp.newFile("valid.txt").apply { writeText("ok") }
        val vanishedFile = File(temp.root, "deleted-by-os.txt")
        val rejectedFile = temp.newFile("too-big.bin").apply { writeText("x") }

        val files =
            listOf(
                SharedFile(
                    id = "1",
                    name = "valid.txt",
                    size = 2,
                    path = existingFile.absolutePath,
                    isImage = false,
                ),
                SharedFile(
                    id = "2",
                    name = "deleted-by-os.txt",
                    size = 10,
                    path = vanishedFile.absolutePath,
                    isImage = false,
                ),
                SharedFile(
                    id = "3",
                    name = "too-big.bin",
                    size = 1,
                    path = rejectedFile.absolutePath,
                    isImage = false,
                    rejectReason = "too big",
                ),
            )
        val deliverable = ShareInbox.resolveDeliverableFiles(files)
        assertEquals(listOf(existingFile), deliverable)
    }

    @Test
    fun updateCheckCallbackQueuePreservesPendingCallbacksOnForceRestart() {
        val queue = AppUpdateInstaller.CheckCallbackQueue<String>()
        val received1 = mutableListOf<String>()
        val received2 = mutableListOf<String>()
        val received3 = mutableListOf<String>()

        // First caller starts gen 1; second joins gen 1.
        val gen1 = queue.enqueue(forceRestart = false) { received1.add(it) }
        assertNotNull(gen1)
        assertNull(queue.enqueue(forceRestart = false) { received2.add(it) })
        assertTrue(queue.isInFlight())

        // Third caller forces restart -> starts gen 2 while preserving cb1 & cb2.
        val gen2 = queue.enqueue(forceRestart = true) { received3.add(it) }
        assertNotNull(gen2)
        assertTrue(gen2!! > gen1!!)
        assertFalse(queue.isCurrent(gen1))
        assertTrue(queue.isCurrent(gen2))

        // Stale gen 1 completion must NOT fire or drop pending callbacks.
        assertEquals(emptyList<Any>(), queue.complete(gen1))
        assertTrue(queue.isInFlight())

        // Active gen 2 completion delivers result to ALL three callers.
        val callbacks = queue.complete(gen2)
        assertEquals(3, callbacks.size)
        callbacks.forEach { it("up-to-date") }
        assertEquals(listOf("up-to-date"), received1)
        assertEquals(listOf("up-to-date"), received2)
        assertEquals(listOf("up-to-date"), received3)
        assertFalse(queue.isInFlight())
    }
}
