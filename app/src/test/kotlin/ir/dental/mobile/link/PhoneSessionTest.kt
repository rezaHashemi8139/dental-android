package ir.dental.mobile.link

import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.async
import ir.dental.mobile.async.delay
import ir.dental.mobile.bridge.*
import ir.dental.mobile.support.*
import java.io.ByteArrayOutputStream
import org.junit.Assert.*
import org.junit.Test

private const val SOON = 5000L
private const val NOT_YET = 700L

private fun Json.with(vararg more: Pair<String, Any?>) = Json(*(keys.map { it to this[it] } + more).toTypedArray())

private fun connected(secret: String, lastSeq: Int) = Json(
    "type" to "connected",
    "computer" to "DESKTOP-TEST",
    "resumeSecret" to secret,
    "resumed" to true,
    "lastSeq" to lastSeq,
    "lastRequest" to 0,
    "running" to emptyList<Int>(),
    "offline" to false,
    "canCreatePatients" to true,
    "photos" to 3,
    "voice" to true,
    "conversation" to null,
)

private fun conversation(id: String, state: String) = Json(
    "id" to id,
    "state" to state,
    "messages" to emptyList<Json>(),
    "from" to 1,
    "more" to false,
    "live" to emptyList<Json>(),
)

private fun text(seq: Int) = Json(
    "seq" to seq,
    "type" to "assistant",
    "conversation" to "c1",
    "event" to Json("kind" to "text", "text" to "$seq"),
)

private fun message(key: String) = Json("key" to key)

/** An event as a line, for short expectations. */
private fun line(event: SessionEvent): String = when (event) {
    is AssistantUpdate -> (event.event as? TextEvent)?.let { "text ${it.text}" } ?: event.event::class.simpleName!!
    is ConversationOpened -> "conversation ${event.conversation?.id} ${event.conversation?.state}"
    is LinkChanged -> if (event.reconnecting) "down" else "up"
    is ComputerOfflineChanged -> "status offline=${event.offline}"
    is MediaAccessChanged -> "photos=${event.media.photos} voice=${event.media.voice}"
    is FileOffered -> "file ${event.file} ${event.name} ${event.size}"
    is FileOfferEnded -> "no file ${event.file} ${event.reason.key}"
    is SessionEnded -> "ended ${event.reason}"
}

/** A session with a computer of the test, showing conversation c1. */
private class Phone(val computer: TestComputer) {
    val computers = testComputers()
    lateinit var session: PhoneSession
    lateinit var desk: Desk
    var ended = 0

    /** What looking for the computer finds next. */
    val answers = ArrayDeque<Reached>()
    private val lines = Arrivals<String>()

    fun open(first: OpenComputer, clock: () -> Long, hiddenSince: Long?) {
        session = PhoneSession(
            LoggedIn(first, Json.parse(connected("s1", 0).with("conversation" to conversation("c1", "open")).encode())),
            clock = clock,
            reach = {
                // Without an answer of the test nobody is there; a little later, so that waiting is not busy.
                if (answers.isEmpty()) delay(50)
                answers.removeFirstOrNull() ?: ReachedNobody
            },
            onLink = {},
            onEnd = { ended++ },
            hiddenSince = hiddenSince,
        )
        session.session.events.listen { lines.add(line(it)) }
    }

    /** A new link: the computer as the phone sees it; its own side is [desk]. */
    suspend fun link(): OpenComputer {
        val found = computers.askAll(listOf(computer.at))
        desk = computer.next()
        return found.computers.single()
    }

    suspend fun next(time: Long = SOON): String = lines.next(time)

    suspend fun take(count: Int): List<String> = List(count) { next() }

    suspend fun isQuiet(time: Long = NOT_YET): Boolean = !lines.wait(time)

    /** The computer is found again: its side of the new link, and what the phone resumed with. */
    suspend fun back(answer: Json): Json {
        answers += ReachedOpen(link())
        val resume = desk.receive()
        desk.send(answer)
        return resume
    }

    suspend fun type() = desk.receive()["type"]

    suspend fun isUp() = assertEquals(listOf("status offline=false", "photos=3 voice=true", "up"), take(3))

    fun send(text: String) = asked("type" to "send", "text" to text, "timeZone" to "")

    /** What a request fails with; null when it is done. */
    fun asked(vararg frame: Pair<String, Any?>) = async { failure { session.request(Json(*frame)) } }
}

