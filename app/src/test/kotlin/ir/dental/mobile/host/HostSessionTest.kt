package ir.dental.mobile.host

import ir.dental.mobile.async.async
import ir.dental.mobile.async.delay
import ir.dental.mobile.bridge.*
import ir.dental.mobile.link.*
import ir.dental.mobile.support.*
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.*
import org.junit.Test

private const val THREE_MINUTES = 5_760_044

/** A plain JPEG of 1600x1200 whose picture is [size] bytes of nonsense. */
private fun jpeg(size: Int) = unhex("ffd8" + "ffc0000b0804b0064001011100" + "ffda0008010100003f00") + ByteArray(size) + unhex("ffd9")

/** The form of SpeechWav.kt: 16 kHz, one channel, 16 bits, [size] bytes of silence. */
private fun wav(size: Int): ByteArray = ByteBuffer.allocate(44 + size).order(ByteOrder.LITTLE_ENDIAN)
    .put("RIFF".toByteArray()).putInt(36 + size).put("WAVEfmt ".toByteArray()).putInt(16).putShort(1).putShort(1)
    .putInt(16_000).putInt(32_000).putShort(2).putShort(16).put("data".toByteArray()).putInt(size).array()

private fun of(head: ByteArray, size: Int) = ByteArray(size) { head.getOrElse(it) { 7 } }

private class At(address: Address) : ComputerFinder {
    override val addresses = listOf("${address.host}:${address.port}")

    override fun start(changed: () -> Unit) {}

    override fun stop() {}
}

class HostSessionTest {
    @Test
    fun `a colleague books from the phone`() = hostTest {
        val desk = HostComputer.start()
        val computers = hostComputers()
        val found = computers.askAll(listOf(desk.at))
        assertEquals("User 10" to "DESKTOP-TEST", found.computers.single().let { it.certificate.fullName to it.hostname })
        found.close()

        // A computer whose certificate another key signed is not listed.
        assertTrue(hostComputers(key = signingPublicKey(7)).askAll(listOf(desk.at)).computers.isEmpty())
        suspend fun refused(username: String, password: String) =
            assertFails<RefusedLogin> { computers.login(listOf(desk.at), username, password) }.refused.reason
        assertEquals(RefusalReason.NOT_OPEN, refused("user11", PASSWORD))
        assertEquals(RefusalReason.WRONG_PASSWORD, refused("user10", "wrong"))

        val phone = HostSession.login(this, desk.at, username = " USER10 ")
        assertNull(phone.session.session.conversation)
        assertFalse(phone.session.session.computerOffline)

        // The first message starts the conversation by itself.
        phone.send("book")
        assertEquals("book", (phone.shown.first() as SentEvent).text)
        phone.decide(phone.bookingToken, confirm = false)
        assertTrue(phone.cards.any { it is CancelledCard })
        phone.send("again")
        phone.decide(phone.bookingToken, confirm = true)
        assertEquals(CardAction.CREATE, phone.cards.filterIsInstance<DoneCard>().single().action)
        assertEquals("1", desk.tell("appointments"))

        // Nothing more comes after a disconnect, and the computer is free for the next login.
        val before = phone.events.size
        phone.session.disconnect()
        delay(1500)
        assertEquals(before, phone.events.size)

        // A login from another phone ends the first one.
        val first = HostSession.login(this, desk.at)
        HostSession.login(this, desk.at)
        assertEquals(EndReason.REPLACED, first.until<SessionEnded>().reason)
    }

    @Test
    fun `the computer suggests what to ask, then the assistant does`() = hostTest {
        val desk = HostComputer.start()
        val phone = HostSession.login(this, desk.at)
        suspend fun ask() = ArrayList<List<Suggestion>>().also { phone.session.suggestions(it::add) }
        suspend fun conversations() = (phone.ask("type" to "conversations", "after" to null) as ConversationPage).items.size

        // Nothing is known there yet.
        assertTrue(ask().flatten().isEmpty())

        phone.send("book")
        phone.decide(phone.bookingToken, confirm = true)
        phone.ask("type" to "newConversation")
        val before = conversations()
        val (found, written) = ask()
        assertTrue(found.isNotEmpty() && found.none { it is TextSuggestion })
        assertTrue(found.filterIsInstance<NextAppointmentSuggestion>().single().patient.isNotEmpty())
        assertEquals(2, written.size)

        // Nothing changed since: the assistant's come at once.
        fun texts(some: List<Suggestion>) = some.map { (it as TextSuggestion).text }
        assertEquals(texts(written), texts(ask().single()))
        assertEquals("no conversation was started for it", before, conversations())
    }

