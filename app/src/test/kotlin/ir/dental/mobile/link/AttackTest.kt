package ir.dental.mobile.link

import ir.dental.mobile.async.async
import ir.dental.mobile.bridge.RefusalReason
import ir.dental.mobile.support.*
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread
import org.junit.Assert.*
import org.junit.Test

/** Which way a frame went. */
private enum class Way { TO_COMPUTER, TO_PHONE }

/**
 * Somebody on the clinic's network between the phone and [target]. [change] sees each frame with its number, counted from 0
 * in each direction, and says what goes on in its place.
 */
private class Attacker(private val target: Address, private val change: (Way, Int, ByteArray) -> List<ByteArray>) {
    private val server = loopbackServer()
    private val sockets = CopyOnWriteArrayList<Socket>()

    /** All that it saw. */
    val seen = CopyOnWriteArrayList<Pair<Way, ByteArray>>()

    val at get() = server.at

    init {
        thread(isDaemon = true) {
            try {
                while (true) {
                    val phone = server.accept()
                    val computer = Socket(target.host, target.port)
                    sockets += listOf(phone, computer)
                    pass(Way.TO_COMPUTER, phone, computer)
                    pass(Way.TO_PHONE, computer, phone)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun pass(way: Way, from: Socket, to: Socket) = thread(isDaemon = true) {
        val input = Frames(from)
        val output = Frames(to)
        try {
            var number = 0
            while (true) {
                val frame = input.bytes(input.length(MAX_FRAME, null), null)
                seen += way to frame
                change(way, number++, frame).forEach(output::write)
            }
        } catch (_: Exception) {
            input.close()
            output.close()
        }
    }

    fun stop() {
        server.close()
        sockets.forEach(Socket::close)
    }
}

private fun ByteArray.flipped(index: Int) = clone().also { it[index] = (it[index].toInt() xor 1).toByte() }

/** What somebody on the same network can try. The password, the phone's key and the content must stay out of their reach. */
class AttackTest {
    private fun Cleanup.between(target: TestComputer, change: (Way, Int, ByteArray) -> List<ByteArray>) =
        Attacker(target.at, change).also { after { it.stop() } }

    private suspend fun assertNoLogin(at: Address, why: String) = assertEquals(
        why,
        RefusalReason.NO_COMPUTER,
        assertFails<RefusedLogin> { testComputers().login(listOf(at), "user10", "secret") }.refused.reason,
    )

    /** Every byte of the computer's answer matters: its version, key and certificate. */
    @Test
    fun `a changed handshake is no computer`() = test(110_000) {
        val computer = start()
        val answer = 4 + 1 + 1 + KEY_LENGTH + signedCertificate(TestCertificate()).size + 16
        val places = (0 until answer).filter { it != 4 && (it < 45 || it % 7 == 0 || it > answer - 20) }
        for (place in places) {
            val attacker = between(computer) { way, number, frame ->
                listOf(if (way == Way.TO_PHONE && number == 0) frame.flipped(place) else frame)
            }
            val found = testComputers().askAll(listOf(attacker.at))
            assertEquals("byte $place", 0, found.computers.size)
        }
        // The welcome, and the phone's own key on its way to the computer.
        for ((changedWay, changedNumber, place) in listOf(
            Triple(Way.TO_PHONE, 1, 0),
            Triple(Way.TO_PHONE, 1, 20),
            Triple(Way.TO_COMPUTER, 0, 5),
            Triple(Way.TO_COMPUTER, 0, 36),
        )) {
            val attacker = between(computer) { way, number, frame ->
                listOf(if (way == changedWay && number == changedNumber) frame.flipped(place) else frame)
            }
            assertNoLogin(attacker.at, "$changedWay $changedNumber $place")
        }
    }

    /** Who recorded a real computer's answers cannot play them to a phone: its key is another one each time. */
    @Test
    fun `a recorded computer is no computer`() = test {
        val computer = start()
        val attacker = between(computer) { _, _, frame -> listOf(frame) }
        testComputers().askAll(listOf(attacker.at)).also { assertEquals(1, it.computers.size) }.close()
        val recorded = attacker.seen.filter { it.first == Way.TO_PHONE }.map { it.second }
        assertEquals(2, recorded.size)
        var bytes = ByteArray(0)
        for (frame in recorded) bytes += ByteBuffer.allocate(4).putInt(frame.size).array() + frame
        assertNoLogin(saying(bytes), "replayed")
    }

    /** In the middle with keys of its own: the certificate passes, but not the key it stands for. */
    @Test
    fun `somebody in the middle with a copied certificate gets nothing`() = test {
        val copied = start().apply { otherSecret = 77 }
        assertNoLogin(copied.at, "copied")
        assertTrue("not a word of the phone", copied.next().isLeft())
    }

    /** The certificate of another colleague's real computer does not get this password, wherever it is shown. */
    @Test
    fun `nobody who listens reads the username, the password, the key or the certificate`() = test {
        val computer = start(TestCertificate(username = "user10", fullName = "Very Secret Name"))
        val attacker = between(computer) { _, _, frame -> listOf(frame) }
        val computers = testComputers()
        val login = async { computers.login(listOf(attacker.at), "user10", "the password") }
        val desk = computer.next()
        assertEquals("the password", desk.receive()["password"])
        desk.send(Json("type" to "connected", "phoneKey" to "ab".repeat(32)))
        login.await().computer.link.destroy()
        val certificate = signedCertificate(TestCertificate(fullName = "Very Secret Name"))
        assertTrue(attacker.seen.size >= 5)
        for ((_, frame) in attacker.seen) {
            val text = String(frame, Charsets.ISO_8859_1)
            for (secret in listOf("user10", "the password", "Very Secret", "Test Phone", "DESKTOP", "phoneKey", "abababab")) {
                assertFalse(secret, secret in text)
            }
            assertFalse(String(certificate.copyOfRange(20, 60), Charsets.ISO_8859_1) in text)
        }
    }

    /** A frame that was changed, repeated, left out or moved ends the link before anything of it is used. */
    @Test
    fun `a manipulated frame ends the link`() = test {
        val computer = start()
        val attacks = listOf<Pair<String, (List<ByteArray>) -> List<ByteArray>>>(
            "changed" to { (one, two) -> listOf(one, two.flipped(3)) },
            "its end changed" to { (one, two) -> listOf(one, two.flipped(two.size - 1)) },
            "shortened" to { (one, two) -> listOf(one, two.copyOf(two.size - 1)) },
            "replayed" to { (one, _) -> listOf(one, one) },
            "left out" to { (one, _, three) -> listOf(one, three) },
            "made up" to { (one, _) -> listOf(one, ByteArray(40)) },
            "empty" to { (one, _) -> listOf(one, ByteArray(0)) },
        )
        for ((name, attack) in attacks) {
            val found = testComputers().askAll(listOf(computer.at))
            val link = found.computers.single().link
            val desk = computer.next()
            val frames = List(3) { desk.seal(Json("number" to it).encode()) }
            attack(frames).forEach(desk::sendRaw)
            assertEquals(name, 0L, link.receive(3000)["number"])
            assertFails<LinkRefused>(name) { link.receive(3000) }
            assertFails<LinkRefused>("$name, and it stays so") { link.receive(100) }
            link.destroy()
            assertTrue(desk.isLeft())
        }
    }

    /** A frame of one link means nothing on another one, though both are to the same computer. */
    @Test
    fun `a frame of another link does not open`() = test {
        val computer = start()
        val computers = testComputers()
        val first = computers.askAll(listOf(computer.at)).computers.single().link
        val firstDesk = computer.next()
        val second = computers.askAll(listOf(computer.at)).computers.single().link
        val secondDesk = computer.next()
        secondDesk.sendRaw(firstDesk.seal(Json("number" to 1).encode()))
        assertFails<LinkRefused> { second.receive(3000) }
        first.destroy()
        second.destroy()
    }

    /** What the phone sent, sent back to it: each direction has a key of its own. */
    @Test
    fun `the phone's own frames do not open on the phone`() = test {
        val computer = start()
        val attacker = Attacker(computer.at) { _, _, frame -> listOf(frame) }.also { after { it.stop() } }
        val link = testComputers().askAll(listOf(attacker.at)).computers.single().link
        val desk = computer.next()
        // Two, so that the counter of the second one is the one the phone expects next from the computer.
        repeat(2) { link.send(Json("number" to it)) }
        repeat(2) { desk.receive() }
        val own = attacker.seen.filter { it.first == Way.TO_COMPUTER }.map { it.second }
        desk.sendRaw(own.last())
        assertFails<LinkRefused> { link.receive(3000) }
        link.destroy()
    }

    @Test
    fun `a frame larger than allowed is refused before it is read`() = test {
        val computer = start()
        val link = testComputers().askAll(listOf(computer.at)).computers.single().link
        val desk = computer.next()
        desk.sendRaw(ByteArray(MAX_FRAME + 1))
        assertFails<LinkRefused> { link.receive(3000) }
        link.destroy()
    }
}
