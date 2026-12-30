package ir.dental.mobile.host

import ir.dental.mobile.bridge.QrCloseReason
import ir.dental.mobile.link.*
import ir.dental.mobile.support.*
import org.junit.Assert.*
import org.junit.Test

private var phones = 0

/** A scanner with what it was told of closed codes. Another phone each time, unless [keys] say which. */
private class Phone(keys: MemoryKeys = MemoryKeys("phone ${phones++}")) {
    private val computers = hostComputers(keys)
    private val closings = Arrivals<QrCloseReason?>()
    val scanner = QrScanner(computers, onClosed = closings::add)

    /** The colleague logs in with the password and disconnects: [desk] knows this phone from then on. */
    suspend fun meet(desk: HostComputer) {
        val loggedIn = computers.login(listOf(desk.at), "user10", PASSWORD)
        assertNotNull(computers.known.keyFor(loggedIn.computer.certificate))
        loggedIn.computer.link.closeAfter(Json("id" to 0, "type" to "disconnect"))
    }

    /** Asks with this key from now on, whatever [desk] gave. */
    suspend fun pretend(desk: HostComputer, key: String) {
        val found = computers.askAll(listOf(desk.at))
        computers.known.remember(found.computers.single().certificate, key)
        found.close()
    }

    suspend fun closing(time: Long = 5000) = closings.next(time)

    /** Null: the code shows. */
    suspend fun request(desk: HostComputer, id: String = desk.id, at: Address = desk.at): NoCode? = try {
        scanner.request(listOf(at), id)
        null
    } catch (no: NoCodeShown) {
        no.why
    }

    suspend fun submit(code: String): String = when (val scanned = scanner.submit(code)) {
        is ScannedConnected -> "connected".also { scanned.loggedIn.computer.link.destroy() }
        is ScannedForeign -> "foreign"
        is ScannedClosed -> scanned.reason?.name ?: "failed"
    }
}

/** AC-10 to AC-17, AC-64. */
class HostQrTest {
    @Test
    fun `only a phone that logged in before gets a code`() = hostTest {
        val desk = HostComputer.start()
        val phone = Phone()
        val stranger = Phone()
        assertEquals(NoCode.UNKNOWN_PHONE, phone.request(desk))
        // A made-up key shows nothing, however often, and does not use up the codes of the phone it knows.
        repeat(4) {
            stranger.pretend(desk, "ab".repeat(32))
            assertEquals(NoCode.UNKNOWN_PHONE, stranger.request(desk))
            assertEquals("", desk.code())
        }
        phone.meet(desk)
        assertNull(phone.request(desk))
        assertEquals("connected", phone.submit(desk.code()))

        // The computer deleted its phones.
        desk.screenCloses()
        desk.tell("forget")
        assertEquals(NoCode.UNKNOWN_PHONE, phone.request(desk))
        assertEquals("", desk.code())
        phone.meet(desk)
        assertNull(phone.request(desk))
    }

    @Test
    fun `the computer knows a phone by its id`() = hostTest {
        val desk = HostComputer.start()
        val keys = MemoryKeys("mine")
        val phone = Phone(keys)
        phone.meet(desk)

        // Its kept key on another phone opens nothing there.
        val copy = Phone(MemoryKeys("theirs").apply { kept = keys.kept })
        assertEquals(NoCode.UNKNOWN_PHONE, copy.request(desk))
        assertEquals("", desk.code())

        // Installed again without its key, it takes its own place: the key of before is void.
        val again = Phone(MemoryKeys("mine"))
        assertEquals(NoCode.UNKNOWN_PHONE, again.request(desk))
        again.meet(desk)
        assertEquals(NoCode.UNKNOWN_PHONE, phone.request(desk))
        assertNull(again.request(desk))
        assertEquals("connected", again.submit(desk.code()))
    }

