package ir.dental.mobile.link

import ir.dental.mobile.async.async
import ir.dental.mobile.async.inBackground
import ir.dental.mobile.bridge.OtherVersion
import ir.dental.mobile.bridge.RefusalReason
import ir.dental.mobile.bridge.Refused
import ir.dental.mobile.support.*
import java.net.Socket
import kotlin.concurrent.thread
import org.junit.Assert.*
import org.junit.Test

fun Cleanup.start(certificate: TestCertificate? = TestCertificate()) = TestComputer(certificate).also { after { it.stop() } }

/** One that says [bytes] to every phone. */
fun Cleanup.saying(bytes: ByteArray): Address {
    val server = loopbackServer()
    after { server.close() }
    thread(isDaemon = true) {
        val sockets = ArrayList<Socket>()
        try {
            while (true) sockets += server.accept().also { it.getOutputStream().write(bytes) }
        } catch (_: Exception) {
            sockets.forEach(Socket::close)
        }
    }
    return server.at
}

class ComputersTest {
    private suspend fun refusal(computers: Computers, some: List<TestComputer>, username: String = "user10"): Refused =
        assertFails<RefusedLogin> { computers.login(some.map { it.at }, username, "secret") }.refused

    private fun assertNobody(found: Found) =
        assertEquals(Triple(0, false, null), Triple(found.computers.size, found.noAccount, found.otherVersion))

    @Test
    fun `only addresses of the local network are opened`() {
        val computers = Computers(KnownComputers(MemoryKeys()))
        val found = computers.usable(
            listOf(
                // Usable, one twice.
                "192.168.1.5:47616", "192.168.1.5:47616", "10.0.2.2:47616", "172.16.0.9:1", "169.254.3.4:50",
                "8.8.8.8:443", "127.0.0.1:47616", "0.0.0.0:47616", "172.32.0.1:47616", "224.0.0.251:5353",
                "255.255.255.255:9", "192.168.1.6:0", "192.168.1.7", "computer.local:47616", "[fe80::1]:47616",
                "[::ffff:8.8.8.8]:443", "", "192.168.1.8:65536", "192.168.1.8:-1", "192.168.1.8: 1", "192.168.1:80",
                "192.168.1.8:1:2", "192.168.1.8:٣", "192.168.1.300:1", "192.168.1.+8:1",
            ),
        )
        assertEquals(
            listOf("192.168.1.5:47616", "10.0.2.2:47616", "172.16.0.9:1", "169.254.3.4:50"),
            found.map { "${it.host}:${it.port}" },
        )
        assertEquals(32, computers.usable(List(59) { "10.0.0.${it + 1}:1" }).size)
    }

    /** AC-7, AC-62: a computer counts only with a certificate of the server, unexpired, and its key. */
    @Test
    fun `a computer that cannot prove itself is not found`() = test {
        val computers = testComputers()
        val bad = listOf(
            start(TestCertificate(signer = 9)),
            start(TestCertificate(expires = 1000)),
            start().apply { otherSecret = 6 },
        )
        for (computer in bad) {
            assertNobody(computers.askAll(listOf(computer.at)))
            assertSame(ReachedNobody, computers.reach(listOf(computer.at), "x"))
            assertEquals(RefusalReason.NO_COMPUTER, refusal(computers, listOf(computer)).reason)
        }
        // The one with the copied certificate saw three links, and not a word of the phone on them.
        repeat(3) { assertTrue(bad[2].next().isLeft()) }
    }

    @Test
    fun `nonsense from the network is refused in time`() = test {
        val started = ticks()
        val magic = "DMOB".toByteArray()
        val version = BRIDGE_VERSION.toByte()
        val length = byteArrayOf(0, 0, 0, 6)
        assertNobody(
            testComputers().askAll(
                listOf(
                    saying("HTTP/1.1 200 OK\r\n\r\n".toByteArray()),
                    saying(length + magic + version + 0),
                    saying(length + magic + version + 9),
                    // Silent, so it takes the whole time of a handshake.
                    saying(byteArrayOf(0, 0)),
                    saying(byteArrayOf(-1, -1, -1, -1)),
                    saying(byteArrayOf(0, 0, 0, 0)),
                ),
            ),
        )
        assertTrue(ticks() - started < 8000)
    }