private suspend fun Cleanup.phone(clock: () -> Long = { 0 }, hiddenSince: Long? = null): Phone {
    val phone = Phone(start())
    phone.open(phone.link(), clock, hiddenSince)
    after { phone.session.disconnect() }
    return phone
}

class PhoneSessionTest {
    /** P-1, MC-10: whoever ends it, the session says so once, so that its keys can be dropped. */
    @Test
    fun `a session says when it is over`() = test {
        for ((key, reason) in listOf(
            "mobile.ended.locked" to EndReason.COMPUTER_SESSION_ENDED,
            "mobile.ended.byComputer" to EndReason.BY_COMPUTER,
            "mobile.ended.replaced" to EndReason.REPLACED,
            "mobile.errors.roleNotAllowed" to EndReason.ROLE_REMOVED,
            "mobile.other" to EndReason.LINK_LOST,
        )) {
            val phone = phone()
            val waiting = phone.asked("type" to "stop")
            phone.desk.send(Json("type" to "ended", "message" to message(key)))
            assertEquals("ended $reason", phone.next())
            assertEquals(1, phone.ended)
            assertEquals("mobile.errors.unexpected", waiting.await())
            assertEquals("mobile.errors.unexpected", phone.asked("type" to "stop").await())
        }
        val phone = phone()
        phone.session.disconnect()
        assertEquals(1, phone.ended)
        assertEquals("disconnect", phone.type())
        assertTrue(phone.desk.isLeft())
        assertTrue("the screens asked for it", phone.isQuiet())
    }

    /**
     * AC-36, AC-44, AC-45: after a drop the phone resumes with its secret and the number of its last frame, gets what it missed
     * once, and proves at once that the new secret arrived.
     */
    @Test
    fun `a dropped link comes back`() = test {
        val phone = phone()
        val sent = phone.send("سلام")
        assertJson(Json("id" to 1, "type" to "send", "text" to "سلام", "timeZone" to ""), phone.desk.receive())
        phone.desk.send(text(4))
        assertEquals("text 4", phone.next())
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        assertTrue(phone.session.reconnecting)

        val resume = phone.back(connected("s2", 4).with("lastRequest" to 1, "running" to listOf(1)))
        assertJson(Json("type" to "resume", "secret" to "s1", "lastSeq" to 4), resume)
        phone.isUp()
        assertEquals("ping", phone.type())
        phone.desk.send(text(4))
        phone.desk.send(text(5))
        phone.desk.send(Json("seq" to 6, "type" to "done", "request" to 1))
        assertEquals("4 was shown already", "text 5", phone.next())
        assertNull(sent.await())
    }

    /** A request lost with the link fails and is never sent again; one that ended meanwhile is settled. */
    @Test
    fun `requests have one true outcome`() = test {
        val phone = phone()
        val taps = List(3) {
            phone.asked("type" to "decide", "token" to "t", "confirm" to true).also { phone.desk.receive() }
        }
        val list = phone.asked("type" to "conversations", "after" to null)
        phone.desk.receive()
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        assertEquals("a list is asked for again by the screen", "mobile.errors.unexpected", list.await())
        assertEquals(notArrived.key, phone.asked("type" to "stop").await())

        phone.back(connected("s2", 0).with("lastRequest" to 2))
        assertEquals(notArrived.key, taps[2].await())
        phone.isUp()
        phone.desk.send(Json("seq" to 1, "type" to "failed", "request" to 1, "message" to message("assistant.errors.cardExpired")))
        phone.desk.send(Json("type" to "pong"))
        assertEquals("assistant.errors.cardExpired", taps[0].await())
        assertNull("its answer is kept no more, but it ended", taps[1].await())
        assertEquals("ping", phone.type())
        assertTrue("nothing was sent again", phone.desk.isQuiet())
    }

    @Test
    fun `a download on the computer outlives the link of the phone that asked for it`() = test {
        val phone = phone()
        for ((id, end) in listOf(
            1 to Json("type" to "done"),
            2 to Json(
                "type" to "failed",
                "message" to Json("key" to "speechModel.errors.failed", "params" to Json("details" to "x")),
            ),
        )) {
            val installing = phone.asked("type" to "installSpeechModel")
            assertEquals("installSpeechModel", phone.type())
            phone.desk.dropLink()
            assertEquals("down", phone.next())
            phone.back(connected("s${id + 1}", id - 1).with("lastRequest" to id, "running" to listOf(id)))
            phone.isUp()
            assertEquals("ping", phone.type())
            phone.desk.send(Json("type" to "pong"))
            phone.desk.send(end.with("request" to id, "seq" to id))
            assertEquals(if (id == 1) null else "speechModel.errors.failed", installing.await())
        }
    }