    @Test
    fun `a scanned code connects once`() = hostTest {
        val desk = HostComputer.start()
        val phone = Phone()
        val other = Phone()
        phone.meet(desk)
        other.meet(desk)
        assertNull(phone.request(desk))
        val code = desk.code()

        // AC-15: another phone gets no code meanwhile, and this one still works. AC-13: nor can it use this one.
        assertEquals(NoCode.BUSY, other.request(desk))
        assertEquals("EXPIRED", other.submit(code))

        val connected = phone.scanner.submit(code) as ScannedConnected
        assertEquals("User 10", connected.loggedIn.computer.certificate.fullName)
        desk.screenCloses()

        // It is a session like after a password.
        val session = HostSession.start(this, connected.loggedIn)
        session.send("book")
        assertTrue(session.bookingToken.isNotEmpty())

        // Used once: neither this link nor a new code takes it again.
        assertEquals("EXPIRED", phone.submit(code))
        assertNull(phone.request(desk))
        assertEquals("EXPIRED", phone.submit(code))
        desk.screenCloses()
    }

    @Test
    fun `a code of another computer is not sent`() = hostTest {
        val asked = HostComputer.start()
        val other = HostComputer.start()
        val phone = Phone()
        val others = Phone()
        phone.meet(asked)
        others.meet(other)
        phone.request(asked)
        others.request(other)
        val code = asked.code()
        for (text in listOf(other.code(), "https://example.com", "")) assertEquals("foreign", phone.submit(text))
        // Neither was burnt.
        assertEquals(code, asked.code())
        assertNotEquals("", other.code())
        assertEquals("connected", phone.submit(code))

        // MC-3: another certificate key than the listed one is asked for nothing.
        others.scanner.close()
        other.screenCloses()
        assertEquals(NoCode.UNAVAILABLE, others.request(other, asked.id))
        assertEquals("", other.code())
    }

    @Test
    fun `the computer closes a code`() = hostTest {
        // «انصراف»; then nobody gets a code for a minute.
        val phone = Phone()
        var desk = HostComputer.start()
        phone.meet(desk)
        phone.request(desk)
        val code = desk.code()
        desk.tell("cancel")
        assertEquals(QrCloseReason.CANCELLED_ON_COMPUTER, phone.closing())
        assertEquals("EXPIRED", phone.submit(code))
        assertEquals(NoCode.BUSY, phone.request(desk))

        // Locked while it shows, then asked again.
        desk = HostComputer.start()
        phone.meet(desk)
        phone.request(desk)
        desk.tell("lock")
        assertEquals(QrCloseReason.EXPIRED, phone.closing())
        assertEquals(NoCode.UNAVAILABLE, phone.request(desk))

        // `mobile.use` was taken away since it was listed.
        desk = HostComputer.start()
        phone.meet(desk)
        desk.tell("role")
        assertEquals(NoCode.UNAVAILABLE, phone.request(desk))
        assertEquals("", desk.code())
    }

    @Test
    fun `a wrong secret burns the code`() = hostTest {
        val desk = HostComputer.start()
        val phone = Phone()
        phone.meet(desk)
        phone.request(desk)
        assertEquals("EXPIRED", phone.submit("DQR1.${"0".repeat(32)}.${desk.id}"))
        desk.screenCloses()

        // Leaving the scanner closes the code too. At most 3 codes in 5 minutes.
        repeat(2) {
            assertNull(phone.request(desk))
            phone.scanner.close()
            desk.screenCloses()
        }
        assertEquals(NoCode.BUSY, phone.request(desk))
    }

    @Test
    fun `a broken link closes the code`() = hostTest {
        val desk = HostComputer.start()
        val network = Network(this, desk)
        val phone = Phone()
        phone.meet(desk)
        assertNull(phone.request(desk, at = network.at))
        assertNotEquals("", desk.code())
        network.cut()
        assertNull(phone.closing())
        desk.screenCloses()
    }
}

/** In a class of its own, so that it runs beside the others: it takes two minutes. */
class HostQrExpiryTest {
    @Test
    fun `a code expires after 2 minutes`() = hostTest(limit = 180_000) {
        val desk = HostComputer.start()
        val phone = Phone()
        phone.meet(desk)
        val started = ticks()
        phone.request(desk)
        assertEquals(QrCloseReason.EXPIRED, phone.closing(140_000))
        assertTrue(ticks() - started > 110_000)
        assertEquals("", desk.code())
    }
}
