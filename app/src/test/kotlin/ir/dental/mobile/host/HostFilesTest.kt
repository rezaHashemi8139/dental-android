package ir.dental.mobile.host

import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.async
import ir.dental.mobile.bridge.*
import ir.dental.mobile.link.*
import ir.dental.mobile.support.*
import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Files between the app's own session and the desktop's real bridge. */
class HostFilesTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private fun at(name: String) = File(temporary.root, name)

    /** How the newest file in [direction] stands at the computer, once [test] accepts it. */
    private suspend fun HostComputer.stands(direction: String, test: (Json) -> Boolean): Json = eventually(direction) {
        val answer = tell("file", direction)
        if (answer == "null") null else Json.parse(answer.toByteArray()).takeIf(test)
    }

    private suspend fun HostComputer.asks(name: String) = stands("fromPhone") { it["state"] == "asking" && it["name"] == name }

    private fun HostSession.sendFile(name: String, content: ByteArray, onProgress: (Long) -> Unit = {}): Promise<String?> =
        async { failure { session.sendFile(name, content.size.toLong(), MemoryFile(content), {}, onProgress) } }

    @Test
    fun `a file goes to the computer, where the colleague wants it`() = hostTest {
        val computer = HostComputer.start()
        val host = HostSession.login(this, computer.at)
        val content = someBytes(5 * PIECE_BYTES + 123)
        var saved = 0L
        val sent = host.sendFile("عکس ۱.jpg", content) { saved = it }
        assertEquals(content.size.toLong(), computer.asks("عکس ۱.jpg")["size"])
        assertEquals(0, temporary.root.list()!!.size)
        assertEquals("", computer.tell("save", at("from phone.jpg").path))
        assertNull(sent.await())
        assertEquals(content.size.toLong(), saved)
        assertArrayEquals(content, at("from phone.jpg").readBytes())
        assertEquals("no unfinished file beside it", 1, temporary.root.list()!!.size)

        // Declined there, and an empty one.
        val declined = host.sendFile("b", someBytes(5))
        computer.asks("b")
        computer.tell("end", "fromPhone")
        assertEquals("mobile.files.declined", declined.await())
        val empty = host.sendFile("c", ByteArray(0))
        computer.asks("c")
        computer.tell("save", at("empty").path)
        assertNull(empty.await())
        assertEquals(0L, at("empty").length())
        assertEquals("mobile.files.program", host.sendFile("a.exe", someBytes(1)).await())
    }

    @Test
    fun `a file comes from the computer`() = hostTest {
        val computer = HostComputer.start()
        val host = HostSession.login(this, computer.at)
        val content = someBytes(5 * PIECE_BYTES + 123)
        val file = at("از کامپیوتر.pdf").also { it.writeBytes(content) }
        assertEquals("", computer.tell("offer", file.path))
        val offer = host.until<FileOffered>()
        assertEquals("از کامپیوتر.pdf" to content.size.toLong(), offer.name to offer.size)
        val target = MemoryTarget()
        host.session.takeFile(offer.file, target) {}
        assertArrayEquals(content, target.content)
        assertTrue(target.finished)
        computer.stands("toPhone") { it["state"] == "saved" }

        // Declined on the phone, then taken back on the computer.
        var from = host.events.size
        computer.tell("offer", file.path)
        host.session.declineFile(host.until<FileOffered>(from).file)
        computer.stands("toPhone") { it["state"] == "failed" }
        from = host.events.size
        computer.tell("offer", file.path)
        host.until<FileOffered>(from)
        computer.tell("end", "toPhone")
        host.until<FileOfferEnded>(from)
    }

    /** Android cuts the network while its own screen asks where to save the file. */
    @Test
    fun `an offer without an answer outlives its link`() = hostTest {
        val computer = HostComputer.start()
        val network = Network(this, computer)
        val host = HostSession.login(this, network.at)
        val content = someBytes(3 * PIECE_BYTES)
        val source = at("a.pdf").also { it.writeBytes(content) }
        suspend fun offered(): Long {
            val from = host.events.size
            assertEquals("", computer.tell("offer", source.path))
            return host.until<FileOffered>(from).file
        }

        suspend fun cut() {
            val from = host.events.size
            network.cut()
            host.link(down = true, from = from)
        }

        var file = offered()
        cut()
        val target = MemoryTarget()
        val taken = async { failure { host.session.takeFile(file, target) {} } }
        network.mend()
        assertNull(taken.await())
        assertArrayEquals(content, target.content)
        computer.stands("toPhone") { it["state"] == "saved" }

        // Taken back on the computer meanwhile, then declined on the phone meanwhile.
        file = offered()
        cut()
        computer.tell("end", "toPhone")
        val from = host.events.size
        network.mend()
        assertEquals(file, host.until<FileOfferEnded>(from).file)

        file = offered()
        cut()
        host.session.declineFile(file)
        network.mend()
        computer.stands("toPhone") { it["state"] == "failed" }
    }

    @Test
    fun `a stopped or cut file leaves nothing behind`() = hostTest {
        val computer = HostComputer.start()
        val network = Network(this, computer)
        val host = HostSession.login(this, network.at)
        val content = someBytes(400 * PIECE_BYTES)
        suspend fun start(name: String): Promise<String?> {
            val sent = host.sendFile(name, content)
            computer.asks(name)
            computer.tell("save", at(name).path)
            computer.stands("fromPhone") { it.long("done") > 0 && it["name"] == name }
            return sent
        }

        suspend fun nothingLeft() {
            computer.stands("fromPhone") { it["state"] == "failed" }
            eventually("nothing is left", 5000) { if (temporary.root.list()!!.isEmpty()) true else null }
        }

        val stopped = start("stopped")
        host.session.stopSending()
        assertEquals(BridgeFailure.stopped.key, stopped.await())
        nothingLeft()

        val cut = start("cut")
        network.cut()
        assertEquals("mobile.files.broken", cut.await())
        nothingLeft()
        network.mend()
        host.link(down = false)

        // The session goes on, and so do files.
        val again = host.sendFile("again", someBytes(3))
        computer.asks("again")
        computer.tell("save", at("again").path)
        assertNull(again.await())
    }
}