    /**
     * FR-19, AC-74: once the screens dropped their content, no event passes before the conversation came anew, on the same link
     * or on the next one.
     */
    @Test
    fun `a dropped conversation comes anew`() = test {
        val phone = phone()
        phone.session.forgetConversation()
        assertJson(Json("id" to 1, "type" to "open", "conversation" to "c1"), phone.desk.receive())
        phone.desk.send(text(1))
        phone.desk.send(conversation("c1", "ended").with("type" to "conversation", "seq" to 2))
        phone.desk.send(Json("seq" to 3, "type" to "done", "request" to 1))
        assertEquals("conversation c1 ENDED", phone.next())
        assertTrue(phone.isQuiet())

        phone.desk.dropLink()
        assertEquals("down", phone.next())
        phone.session.forgetConversation()
        val resume = phone.back(connected("s2", 9).with("resumed" to false, "conversation" to conversation("c1", "gone")))
        assertNull(resume["lastSeq"])
        assertEquals("conversation c1 GONE", phone.next())
        phone.isUp()
        phone.desk.receive()
        // The next message starts a new one, and goes into it.
        val sent = phone.send("سلام")
        assertJson(Json("id" to 2, "type" to "newConversation"), phone.desk.receive())
        phone.desk.send(conversation("c2", "open").with("type" to "conversation", "seq" to 10))
        phone.desk.send(Json("seq" to 11, "type" to "done", "request" to 2))
        assertEquals("conversation c2 OPEN", phone.next())
        assertJson(Json("id" to 3, "type" to "send", "text" to "سلام", "timeZone" to ""), phone.desk.receive())
        phone.desk.send(Json("seq" to 12, "type" to "done", "request" to 3))
        assertNull(sent.await())
    }

    /** RC-5, AC-82: a refused newer secret falls back to the one before it, once; then the session is over. */
    @Test
    fun `the older secret is the way back`() = test {
        val phone = phone()
        phone.desk.dropLink()
        phone.next()
        phone.back(connected("s2", 0))
        phone.take(3)
        // No pong: whether the computer still counts s1 is not known.
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        val refused = Json("type" to "refused", "message" to message("mobile.ended.lost"))
        assertEquals("s2", phone.back(refused)["secret"])
        assertEquals("s1", phone.back(refused)["secret"])
        assertEquals("ended LINK_LOST", phone.next())
    }

    @Test
    fun `a phone removed on the computer while it was away does not come back`() = test {
        val phone = phone()
        phone.desk.dropLink()
        phone.next()
        phone.back(Json("type" to "refused", "message" to message("mobile.ended.byComputer")))
        assertEquals("ended BY_COMPUTER", phone.next())
    }

    /**
     * AC-78: another key or no open account at the computer's address, twice, means that its session is over; a computer that
     * does not answer may come back.
     */
    @Test
    fun `a closed account ends the session`() = test {
        val phone = phone()
        phone.answers += listOf(ReachedOther, ReachedNobody, ReachedOther)
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        assertTrue(phone.isQuiet(4000))
        phone.answers += ReachedOther
        phone.session.setAddresses(emptyList())
        assertEquals("ended COMPUTER_SESSION_ENDED", phone.next())
    }

    /**
     * AC-73, MC-2: 2 minutes in the background close the link, not the session: hours later it comes back, once the app is on
     * screen. A login that finished in the background is the same.
     */
    @Test
    fun `a locked phone comes back after hours`() = test {
        var now = 100_000L
        val phone = phone(clock = { now }, hiddenSince = now)
        assertTrue(phone.isQuiet())
        now += HIDDEN_LIMIT
        assertEquals("down", phone.next())
        now = 6 * 3_600_000L
        phone.answers += ReachedOpen(phone.link())
        assertTrue("not in the background", phone.isQuiet())
        phone.session.setVisible(true)
        assertEquals("s1", phone.desk.receive()["secret"])
        phone.desk.send(connected("s2", 0))
        phone.isUp()
    }

