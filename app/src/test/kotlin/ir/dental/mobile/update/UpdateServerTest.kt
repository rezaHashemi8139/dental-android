package ir.dental.mobile.update

import com.sun.net.httpserver.HttpServer
import ir.dental.mobile.link.Json
import ir.dental.mobile.support.someBytes
import java.io.ByteArrayOutputStream
import java.net.InetSocketAddress
import java.security.MessageDigest
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

private const val CHECK = "/updates/phone/android/1.0.0"
private const val FILE = "/updates/files/app.apk"

class UpdateServerTest {
    private val app = someBytes(100_000)
    private val sha256 = MessageDigest.getInstance("SHA-256").digest(app).joinToString("") { "%02x".format(it) }
    private val answers = HashMap<String, Pair<Int, ByteArray>>()
    private var agent = ""
    private val http = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { exchange ->
            agent = exchange.requestHeaders.getFirst("User-Agent")
            val (status, body) = answers[exchange.requestURI.path] ?: (404 to ByteArray(0))
            exchange.sendResponseHeaders(status, if (body.isEmpty()) -1 else body.size.toLong())
            exchange.responseBody.use { it.write(body) }
        }
        start()
    }
    private val base = "http://127.0.0.1:${http.address.port}"
    private val server = UpdateServer(base + CHECK)

    @After
    fun stop() = http.stop(0)

    private fun offer(vararg other: Pair<String, Any?>) {
        val json = linkedMapOf<String, Any?>("version" to "1.1.0", "required" to true, "url" to base + FILE, "sha256" to sha256)
        json.putAll(other)
        answers[CHECK] = 200 to Json(json).encode()
        answers[FILE] = 200 to app
    }

    private fun download(): ByteArray {
        val target = ByteArrayOutputStream()
        val shares = ArrayList<Double>()
        server.download(server.newest()!!, { assertEquals(app.size.toLong(), it); target }, shares::add)
        assertEquals(1.0, shares.last(), 0.0)
        return target.toByteArray()
    }

    @Test
    fun `it reads what the server offers and downloads it`() {
        offer("notes" to "Fixes", "pub_date" to "2026-12-31T10:00:00Z")
        val version = server.newest()!!
        assertEquals("1.1.0", version.name)
        assertTrue(version.required)
        assertEquals("Fixes", version.notes)
        assertArrayEquals(app, download())
        assertEquals("dental-android", agent)
    }

    @Test
    fun `there is nothing newer`() {
        answers[CHECK] = 204 to ByteArray(0)
        assertNull(server.newest())
    }

    @Test
    fun `an answer of another shape or host is refused`() {
        for (bad in listOf(
            "url" to "http://127.0.0.2:${http.address.port}$FILE", "url" to "file:///app.apk", "url" to null,
            "sha256" to "", "sha256" to "../x", "required" to "true", "version" to 2L,
        )) {
            offer(bad)
            assertTrue("$bad", runCatching { server.newest() }.isFailure)
        }
        answers[CHECK] = 500 to "error".toByteArray()
        assertTrue(runCatching { server.newest() }.isFailure)
        answers[CHECK] = 200 to ByteArray(100_000) { ' '.code.toByte() }
        assertTrue(runCatching { server.newest() }.isFailure)
    }

    @Test
    fun `another file than the described one is refused`() {
        offer("sha256" to "0".repeat(64))
        assertTrue(runCatching { download() }.isFailure)
        offer()
        answers[FILE] = 404 to ByteArray(0)
        assertTrue(runCatching { download() }.isFailure)
    }
}