    @Test
    fun `a frame is read whole, however it arrives, and never a large one`() = test {
        val server = loopbackServer()
        after { server.close() }
        val phone = Socket(server.inetAddress, server.localPort)
        val frames = Frames(server.accept())
        after { frames.close() }
        val output = phone.getOutputStream()
        fun soon(time: Long = 1000) = ticks() + time
        output.write(byteArrayOf(0, 0))
        val read = async { inBackground { frames.read(10, soon(2000)) } }
        inBackground { Thread.sleep(100) }
        output.write(byteArrayOf(0, 3, 7, 8))
        inBackground { Thread.sleep(100) }
        output.write(byteArrayOf(9, 0, 0, 0, 0, 0, 0, 0, 11))
        assertArrayEquals(byteArrayOf(7, 8, 9), read.await())
        assertEquals(0, frames.read(10, soon()).size)
        assertFails<LinkRefused> { frames.read(10, soon()) }
        output.write(byteArrayOf(-1, 0, 0, 0))
        assertFails<LinkRefused>("a negative length") { frames.read(10, soon()) }
        // RC-6: one byte at a time does not hold it.
        output.write(byteArrayOf(0, 0, 0, 100))
        val slow = ticks()
        thread(isDaemon = true) { runCatching { repeat(30) { output.write(1); Thread.sleep(100) } } }
        assertFails<LinkBroken> { frames.read(100, soon(400)) }
        assertTrue(ticks() - slow < 2000)
        phone.close()
        assertFails<LinkBroken> { while (true) frames.read(1 shl 30, soon()) }
    }

    @Test
    fun `a sender faster than its reader is held back, and nothing is lost`() = test {
        val computer = start()
        val link = testComputers().askAll(listOf(computer.at)).computers.single().link
        val desk = computer.next()
        val count = 40
        for (number in 0 until count) desk.sendPiece(number.toLong(), all(number, PIECE_BYTES))
        assertTrue(link.wait(5000))
        inBackground { Thread.sleep(300) }
        for (number in 0 until count) {
            val piece = link.receiveAny(5000) as IncomingPiece
            assertEquals(number.toLong(), piece.file)
            assertArrayEquals(all(number, PIECE_BYTES), piece.bytes)
        }
        link.destroy()
    }

    @Test
    fun `which side is older`() = test {
        val computers = testComputers()
        val older = start().apply { version = BRIDGE_VERSION - 1 }
        val newer = start().apply { version = BRIDGE_VERSION + 1 }
        suspend fun of(vararg some: TestComputer) = computers.askAll(some.map { it.at }).otherVersion
        assertEquals(OtherVersion.COMPUTER_OLDER, of(older))
        assertEquals(OtherVersion.PHONE_OLDER, of(newer))
        assertEquals(OtherVersion.UNCLEAR, of(older, newer))
    }

    /** MC-3: it does not wait for the others, and the first address says whether the session's computer is another one now. */
    @Test
    fun `a computer is found again by its key`() = test {
        val computers = testComputers()
        val wanted = start(TestCertificate(secret = 8))
        val other = start()
        val closed = start(null)
        val found = computers.askAll(listOf(wanted.at))
        val fingerprint = found.computers.single().certificate.fingerprint
        found.close()
        val silent = saying(byteArrayOf(0, 0))
        val started = ticks()
        val reached = computers.reach(listOf(silent, other.at, wanted.at), fingerprint) as ReachedOpen
        assertEquals(wanted.at, reached.computer.address)
        assertTrue(ticks() - started < 4000)
        reached.computer.link.destroy()
        assertTrue(other.next().isLeft())
        assertSame(ReachedOther, computers.reach(listOf(other.at), fingerprint))
        assertSame(ReachedOther, computers.reach(listOf(closed.at), fingerprint))
        assertSame(ReachedNobody, computers.reach(emptyList(), fingerprint))
    }