    /** FR-37: at most two pieces are ahead of the computer, so «توقف» and pings never wait for the rest. */
    @Test
    fun `an attachment goes in pieces`() = test {
        val phone = phone()
        val data = ByteArray(PIECE_BYTES * 3 + 7) { it.toByte() }
        val progress = ArrayList<Long>()
        val attached = async { failure { phone.session.attach(AttachmentKind.PHOTO, data, progress::add) } }
        assertJson(Json("id" to 1, "type" to "attach", "kind" to "photo", "size" to data.size), phone.desk.receive())
        val arrived = ByteArrayOutputStream()
        repeat(2) { arrived.write(phone.desk.receivePiece(1)) }
        assertTrue(phone.desk.isQuiet())
        phone.asked("type" to "stop")
        assertEquals("nothing else before the computer has a piece", "stop", phone.type())
        val told = ArrayList<Long>()
        while (arrived.size() < data.size) {
            told += (arrived.size() - PIECE_BYTES).toLong()
            phone.desk.send(Json("type" to "received", "request" to 1, "bytes" to told.last()))
            arrived.write(phone.desk.receivePiece(1))
        }
        assertArrayEquals(data, arrived.toByteArray())
        phone.desk.send(Json("seq" to 1, "type" to "done", "request" to 1))
        assertNull(attached.await())
        assertEquals(told, progress)
    }

    /** AC-103: an attachment ends with its link, and nothing is sent again by itself. A stopped one tells the computer. */
    @Test
    fun `an attachment ends with its link`() = test {
        val phone = phone()
        fun attach(size: Int) = async { failure { phone.session.attach(AttachmentKind.RECORDING, ByteArray(size)) {} } }
        val stopped = attach(PIECE_BYTES * 3)
        phone.desk.receive()
        repeat(2) { phone.desk.receivePiece(1) }
        assertEquals("one at a time", "mobile.errors.unexpected", attach(1).await())
        phone.session.dropAttachments()
        assertEquals(BridgeFailure.stopped.key, stopped.await())
        assertEquals("dropAttachments", phone.type())
        phone.desk.send(Json("seq" to 1, "type" to "failed", "request" to 1, "message" to message("mobile.errors.unexpected")))
        phone.desk.send(Json("seq" to 2, "type" to "done", "request" to 2))
        assertTrue("whoever stopped it knows", phone.isQuiet())

        val cut = attach(10)
        phone.desk.receive()
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        assertEquals(notArrived.key, cut.await())
        phone.back(connected("s2", 2))
        phone.take(3)
        assertEquals("ping", phone.type())
        assertTrue("nothing was sent again", phone.desk.isQuiet())
        phone.desk.dropLink()
        phone.next()
        assertEquals(notArrived.key, attach(10).await())
    }

    private fun Phone.sendFile(size: Int, really: Int = size): Promise<String?> =
        async { failure { session.sendFile("a", size.toLong(), MemoryFile(someBytes(really)), {}, {}) } }

    /** Nothing goes over before the computer says where the file goes, then two pieces ahead of what it has written. */
    @Test
    fun `a file goes to the computer`() = test {
        val phone = phone()
        val content = someBytes(PIECE_BYTES * 3 + 7)
        val told = ArrayList<Any>()
        val sent = async {
            failure {
                phone.session.sendFile("a.pdf", content.size.toLong(), MemoryFile(content), { told += "accepted" }, { told += it })
            }
        }
        assertJson(Json("id" to 1, "type" to "sendFile", "name" to "a.pdf", "size" to content.size), phone.desk.receive())
        assertTrue(phone.desk.isQuiet())
        phone.desk.send(Json("type" to "fileAccepted", "request" to 1))
        val arrived = ByteArrayOutputStream()
        repeat(2) { arrived.write(phone.desk.receivePiece(1)) }
        assertTrue(phone.desk.isQuiet())
        var written = PIECE_BYTES
        while (arrived.size() < content.size) {
            phone.desk.send(Json("type" to "received", "request" to 1, "bytes" to written))
            arrived.write(phone.desk.receivePiece(1))
            written += PIECE_BYTES
        }
        assertArrayEquals(content, arrived.toByteArray())
        phone.desk.send(Json("seq" to 1, "type" to "done", "request" to 1))
        assertNull(sent.await())
        assertEquals(listOf<Any>("accepted", PIECE_BYTES.toLong(), PIECE_BYTES * 2L), told)
    }