    @Test
    fun `a locked phone comes back hours later with the result`() = hostTest {
        val desk = HostComputer.start()
        val network = Network(this, desk)
        var skipped = 0L
        val phone = HostSession.login(this, network.at) { ticks() + skipped }
        phone.send("book")
        phone.decide(phone.bookingToken, confirm = false)

        // The phone is locked while the next turn runs, and its link goes after 2 minutes.
        desk.tell("slow", 1500)
        val sent = async { failure { phone.send("again") } }
        delay(500)
        phone.session.setVisible(false)
        skipped = 6 * 3_600_000
        phone.link(down = true)
        val locked = phone.events.size
        delay(3000)
        assertEquals("a locked phone does not try", locked, phone.events.size)
        desk.tell("slow", 0)

        // As the app does on the way back: what it showed is gone.
        phone.session.forgetConversation()
        phone.session.setVisible(true)
        val shown = phone.until<ConversationOpened>(locked).conversation!!
        assertTrue(shown.live.any { it is SentEvent && it.text == "again" })
        assertNull("the request of before the lock ended too", sent.await())
        phone.decide(phone.bookingToken, confirm = true)
        assertEquals("1", desk.tell("appointments"))
    }

    @Test
    fun `a computer that locked meanwhile ends it`() = hostTest {
        val desk = HostComputer.start()
        val network = Network(this, desk)
        var skipped = 0L
        val phone = HostSession.login(this, network.at) { ticks() + skipped }
        phone.send("book")
        phone.session.setVisible(false)
        skipped = 5 * 60_000
        phone.link(down = true)
        desk.tell("lock")
        desk.tell("unlock")
        phone.session.setVisible(true)
        assertEquals(EndReason.COMPUTER_SESSION_ENDED, phone.until<SessionEnded>().reason)
    }

    @Test
    fun `a tap whose link breaks books once`() = hostTest {
        val desk = HostComputer.start()
        val network = Network(this, desk)
        val phone = HostSession.login(this, network.at)
        for (round in 1..3) {
            phone.send("book")
            val token = phone.bookingToken
            desk.tell("slow", 1000)
            val from = phone.events.size
            val tapped = async { failure { phone.decide(token, confirm = true) } }
            delay(300)
            network.cut()
            phone.link(down = true, from = from)
            delay(1000)
            network.mend()
            // The phone hears the true end of what it asked, without asking again.
            assertNull(tapped.await())
            assertEquals(round, phone.cards.count { it is DoneCard })
            assertEquals("$round", desk.tell("appointments"))
            desk.tell("slow", 0)
            // A second tap on the same card books nothing.
            failure { phone.decide(token, confirm = true) }
            assertEquals("$round", desk.tell("appointments"))
        }
    }

    /**
     * FR-37, AC-103, AC-104: photos and a recording of 3 minutes reach the computer, which refuses what it must not take. A link
     * that breaks on the way fails them, and the next try works.
     */
    @Test
    fun `photos and a recording reach the computer`() = hostTest {
        val desk = HostComputer.start()
        val network = Network(this, desk)
        val phone = HostSession.login(this, network.at)
        val photo = unhex("ffd8ff")
        val sound = "RIFF\u0000\u0000\u0000\u0000WAVEfmt ".toByteArray()
        suspend fun attach(kind: AttachmentKind, data: ByteArray, onProgress: (Long) -> Unit = {}) =
            failure { phone.session.attach(kind, data, onProgress) }
        val refused = "mobile.errors.unexpected"
        listOf(
            Triple(AttachmentKind.RECORDING, of(sound, THREE_MINUTES), null),
            Triple(AttachmentKind.AUDIO_FILE, of(sound, 100), refused),
            Triple(AttachmentKind.PHOTO, of(photo, 2 * 1024 * 1024), null),
            Triple(AttachmentKind.PHOTO, of(byteArrayOf(0x89.toByte()) + "PNG".toByteArray(), 5000), refused),
            Triple(AttachmentKind.PHOTO, of(photo, 1), refused),
            Triple(AttachmentKind.PHOTO, of(photo, 900_000), null),
            Triple(AttachmentKind.PHOTO, of(photo, 900_000), null),
            Triple(AttachmentKind.PHOTO, of(photo, 900_000), "mobile.photos.max"),
        ).forEachIndexed { index, (kind, data, expected) -> assertEquals("attachment ${index + 1}", expected, attach(kind, data)) }
        // Stopped: there is room again.
        val stopped = async { attach(AttachmentKind.RECORDING, of(sound, 5_000_000)) }
        phone.session.dropAttachments()
        assertEquals(BridgeFailure.stopped.key, stopped.await())
        assertNull(attach(AttachmentKind.RECORDING, of(sound, THREE_MINUTES)))

        phone.session.dropAttachments()
        val from = phone.events.size
        assertEquals(notArrived.key, attach(AttachmentKind.RECORDING, of(sound, THREE_MINUTES)) { network.cut() })
        assertEquals(notArrived.key, attach(AttachmentKind.RECORDING, of(sound, 100)))
        network.mend()
        phone.link(down = false, from = from)
        assertNull("what was there went", attach(AttachmentKind.RECORDING, of(sound, THREE_MINUTES)))
    }

