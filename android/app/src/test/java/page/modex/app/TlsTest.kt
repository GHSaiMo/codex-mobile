package page.modex.app

import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.security.KeyStore
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlin.concurrent.thread
import okhttp3.Dns
import okhttp3.Request
import okhttp3.TlsVersion
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Real TLS on loopback. No device, gateway, internet, or long-lived test key required. */
class TlsTest {
    @get:Rule val tmp = TemporaryFolder()

    @Test
    fun pinsSelfSignedLeafStillChecksAddressAndNeverFollowsRedirects() {
        val file = File(tmp.root, "test.p12")
        val password = UUID.randomUUID().toString()
        val keytool = if (File.separatorChar == '\\') "keytool.exe" else "keytool"
        val process =
            ProcessBuilder(
                    File(System.getProperty("java.home"), "bin/$keytool").absolutePath,
                    "-genkeypair",
                    "-alias",
                    "test",
                    "-keyalg",
                    "EC",
                    "-groupname",
                    "secp256r1",
                    "-keystore",
                    file.absolutePath,
                    "-storetype",
                    "PKCS12",
                    "-storepass",
                    password,
                    "-validity",
                    "1",
                    "-dname",
                    "CN=local",
                    "-ext",
                    "SAN=ip:127.0.0.1",
                    "-noprompt",
                )
                .redirectErrorStream(true)
                .start()
        val output = process.inputStream.bufferedReader().use { it.readText() }
        assertEquals(output, 0, process.waitFor())
        val keys = KeyStore.getInstance("PKCS12")
        file.inputStream().use { keys.load(it, password.toCharArray()) }
        val pin =
            MessageDigest.getInstance("SHA-256")
                .digest(keys.getCertificate("test").encoded)
                .joinToString("") { "%02x".format(it) }
        val manager = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        manager.init(keys, password.toCharArray())
        val tls = SSLContext.getInstance("TLS").apply { init(manager.keyManagers, null, null) }
        val loopback = InetAddress.getByName("127.0.0.1")
        val requests = AtomicInteger()
        val server = tls.serverSocketFactory.createServerSocket(0, 3, loopback)
        val handler =
            thread(isDaemon = true) {
                while (!server.isClosed) {
                    try {
                        server.accept().use { peer ->
                            peer.soTimeout = 3000
                            val input = peer.getInputStream().bufferedReader()
                            if (input.readLine() == null) return@use
                            while (!input.readLine().isNullOrEmpty()) {
                                /* headers */
                            }
                            requests.incrementAndGet()
                            val headers =
                                "HTTP/1.1 302 Found\r\nLocation: /unexpected\r\n" +
                                    "Content-Length: 0\r\nConnection: close\r\n\r\n"
                            peer.getOutputStream().write(headers.toByteArray())
                        }
                    } catch (_: IOException) {
                        /* client rejected the leaf or server closed */
                    }
                }
            }
        try {
            val port = server.localPort
            val host = Host(listOf("10.0.0.1"), port, pin)
            fun url(address: String) = Request.Builder().url("https://$address:$port/").build()
            val client = pinned(host)
            assertFalse(client.retryOnConnectionFailure)
            assertTrue(Once(byteArrayOf()).isOneShot())
            client.newCall(url("127.0.0.1")).execute().use {
                assertEquals(TlsVersion.TLS_1_3, it.handshake?.tlsVersion)
                assertEquals(302, it.code)
            }
            val other = pinned(host.copy(pin = "0".repeat(64)))
            assertThrows(SSLException::class.java) {
                other.newCall(url("127.0.0.1")).execute().close()
            }
            val wrongAddress =
                client
                    .newBuilder()
                    .dns(
                        object : Dns {
                            override fun lookup(hostname: String) = listOf(loopback)
                        }
                    )
                    .build()
            assertThrows(SSLPeerUnverifiedException::class.java) {
                wrongAddress.newCall(url("wrong.test")).execute().close()
            }
            assertEquals(1, requests.get())
            client.connectionPool.evictAll()
        } finally {
            server.close()
            handler.join(3500)
        }
    }
}