    @Test
    fun `a file that is not wanted, stopped, unreadable or cut does not arrive`() = test {
        val phone = phone()
        val declined = phone.sendFile(5)
        phone.desk.receive()
        assertEquals("one at a time", "mobile.errors.unexpected", phone.sendFile(1).await())
        phone.desk.send(Json("seq" to 1, "type" to "failed", "request" to 1, "message" to message("mobile.files.declined")))
        assertEquals("mobile.files.declined", declined.await())

        val stopped = phone.sendFile(5)
        phone.desk.receive()
        phone.session.stopSending()
        assertEquals(BridgeFailure.stopped.key, stopped.await())
        assertJson(Json("type" to "stopFile", "request" to 2), phone.desk.receive())
        phone.desk.send(Json("seq" to 2, "type" to "failed", "request" to 2, "message" to message("mobile.files.cancelled")))

        val shorter = phone.sendFile(5, really = 3)
        phone.desk.receive()
        phone.desk.send(Json("type" to "fileAccepted", "request" to 3))
        assertEquals("mobile.files.unreadable", shorter.await())
        assertJson(Json("type" to "stopFile", "request" to 3), phone.desk.receive())

        val cut = phone.sendFile(5)
        phone.desk.receive()
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        assertEquals("mobile.files.broken", cut.await())
    }

    /** Android cuts the network while its own screen asks for a file. */
    @Test
    fun `a file picked while the link was down waits for the next one`() = test {
        val phone = phone()
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        val stopped = phone.sendFile(5)
        assertEquals("one at a time", "mobile.errors.unexpected", phone.sendFile(5).await())
        phone.session.stopSending()
        assertEquals(BridgeFailure.stopped.key, stopped.await())

        val waiting = phone.sendFile(5)
        phone.back(connected("s2", 0))
        phone.isUp()
        assertEquals("ping", phone.type())
        assertEquals("sendFile", phone.type())
        phone.desk.send(Json("seq" to 1, "type" to "done", "request" to 1))
        assertNull(waiting.await())

        phone.desk.dropLink()
        assertEquals("down", phone.next())
        val ended = phone.sendFile(5)
        phone.session.disconnect()
        assertEquals("mobile.files.broken", ended.await())
    }

    @Test
    fun `a file picked in the background waits until the link proved itself`() = test {
        val phone = phone(clock = ::ticks)
        phone.session.setVisible(false)
        val waiting = phone.sendFile(5)
        assertTrue(phone.desk.isQuiet())
        phone.session.setVisible(true)
        assertEquals("ping", phone.type())
        assertTrue(phone.desk.isQuiet())
        phone.desk.send(Json("type" to "pong"))
        assertEquals("sendFile", phone.type())
        phone.desk.send(Json("seq" to 1, "type" to "done", "request" to 1))
        assertNull(waiting.await())
    }

    private fun Phone.takeFile(file: Long, target: MemoryTarget, onProgress: (Long) -> Unit = {}) =
        async { failure { session.takeFile(file, target, onProgress) } }

    private fun offerOf(file: Int, size: Int, name: String = "a") =
        Json("type" to "fileOffer", "file" to file, "name" to name, "size" to size)

    @Test
    fun `a file comes from the computer`() = test {
        val phone = phone()
        val content = someBytes(PIECE_BYTES + 9)
        phone.desk.send(offerOf(1, content.size, "a.pdf"))
        assertEquals("file 1 a.pdf ${content.size}", phone.next())
        assertTrue(phone.desk.isQuiet())
        val target = MemoryTarget()
        val progress = ArrayList<Long>()
        val taken = phone.takeFile(1, target, progress::add)
        assertJson(Json("type" to "takeFile", "file" to 1), phone.desk.receive())
        phone.desk.sendPiece(1, content.copyOf(PIECE_BYTES))
        phone.desk.sendPiece(1, content.copyOfRange(PIECE_BYTES, content.size))
        for (bytes in listOf(PIECE_BYTES, content.size)) {
            assertJson(Json("type" to "fileReceived", "file" to 1, "bytes" to bytes), phone.desk.receive())
        }
        assertJson(Json("type" to "fileEnded", "file" to 1, "end" to "saved"), phone.desk.receive())
        assertNull(taken.await())
        assertArrayEquals(content, target.content)
        assertEquals(true to false, target.finished to target.discarded)
        assertEquals(listOf(PIECE_BYTES.toLong(), content.size.toLong()), progress)

        // An empty one has no pieces.
        phone.desk.send(offerOf(2, 0, "b"))
        assertEquals("file 2 b 0", phone.next())
        val empty = MemoryTarget()
        assertNull(phone.takeFile(2, empty).await())
        assertTrue(empty.finished)
    }