    /** AC-7, AC-63, MC-5. */
    @Test
    fun `the password is not sent without the right computer`() = test {
        val computers = testComputers()
        val other = start(TestCertificate(username = "user11"))
        val unsigned = start(TestCertificate(username = ""))
        val closed = start(null)
        val old = start().apply { version = 1 }
        assertEquals(RefusalReason.NO_COMPUTER, refusal(computers, emptyList()).reason)
        assertEquals(RefusalReason.NO_ACCOUNT, refusal(computers, listOf(closed)).reason)
        assertEquals(RefusalReason.NOT_OPEN, refusal(computers, listOf(other, closed)).reason)
        assertEquals(RefusalReason.NO_SIGNED_USERNAME, refusal(computers, listOf(other, unsigned)).reason)
        val versions = refusal(computers, listOf(old, closed))
        assertEquals(RefusalReason.OTHER_VERSION to OtherVersion.COMPUTER_OLDER, versions.reason to versions.otherVersion)
        assertEquals(OtherVersion.COMPUTER_OLDER, refusal(computers, listOf(old, other)).otherVersion)
        repeat(3) { assertTrue("it was only asked who it is", other.next().isLeft()) }
        assertTrue(unsigned.next().isLeft())
    }

    /** FR-5: with two, the one that logged in last; the others are closed before. */
    @Test
    fun `the password goes to the last login, with the signed username`() = test {
        val first = start(TestCertificate(username = "User10", issued = 500))
        val last = start(TestCertificate(username = "User10", issued = 900, secret = 8))
        val login = async { testComputers().login(listOf(last.at, first.at), " uSER10 ", "secret") }
        val desk = last.next()
        assertJson(
            Json(
                "type" to "login",
                "username" to "User10",
                "password" to "secret",
                "device" to "Test Phone",
                "phone" to testPhone,
                "key" to null,
            ),
            desk.receive(),
        )
        assertTrue(first.next().isLeft())
        desk.send(Json("type" to "connected"))
        val loggedIn = login.await()
        assertEquals(last.at, loggedIn.computer.address)
        loggedIn.computer.link.destroy()
    }

    /** Anyone can sign as a demo: it never gets the password of a real account called "demo". */
    @Test
    fun `the password of the demo is the only one a computer in demo mode gets`() = test {
        val computers = testComputers()
        val demo = start(TestCertificate(demo = true, username = "demo"))
        assertEquals(RefusalReason.NOT_OPEN, refusal(computers, listOf(demo), "demo").reason)
        assertTrue(demo.next().isLeft())
        val login = async { computers.login(listOf(demo.at), "demo", "demo") }
        val desk = demo.next()
        assertEquals("demo", desk.receive()["password"])
        desk.send(Json("type" to "connected"))
        login.await().computer.link.destroy()
    }

    @Test
    fun `the password is refused with a reason`() = test {
        val computers = testComputers()
        val computer = start()
        for ((answer, reason, minutes) in listOf(
            Triple(Json("key" to "mobile.errors.wrongPassword"), RefusalReason.WRONG_PASSWORD, 0),
            Triple(Json("key" to "mobile.errors.notOpen", "params" to Json()), RefusalReason.NOT_OPEN, 0),
            Triple(Json("key" to "mobile.errors.roleNotAllowed"), RefusalReason.ROLE_NOT_ALLOWED, 0),
            Triple(Json("key" to "mobile.errors.tooManyAttempts", "params" to Json("minutes" to 7)), RefusalReason.LOCKED, 7),
            Triple(Json("key" to "mobile.errors.tooManyAttempts"), RefusalReason.LOCKED, 1),
            Triple(Json("key" to "mobile.errors.other"), RefusalReason.FAILED, 0),
        )) {
            val refused = async { refusal(computers, listOf(computer)) }
            val desk = computer.next()
            desk.receive()
            desk.send(Json("type" to "refused", "message" to answer))
            assertEquals(reason to minutes, refused.await().let { it.reason to it.lockMinutes })
            assertTrue(desk.isLeft())
        }
        val broken = async { refusal(computers, listOf(computer)) }
        val desk = computer.next()
        desk.receive()
        desk.dropLink()
        assertEquals(RefusalReason.FAILED, broken.await().reason)
    }
}