    /** FR-24, FR-27, FR-37: the app's own client, from the box to the conversation. */
    @Test
    fun `photos go with a message, and a recording becomes text`() = hostTest {
        val desk = HostComputer.start()
        val network = Network(this, desk)
        val client = LanBridge(At(network.at), hostComputers(), ::ticks)
        val session = (client.login("user10", PASSWORD) as Connected).session
        after {
            client.disconnect(session)
            client.setVisible(false)
        }
        val events = ArrayList<SessionEvent>()
        session.events.listen(events::add)
        fun shown() = events.filterIsInstance<AssistantUpdate>().map { it.event }
        fun sent() = shown().filterIsInstance<SentEvent>().map { it.text to it.photos }
        assertEquals(3 to true, session.media.photos to session.media.voice)

        // The sound comes first: it starts the conversation.
        val sound = wav(5_760_000)
        assertEquals("heard ${sound.size} bytes", client.transcribe(AttachmentKind.RECORDING, sound) {})
        client.discardTranscript()
        assertEquals("heard 46 bytes", client.transcribe(AttachmentKind.AUDIO_FILE, wav(2)) {})

        val progress = ArrayList<Double>()
        client.sendTurn("book", List(3) { jpeg(700_000) }, progress::add)
        assertEquals(listOf("book" to 3), sent())
        assertEquals(0.0 to 1.0, progress.first() to progress.last())

        val token = shown().mapNotNull { (it as? CardEvent)?.card as? ConfirmCard }.last().token
        client.decide(token, confirm = false)

        // Refused or stopped, nothing is asked, and there is room for the next try.
        assertEquals("mobile.photos.max", failure { client.sendTurn("x", List(4) { jpeg(9) }) })
        val stopped = async { failure { client.sendTurn("x", List(2) { jpeg(1_900_000) }) } }
        client.stopTurn()
        assertEquals(BridgeFailure.stopped.key, stopped.await())
        assertEquals(notArrived.key, failure { client.sendTurn("x", listOf(jpeg(1_900_000))) { if (it > 0) network.cut() } })
        assertEquals(1, sent().size)
        network.mend()
        eventually("the link is back") { events.last { it is LinkChanged }.takeIf { !(it as LinkChanged).reconnecting } }
        client.sendTurn("again", listOf(jpeg(1_900_000)))
        assertEquals("again" to 1, sent().last())
    }

    @Test
    fun `the own conversations are listed, read and deleted`() = hostTest {
        val desk = HostComputer.start()
        val phone = HostSession.login(this, desk.at)
        suspend fun list(after: Json? = null) = phone.ask("type" to "conversations", "after" to after) as ConversationPage
        fun opened() = phone.events.filterIsInstance<ConversationOpened>().last().conversation!!
        assertTrue(list().items.isEmpty())
        phone.send("first")
        phone.ask("type" to "newConversation")
        phone.send("second")
        val page = list()
        assertEquals(listOf("second", "first") to false, page.items.map { it.title } to page.more)
        val first = page.items.last().id
        val rest = list(page.items.first().let { Json("updatedAt" to it.updatedAt, "id" to it.id) })
        assertEquals(first, rest.items.single().id)

        phone.ask("type" to "open", "conversation" to first)
        assertEquals(Triple(first, 1, false), opened().run { Triple(id, part.from, part.more) })
        assertTrue(opened().part.messages.any { it is HistoryText && it.fromColleague && it.text == "first" })
        val earlier = phone.ask("type" to "messages", "conversation" to first, "before" to 2) as HistoryPart
        assertEquals(Triple(1, 1, false), earlier.run { Triple(messages.size, from, more) })

        // Deleting the open one leaves an empty new one on the phone; deleting it again finds nothing.
        phone.ask("type" to "delete", "conversation" to first)
        assertNotEquals(first, opened().id)
        assertTrue(opened().part.messages.isEmpty())
        assertEquals(1, list().items.size)
        assertEquals(
            "assistant.errors.conversationNotFound",
            failure { phone.ask("type" to "delete", "conversation" to first) },
        )
    }
}