    @Test
    fun `an unfinished file from the computer is deleted, however it ends`() = test {
        val phone = phone()
        var number = 0
        lateinit var target: MemoryTarget
        suspend fun take(full: Boolean = false): Promise<String?> {
            phone.desk.send(offerOf(++number, 10))
            phone.next()
            target = MemoryTarget().also { it.full = full }
            val taken = phone.takeFile(number.toLong(), target)
            assertEquals("takeFile", phone.type())
            phone.desk.sendPiece(number.toLong(), someBytes(4))
            if (!full) assertEquals("fileReceived", phone.type())
            return taken
        }

        suspend fun ends(taken: Promise<String?>, key: String, told: String?) {
            assertEquals(key, taken.await())
            assertEquals(true to false, target.discarded to target.finished)
            if (told != null) assertJson(Json("type" to "fileEnded", "file" to number, "end" to told), phone.desk.receive())
        }

        var taken = take()
        phone.session.stopTaking()
        ends(taken, BridgeFailure.stopped.key, "cancelled")
        // One that was on its way already.
        phone.desk.sendPiece(number.toLong(), someBytes(4))

        ends(take(full = true), "mobile.files.failed", "failed")

        taken = take()
        phone.desk.sendPiece(number.toLong(), someBytes(7))
        ends(taken, "mobile.files.failed", "failed")

        taken = take()
        phone.desk.send(Json("type" to "fileWithdrawn", "file" to number, "message" to message("mobile.files.unreadable")))
        ends(taken, "mobile.files.unreadable", null)

        taken = take()
        phone.desk.dropLink()
        ends(taken, "mobile.files.broken", null)
        assertEquals("down", phone.next())
    }

    @Test
    fun `an offered file is declined or withdrawn`() = test {
        val phone = phone()
        suspend fun offer(file: Int) {
            phone.desk.send(offerOf(file, 1))
            assertEquals("file $file a 1", phone.next())
        }
        offer(1)
        phone.session.declineFile(1)
        assertJson(Json("type" to "fileEnded", "file" to 1, "end" to "declined"), phone.desk.receive())

        offer(2)
        phone.desk.send(Json("type" to "fileWithdrawn", "file" to 2, "message" to message("mobile.files.cancelled")))
        assertEquals("no file 2 mobile.files.cancelled", phone.next())
        val target = MemoryTarget()
        assertEquals("the place came too late", "mobile.files.broken", phone.takeFile(2, target).await())
        assertTrue(target.discarded)
    }

    /** Android cuts the network while its own screen asks where to save the file. */
    @Test
    fun `an offer without an answer outlives its link`() = test {
        val phone = phone()
        var links = 1
        suspend fun drop() {
            phone.desk.dropLink()
            assertEquals("down", phone.next())
        }

        /** The next link, where [open] is the offer still open; what the screens get after its state. */
        suspend fun back(open: Int?) {
            val offer = open?.let { Json("file" to it, "name" to "a", "size" to 0) }
            phone.back(connected("s${++links}", 0).with("fileOffer" to offer))
            phone.isUp()
        }

        suspend fun pinged() = assertEquals("ping", phone.type())

        // The place was chosen while the link was down.
        phone.desk.send(offerOf(1, 0))
        assertEquals("file 1 a 0", phone.next())
        drop()
        var target = MemoryTarget()
        var taken = phone.takeFile(1, target)
        back(1)
        pinged()
        assertJson(Json("type" to "takeFile", "file" to 1), phone.desk.receive())
        assertNull(taken.await())
        assertTrue(target.finished)
        assertEquals("saved", phone.desk.receive()["end"])

        // The phone never got the offer itself; the computer took it back during the next break.
        drop()
        back(2)
        assertEquals("file 2 a 0", phone.next())
        pinged()
        drop()
        target = MemoryTarget()
        taken = phone.takeFile(2, target)
        back(null)
        assertEquals("no file 2 mobile.files.broken", phone.next())
        assertEquals("mobile.files.broken", taken.await())
        assertTrue(target.discarded)

        // Declined, or stopped after the choice, while nobody could be told.
        for (file in 3..4) {
            drop()
            back(file)
            assertEquals("file $file a 0", phone.next())
            pinged()
            drop()
            if (file == 3) {
                phone.session.declineFile(3)
            } else {
                target = MemoryTarget()
                taken = phone.takeFile(4, target)
                phone.session.stopTaking()
                assertEquals(BridgeFailure.stopped.key, taken.await())
                assertTrue(target.discarded)
            }
            back(file)
            assertJson(Json("type" to "fileEnded", "file" to file, "end" to "declined"), phone.desk.receive())
            pinged()
            assertTrue(phone.isQuiet())
        }
    }

