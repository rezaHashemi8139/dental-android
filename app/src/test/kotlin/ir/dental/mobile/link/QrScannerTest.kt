package ir.dental.mobile.link

import ir.dental.mobile.async.async
import ir.dental.mobile.async.delay
import ir.dental.mobile.bridge.QrCloseReason
import ir.dental.mobile.support.*
import org.junit.Assert.*
import org.junit.Test

private const val SECRET = "0123456789abcdef0123456789abcdef"

private fun refused(key: String) = Json("type" to "refused", "message" to Json("key" to key))

class QrScannerTest {
    /** MC-8, AC-64: only the whole code of the asked computer has a secret to send. */
    @Test
    fun `the code of the asked computer is used, and nothing else`() {
        val asked = ByteArray(32).also { it[0] = 1 }
        val other = ByteArray(32).also { it[0] = 2 }
        val fingerprint = keyFingerprint(asked)
        assertEquals(SECRET, secretOf("DQR1.$SECRET.$fingerprint", asked))
        for (text in listOf(
            "",
            "https://example.com",
            "DQR1.$SECRET.${keyFingerprint(other)}",
            "DQR2.$SECRET.$fingerprint",
            "DQR1$SECRET.$fingerprint",
            "DQR1.$SECRET",
            "DQR1.$SECRET.",
            "DQR1..$fingerprint",
            "DQR1.${SECRET.drop(1)}.$fingerprint",
            "DQR1.${SECRET}0.$fingerprint",
            "DQR1.${SECRET.uppercase()}.$fingerprint",
            "DQR1.${SECRET.replace('0', 'x')}.$fingerprint",
            "DQR1.$SECRET\n.$fingerprint",
            "DQR1.$SECRET.${fingerprint.uppercase()}",
            "DQR1.$SECRET.$fingerprint.more",
            "DQR1.$SECRET.$fingerprint ",
        )) assertNull(text, secretOf(text, asked))
    }

    private val key = "c3".repeat(32)

    private inner class Scene(val computer: TestComputer, val computers: Computers) {
        val closings = ArrayList<QrCloseReason?>()
        val scanner = QrScanner(computers) { closings += it }
        lateinit var id: String
        val code get() = "DQR1.${"0".repeat(32)}.$id"

        suspend fun show(): Desk {
            val asked = async { scanner.request(listOf(computer.at), id) }
            val desk = computer.next()
            assertJson(Json("type" to "qrRequest", "key" to key, "phone" to testPhone), desk.receive())
            desk.send(Json("type" to "qrShown"))
            asked.await()
            return desk
        }

        suspend fun closed(text: String = code) = (scanner.submit(text) as ScannedClosed).reason

        suspend fun noCode(id: String = this.id) =
            assertFails<NoCodeShown> { scanner.request(listOf(computer.at), id) }.why
    }

    private suspend fun Cleanup.scene(): Scene {
        val computer = start()
        val computers = testComputers()
        val found = computers.askAll(listOf(computer.at))
        val certificate = found.computers.single().certificate
        computers.known.remember(certificate, key)
        found.close()
        computer.next()
        return Scene(computer, computers).also { scene ->
            scene.id = certificate.fingerprint
            after { scene.scanner.close() }
        }
    }

    @Test
    fun `a code is sent once`() = test {
        scene().run {
            val desk = show()
            for (foreign in listOf("something", "DQR1.${"0".repeat(32)}.${keyFingerprint(all(9))}")) {
                assertSame(ScannedForeign, scanner.submit(foreign))
            }
            assertTrue("not a word of a foreign code leaves the phone", desk.isQuiet())
            assertTrue(scanner.isShown)
            val submitted = async { scanner.submit(code) }
            assertJson(Json("type" to "qrSubmit", "code" to "0".repeat(32)), desk.receive())
            assertEquals("it is on its way", QrCloseReason.EXPIRED, closed())
            desk.send(Json("type" to "connected"))
            val connected = submitted.await() as ScannedConnected
            assertEquals(QrCloseReason.EXPIRED, closed())
            assertEquals(0 to false, closings.size to scanner.isShown)
            assertTrue(desk.isQuiet())
            connected.loggedIn.computer.link.destroy()
        }
    }

    @Test
    fun `it says why it does not show`() = test {
        scene().run {
            for ((word, reason) in listOf(
                "mobile.errors.qrBusy" to NoCode.BUSY,
                "mobile.errors.notOpen" to NoCode.UNAVAILABLE,
                "mobile.errors.qrCancelled" to NoCode.UNAVAILABLE,
                "mobile.errors.other" to NoCode.FAILED,
            )) {
                val asked = async { noCode() }
                val desk = computer.next()
                desk.receive()
                desk.send(refused(word))
                assertEquals(reason, asked.await())
                assertTrue(desk.isLeft())
            }
            // MC-3: another key than the listed one, or a role without the phone, is asked for nothing.
            assertEquals(NoCode.UNAVAILABLE, noCode("0".repeat(32)))
            assertTrue(computer.next().isLeft())
            computer.mobileAllowed = false
            assertEquals(NoCode.UNAVAILABLE, noCode())
            assertTrue(computer.next().isLeft())
        }
    }

    @Test
    fun `it closes on the computer`() = test {
        scene().run {
            for ((word, reason) in listOf(
                refused("mobile.errors.qrInvalid") to QrCloseReason.EXPIRED,
                refused("mobile.errors.qrCancelled") to QrCloseReason.CANCELLED_ON_COMPUTER,
                refused("mobile.errors.other") to null,
                null to null,
            )) {
                closings.clear()
                val desk = show()
                if (word == null) desk.dropLink() else desk.send(word)
                while (closings.isEmpty()) delay(10)
                assertEquals(listOf(reason), closings)
                assertFalse(scanner.isShown)
                assertEquals(QrCloseReason.EXPIRED, closed())
            }
            // The scan came later than its end: nothing is sent.
            val desk = show()
            desk.send(refused("mobile.errors.qrInvalid"))
            delay(200)
            assertEquals(QrCloseReason.EXPIRED, closed())
            assertTrue(desk.isLeft())
        }
    }

    @Test
    fun `it goes when the colleague leaves the scanner`() = test {
        scene().run {
            val desk = show()
            scanner.close()
            assertTrue(desk.isLeft())

            // While the computer checks the scanned code: its session ends at once.
            val checking = show()
            val submitted = async { scanner.submit(code) }
            checking.receive()
            scanner.close()
            checking.send(Json("type" to "connected"))
            assertEquals(QrCloseReason.EXPIRED, (submitted.await() as ScannedClosed).reason)
            assertJson(Json("id" to 0, "type" to "disconnect"), checking.receive())

            // While it is asked for.
            val asked = async { noCode() }
            val early = computer.next()
            early.receive()
            scanner.close()
            early.send(Json("type" to "qrShown"))
            assertEquals(NoCode.FAILED, asked.await())
            assertTrue(early.isLeft())
            assertEquals(false to 0, scanner.isShown to closings.size)
        }
    }
}