    /** FR-27: the computer goes on listening while the link is down, and what it heard comes after it. */
    @Test
    fun `a text that was heard while the link was down arrives`() = test {
        val phone = phone()
        val asked = async { phone.session.request(Json("type" to "transcribe", "attachment" to 1, "timeZone" to "")) }
        phone.desk.receive()
        phone.desk.dropLink()
        assertEquals("down", phone.next())
        phone.back(connected("s2", 5).with("lastRequest" to 1))
        phone.desk.send(Json("seq" to 4, "type" to "transcript", "request" to 1, "text" to "heard"))
        phone.desk.send(Json("seq" to 5, "type" to "done", "request" to 1))
        phone.desk.send(Json("type" to "pong"))
        assertEquals("heard", asked.await())
    }

    /** Android may cut a sleeping phone's link without a word: back on screen it is asked, and given up soon. */
    @Test
    fun `a silent link is given up when the app returns`() = test {
        val phone = phone(clock = ::ticks)
        phone.session.setVisible(false)
        phone.session.setVisible(true)
        assertEquals("down", phone.next(PROOF_TIME * 2))
    }

    @Test
    fun `a frame this app cannot read drops the link, and the conversation comes anew`() = test {
        for (frame in listOf(
            "{\"seq\":1,\"type\":\"assistant\",\"conversation\":\"c1\",\"event\":{\"kind\":\"text\"}}",
            "{\"type\":\"somethingNew\"}",
            "{\"type\":\"done\"}",
            "[1]",
            "no json",
        )) {
            val phone = phone()
            phone.desk.sendText(frame)
            assertEquals(frame, "down", phone.next())
            val resume = phone.back(connected("s2", 5).with("resumed" to false))
            assertEquals(frame, "s1" to null, resume["secret"] to resume["lastSeq"])
            assertEquals("conversation null null", phone.next())
        }
    }

    @Test
    fun `a chooser says what it asks, without a word it asks which patient`() {
        for ((asks, expected) in listOf(
            null to ChooserAsks.WHICH_PATIENT,
            "whichPatient" to ChooserAsks.WHICH_PATIENT,
            "meantPatient" to ChooserAsks.MEANT_PATIENT,
            "meantDoctor" to ChooserAsks.MEANT_DOCTOR,
        )) {
            val card = Json("type" to "chooser", "asks" to asks, "rows" to emptyList<Json>(), "noneToken" to "n")
            val event = eventFrom(Json("kind" to "card", "callId" to "x", "card" to card), mayCreatePatients = false)
            assertEquals(expected, ((event as CardEvent).card as ChooserCard).asks)
        }
    }

    @Test
    fun `what a newer computer shows is not an error`() = test {
        val phone = phone()
        for (event in listOf(
            Json("kind" to "new", "more" to 1),
            Json("kind" to "card", "callId" to "x", "card" to Json("type" to "new")),
        )) phone.desk.send(Json("type" to "assistant", "conversation" to "c1", "event" to event))
        assertEquals(listOf("UnknownEvent", "CardEvent"), phone.take(2))
    }

    @Test
    fun `ending it while it comes back closes the new link too`() = test {
        val phone = phone()
        phone.desk.dropLink()
        phone.next()
        phone.answers += ReachedOpen(phone.link())
        phone.desk.receive()
        phone.session.disconnect()
        phone.desk.send(connected("s2", 0))
        assertEquals("disconnect", phone.type())
        assertTrue(phone.desk.isLeft())
        assertEquals(1, phone.ended)
        assertTrue(phone.isQuiet())
    }
}
