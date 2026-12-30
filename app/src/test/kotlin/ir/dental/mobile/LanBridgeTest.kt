package ir.dental.mobile

import ir.dental.mobile.async.async
import ir.dental.mobile.async.delay
import ir.dental.mobile.bridge.*
import ir.dental.mobile.link.*
import ir.dental.mobile.support.*
import org.junit.Assert.*
import org.junit.Test

private class Finder(override var addresses: List<String>) : ComputerFinder {
    var changed: (() -> Unit)? = null

    /** Whether it looks for computers now. */
    val runs get() = changed != null

    override fun start(changed: () -> Unit) {
        this.changed = changed
    }

    override fun stop() {
        changed = null
    }
}

private val Address.text get() = "$host:$port"

private fun message(key: String) = Json("key" to key)

private fun connected(vararg more: Pair<String, Any?>) = Json(
    *arrayOf(
        "type" to "connected",
        "computer" to "DESKTOP-TEST",
        "resumeSecret" to "s1",
        "resumed" to false,
        "lastSeq" to 0,
        "lastRequest" to 0,
        "running" to emptyList<Int>(),
        "offline" to false,
        "canCreatePatients" to true,
        "photos" to 0,
        "voice" to false,
        "conversation" to null,
    ),
    *more,
)

private val firstKey = "a1".repeat(32)
private val secondKey = "b2".repeat(32)

/** The whole client against a computer of the test, over real sockets on loopback. */
private class BridgeScene(val cleanup: Cleanup, val computer: TestComputer) {
    val finder = Finder(listOf(computer.at.text))
    val keys = MemoryKeys()
    val bridge = LanBridge(finder, testComputers(keys), ::ticks)
    val closings = ArrayList<QrCloseReason?>()
    val states = ArrayList<Discovery>()

    init {
        bridge.qrClosed.listen(closings::add)
        bridge.discovery.listen(states::add)
    }

    suspend fun until(test: () -> Boolean) {
        val started = ticks()
        while (!test()) {
            if (ticks() - started > 8000) throw AssertionError("it never came")
            delay(10)
        }
    }

    /** Searches once; returns the state that ends "searching". */
    suspend fun search(): Discovery {
        delay(1)
        states.clear()
        finder.changed!!()
        until { states.isNotEmpty() && states.last().status != DiscoveryStatus.SEARCHING }
        return states.last()
    }

    /** The computer's end of the next link that asks for something; those of a search only ask who is there. */
    suspend fun asking(): Pair<Desk, Json> {
        while (true) {
            val desk = computer.next()
            try {
                return desk to desk.receive()
            } catch (_: LinkBroken) {
                // Closed after the welcome.
            }
        }
    }

    class LoggedIn(val session: Session, val desk: Desk, val events: List<SessionEvent>)

    suspend fun login(key: String? = null, newKey: String? = null, answer: Json = connected("phoneKey" to newKey)): LoggedIn {
        val outcome = async { bridge.login("user10", "secret") }
        val (desk, frame) = asking()
        assertJson(
            Json(
                "type" to "login",
                "username" to "user10",
                "password" to "secret",
                "device" to "Test Phone",
                "phone" to testPhone,
                "key" to key,
            ),
            frame,
        )
        desk.send(answer)
        val session = (outcome.await() as Connected).session
        val events = ArrayList<SessionEvent>()
        session.events.listen(events::add)
        return LoggedIn(session, desk, events)
    }

    /** The colleague logs in with the password and disconnects: the computer knows the phone now. */
    suspend fun getKnown() = bridge.disconnect(login(newKey = firstKey).session)

    /** The computer takes the attachment of request [id], [size] bytes long. */
    suspend fun take(desk: Desk, id: Long, kind: String, size: Int) {
        assertJson(Json("id" to id, "type" to "attach", "kind" to kind, "size" to size), desk.receive())
        assertEquals(size, desk.receivePiece(id).size)
        desk.send(Json("type" to "received", "request" to id, "bytes" to size))
        desk.done(id)
    }

    fun Desk.done(id: Any?) = send(Json("type" to "done", "request" to id))

    fun Desk.fails(id: Any?, message: Json) = send(Json("type" to "failed", "request" to id, "message" to message))

    fun Desk.opensA() = send(
        Json(
            "type" to "conversation",
            "id" to "a",
            "state" to "open",
            "messages" to emptyList<Json>(),
            "from" to 1,
            "more" to false,
            "live" to emptyList<Json>(),
        ),
    )
}

private fun bridgeScene(work: suspend BridgeScene.() -> Unit) = test {
    val bridgeScene = BridgeScene(this, start(TestCertificate()))
    after {
        bridgeScene.bridge.closeQr()
        bridgeScene.bridge.setVisible(false)
    }
    bridgeScene.work()
}

private fun Cleanup.start(certificate: TestCertificate) = TestComputer(certificate).also { after { it.stop() } }

class LanBridgeTest {
    @Test
    fun `the list has the computers whose colleague may use the phone`() = bridgeScene {
        val state = search()
        assertEquals(DiscoveryStatus.FOUND, state.status)
        assertEquals("Test User" to "DESKTOP-TEST", state.computers.single().let { it.fullName to it.hostname })
        states.clear()
        // The same answer again is not told.
        finder.changed!!()
        repeat(2) { computer.next() }
        delay(200)
        assertTrue(states.isEmpty())

        computer.mobileAllowed = false
        val without = search()
        assertEquals(DiscoveryStatus.FOUND to 0, without.status to without.computers.size)
        computer.certificate = null
        assertEquals(DiscoveryStatus.NO_ACCOUNT, search().status)
        computer.version = BRIDGE_VERSION + 1
        val other = search()
        assertEquals(DiscoveryStatus.OTHER_VERSION to OtherVersion.PHONE_OLDER, other.status to other.otherVersion)
    }

    @Test
    fun `a session says whether its computer is in demo mode`() = bridgeScene {
        assertFalse(login().session.isDemo)
        computer.certificate = TestCertificate(demo = true, username = "demo")
        val outcome = async { bridge.login("demo", "demo") }
        val (desk, _) = asking()
        desk.send(connected())
        assertTrue((outcome.await() as Connected).session.isDemo)
    }

    @Test
    fun `a login opens a session, and the search stops until it ends`() = bridgeScene {
        val login = login()
        assertEquals("Test User" to "DESKTOP-TEST", login.session.fullName to login.session.hostname)
        assertNull(login.session.conversation)
        until { !finder.runs }
        login.desk.send(Json("type" to "ended", "message" to message("mobile.ended.replaced")))
        until { login.events.isNotEmpty() }
        assertEquals(EndReason.REPLACED, (login.events.single() as SessionEnded).reason)
        assertTrue(finder.runs)
        assertEquals(BridgeFailure.unexpected.key, failure { bridge.stopTurn() })
    }

    /** MC-10. */
    @Test
    fun `a new login ends the old session first, without a word to its screens`() = bridgeScene {
        val old = login()
        val new = login()
        assertEquals("disconnect", old.desk.receive()["type"])
        assertTrue(old.events.isEmpty())
        bridge.disconnect(old.session)
        val stopping = async { bridge.stopTurn() }
        assertEquals("only its own session", "stop", new.desk.receive()["type"])
        new.desk.done(1)
        stopping.await()
        bridge.disconnect(new.session)
        assertEquals("disconnect", new.desk.receive()["type"])
    }

    @Test
    fun `a computer whose answer has another shape is no login`() = bridgeScene {
        val outcome = async { failure { bridge.login("user10", "secret") } }
        val (desk, _) = asking()
        desk.send(connected("running" to "x"))
        assertEquals(BridgeFailure.unexpected.key, outcome.await())
        assertTrue(desk.isLeft())
    }

    @Test
    fun `every request has the form the computer reads`() = bridgeScene {
        val desk = login().desk
        var id = 0L
        val asks = listOf<Pair<suspend () -> Unit, Json>>(
            suspend { bridge.newConversation() } to Json("type" to "newConversation"),
            suspend { bridge.stopTurn() } to Json("type" to "stop"),
            suspend { bridge.decide("t", false) } to Json("type" to "decide", "token" to "t", "confirm" to false),
            suspend { bridge.pay("t", "card", true) } to Json(
                "type" to "decide",
                "token" to "t",
                "confirm" to true,
                "payment" to Json("method" to "card", "advance" to true),
            ),
            suspend { bridge.undo("t") } to Json("type" to "undo", "token" to "t"),
            suspend { bridge.recheck("t") } to Json("type" to "recheck", "token" to "t"),
            suspend { bridge.retryTurn() } to Json("type" to "retry"),
            suspend { bridge.installSpeechModel() } to Json("type" to "installSpeechModel"),
            suspend { bridge.openConversation("a") } to Json("type" to "open", "conversation" to "a"),
            suspend { bridge.deleteConversation("a") } to Json("type" to "delete", "conversation" to "a"),
        )
        for ((ask, frame) in asks) {
            val asked = async(ask)
            assertJson(frame.after("id" to ++id), desk.receive())
            desk.done(id)
            asked.await()
        }
        // Those that read are answered with what came for them.
        val page = async { bridge.conversations(ListedConversation("a", "", 70)) }
        val part = async { bridge.messagesBefore("a", 5) }
        assertJson(
            Json("id" to ++id, "type" to "conversations", "after" to Json("updatedAt" to 70, "id" to "a")),
            desk.receive(),
        )
        assertJson(Json("id" to ++id, "type" to "messages", "conversation" to "a", "before" to 5), desk.receive())
        desk.send(
            Json(
                "type" to "messages",
                "request" to id,
                "messages" to listOf(Json("kind" to "assistant", "text" to "x", "createdAt" to 1, "images" to 0)),
                "from" to 4,
                "more" to true,
            ),
        )
        desk.done(id)
        desk.send(
            Json(
                "type" to "conversations",
                "request" to id - 1,
                "items" to listOf(Json("id" to "b", "title" to "B", "updatedAt" to 60)),
                "more" to false,
            ),
        )
        desk.done(id - 1)
        assertEquals(4 to true, part.await().let { it.from to it.more })
        assertEquals(60L, page.await().items.single().updatedAt)
    }

    @Test
    fun `a refused delete says why`() = bridgeScene {
        val desk = login().desk
        val deleting = async { assertFails<BridgeFailure> { bridge.deleteConversation("a") } }
        desk.receive()
        desk.fails(1, Json("key" to "assistant.errors.deleteWhileRunning", "params" to Json("count" to 2)))
        val failure = deleting.await()
        assertEquals("assistant.errors.deleteWhileRunning" to mapOf("count" to "2"), failure.key to failure.values)
    }

    @Test
    fun `what the computer takes besides text may change`() = bridgeScene {
        val login = login()
        val events = login.events
        fun tell(vararg more: Pair<String, Any?>) = login.desk.send(
            Json("type" to "connectivity", "offline" to false, "canCreatePatients" to true, "photos" to 3, *more),
        )
        tell("voice" to true)
        until { events.size == 2 }
        val media = (events.last() as MediaAccessChanged).media
        assertEquals(Triple(3, true, null), Triple(media.photos, media.voice, media.speech))

        // What the computer lacks for speech, and how far its download is.
        for ((offer, downloading) in listOf(Json("version" to "1.0.0", "size" to 5) to 40, null to null)) {
            val before = events.size
            val installed = offer == null
            tell("voice" to installed, "speechModel" to Json("installed" to installed, "offer" to offer, "downloading" to downloading))
            until { events.size == before + 2 }
            val speech = (events.last() as MediaAccessChanged).media.speech!!
            assertEquals(installed to downloading, speech.installed to speech.downloading)
            assertEquals(offer?.let { "1.0.0" to 5L }, speech.offer?.let { it.version to it.size })
        }
    }

    /** FR-37. */
    @Test
    fun `photos go ahead of their message, which names them`() = bridgeScene {
        val desk = login().desk
        val progress = ArrayList<Double>()
        val sending = async { bridge.sendTurn("look", listOf(ByteArray(30), ByteArray(10)), progress::add) }
        take(desk, 1, "photo", 30)
        take(desk, 2, "photo", 10)
        // The first message of a session starts its conversation.
        assertJson(Json("id" to 3, "type" to "newConversation"), desk.receive())
        desk.opensA()
        desk.done(3)
        assertJson(
            Json("id" to 4, "type" to "send", "text" to "look", "timeZone" to "", "photos" to listOf(1, 2)),
            desk.receive(),
        )
        desk.done(4)
        sending.await()
        assertEquals(0.0 to 1.0, progress.first() to progress.last())
        assertTrue(0.75 in progress)
        assertEquals(progress.sorted(), progress)

        // Without photos nothing of them is named.
        val words = async { bridge.sendTurn("words") }
        assertJson(Json("id" to 5, "type" to "send", "text" to "words", "timeZone" to ""), desk.receive())
        desk.done(5)
        words.await()
    }

    /** FR-27. */
    @Test
    fun `a recording becomes text, also before the first message`() = bridgeScene {
        val desk = login().desk
        val transcribing = async { bridge.transcribe(AttachmentKind.RECORDING, ByteArray(9)) {} }
        take(desk, 1, "recording", 9)
        assertEquals("newConversation", desk.receive()["type"])
        desk.opensA()
        desk.done(2)
        assertJson(Json("id" to 3, "type" to "transcribe", "attachment" to 1, "timeZone" to ""), desk.receive())
        desk.send(Json("type" to "transcript", "request" to 3, "text" to "heard"))
        desk.done(3)
        assertEquals("heard", transcribing.await())
        val dropping = async { bridge.discardTranscript() }
        assertJson(Json("id" to 4, "type" to "discardTranscript"), desk.receive())
        desk.done(4)
        dropping.await()

        // «توقف» while the computer listens is the computer's to answer.
        val stopped = async { failure { bridge.transcribe(AttachmentKind.AUDIO_FILE, ByteArray(9)) {} } }
        take(desk, 5, "audioFile", 9)
        assertEquals("transcribe", desk.receive()["type"])
        val stopping = async { bridge.stopTurn() }
        assertJson(Json("id" to 7, "type" to "stop"), desk.receive())
        desk.fails(6, message(BridgeFailure.stopped.key))
        desk.done(7)
        stopping.await()
        assertEquals(BridgeFailure.stopped.key, stopped.await())
    }

    @Test
    fun `photos that are stopped or refused take their message with them`() = bridgeScene {
        val desk = login().desk
        val photos = listOf(ByteArray(9), ByteArray(9))
        val stopped = async { failure { bridge.sendTurn("x", photos) } }
        take(desk, 1, "photo", 9)
        assertEquals(2L, desk.receive()["id"])
        desk.receivePiece(2)
        assertEquals("one at a time", BridgeFailure.unexpected.key, failure { bridge.sendTurn("y", photos) })
        bridge.stopTurn()
        assertEquals(BridgeFailure.stopped.key, stopped.await())
        assertJson(Json("id" to 3, "type" to "dropAttachments"), desk.receive())
        desk.done(3)

        val refused = async { failure { bridge.sendTurn("x", photos) } }
        take(desk, 4, "photo", 9)
        desk.receive()
        desk.receivePiece(5)
        desk.fails(5, Json("key" to "mobile.photos.max", "params" to Json("number" to 1)))
        assertEquals("mobile.photos.max", refused.await())
        assertEquals("the first one is not kept there", "dropAttachments", desk.receive()["type"])
        assertTrue("no message without its photos", desk.isQuiet())
    }

    @Test
    fun `while the link is down the computer is searched for, and the conversation comes anew`() = bridgeScene {
        val login = login()
        val events = login.events
        until { !finder.runs }
        // Its address changes with the link.
        val moved = TestComputer().also { cleanup.after { it.stop() } }
        computer.stop()
        login.desk.dropLink()
        until { finder.runs }
        until { events.isNotEmpty() }
        assertTrue((events.single() as LinkChanged).reconnecting)
        bridge.forgetConversation()
        finder.addresses = listOf(moved.at.text)
        finder.changed!!()
        val back = moved.next()
        assertJson(Json("type" to "resume", "secret" to "s1", "lastSeq" to null), back.receive())
        back.send(
            connected(
                "conversation" to Json(
                    "id" to "a",
                    "state" to "busy",
                    "messages" to emptyList<Json>(),
                    "from" to 1,
                    "more" to false,
                    "live" to listOf(
                        Json("kind" to "sent", "text" to "x", "images" to 2),
                        Json("kind" to "sent", "text" to "y"),
                    ),
                ),
            ),
        )
        until { !finder.runs }
        until { events.any { it is ConversationOpened } }
        val view = events.filterIsInstance<ConversationOpened>().single().conversation!!
        assertEquals("a" to ConversationState.BUSY, view.id to view.state)
        assertEquals(listOf(2, 0), view.live.map { (it as SentEvent).photos })
    }

    @Test
    fun `a computer suggests what to ask, and an older one is not asked`() = bridgeScene {
        val old = login()
        val read = ArrayList<List<Suggestion>>()
        bridge.suggestions(read::add)
        assertTrue(read.isEmpty())
        bridge.disconnect(old.session)

        val desk = login(answer = connected("suggestions" to true)).desk
        var asked = async { bridge.suggestions(read::add) }
        val frame = desk.receive()
        assertEquals("suggestions", frame["type"])
        for (items in listOf(
            listOf(
                Json("kind" to "doctorToday", "doctor" to "D"),
                Json("kind" to "tomorrow"),
                Json("kind" to "nextAppointment", "patient" to "P"),
                Json("kind" to "book", "patient" to "Q", "doctor" to null),
            ),
            listOf(
                Json("kind" to "text", "text" to " One\n line "),
                Json("kind" to "of a newer computer", "x" to 1),
                Json("kind" to "text", "text" to " "),
                Json("kind" to "text", "text" to "x".repeat(201)),
            ),
        )) desk.send(Json("type" to "suggestions", "request" to frame["id"], "items" to items))
        desk.send(Json("type" to "done", "request" to frame["id"], "seq" to 1))
        asked.await()
        assertEquals(2, read.size)
        val (day, tomorrow, next, book) = read.first()
        assertEquals("D" to false, (day as DaySuggestion).let { it.doctor to it.tomorrow })
        assertEquals(null to true, (tomorrow as DaySuggestion).let { it.doctor to it.tomorrow })
        assertEquals("P", (next as NextAppointmentSuggestion).patient)
        assertEquals("Q" to null, (book as BookSuggestion).let { it.patient to it.doctor })
        assertEquals("One line", (read.last().single() as TextSuggestion).text)

        // Only the end of it came.
        read.clear()
        asked = async { bridge.suggestions(read::add) }
        desk.send(Json("type" to "done", "request" to desk.receive()["id"], "seq" to 2))
        asked.await()
        assertTrue(read.isEmpty())
    }

    @Test
    fun `a scanned code opens a session`() = bridgeScene {
        getKnown()
        val id = search().computers.single().id
        val requested = async { bridge.requestQr(id) }
        val (desk, frame) = asking()
        assertJson(Json("type" to "qrRequest", "key" to firstKey, "phone" to testPhone), frame)
        desk.send(Json("type" to "qrShown"))
        assertEquals(QrRequestOutcome.SHOWN, requested.await())
        assertSame(QrWrongComputer, bridge.submitQr("foreign"))
        val submitted = async { bridge.submitQr("DQR1.${"a".repeat(32)}.$id") }
        assertJson(Json("type" to "qrSubmit", "code" to "a".repeat(32)), desk.receive())
        desk.send(connected())
        val session = (submitted.await() as QrConnected).session
        assertEquals("Test User" to "DESKTOP-TEST", session.fullName to session.hostname)
        assertTrue(closings.isEmpty())
        bridge.disconnect(session)
        assertEquals("disconnect", desk.receive()["type"])
    }

    @Test
    fun `the scanner hears why the computer closed the code, but not of one the colleague left`() = bridgeScene {
        getKnown()
        val id = search().computers.single().id
        suspend fun show(): Desk {
            val requested = async { bridge.requestQr(id) }
            val (desk, _) = asking()
            desk.send(Json("type" to "qrShown"))
            requested.await()
            return desk
        }
        for ((key, expected) in listOf(
            "mobile.errors.qrInvalid" to QrCloseReason.EXPIRED,
            "mobile.errors.qrCancelled" to QrCloseReason.CANCELLED_ON_COMPUTER,
            "mobile.errors.other" to null,
        )) {
            closings.clear()
            show().send(Json("type" to "refused", "message" to message(key)))
            until { closings.isNotEmpty() }
            assertEquals(listOf(expected), closings)
        }
        closings.clear()
        val desk = show()
        bridge.closeQr()
        assertTrue(desk.isLeft())
        assertTrue(closings.isEmpty())
    }

    @Test
    fun `a computer shows a code only to a phone it knows`() = bridgeScene {
        // Never logged in with the password there: nothing is asked of it.
        var listed = search().computers.single()
        assertFalse(listed.known)
        assertEquals(QrRequestOutcome.LOGIN_FIRST, bridge.requestQr(listed.id))
        assertNull(keys.kept)

        getKnown()
        assertTrue(search().computers.single().known)

        // Its own login key changes with every login, and it still is the same computer. Another colleague there is not.
        computer.certificate = TestCertificate(secret = 6)
        assertTrue(search().computers.single().known)
        computer.certificate = TestCertificate(user = 11)
        assertFalse(search().computers.single().known)
        computer.certificate = TestCertificate()
        search()

        // The next login shows the key it has, and gets another.
        bridge.disconnect(login(key = firstKey, newKey = secondKey).session)

        // The computer forgot the phone: so does the phone.
        listed = search().computers.single()
        val requested = async { bridge.requestQr(listed.id) }
        val (desk, frame) = asking()
        assertJson(Json("type" to "qrRequest", "key" to secondKey, "phone" to testPhone), frame)
        desk.send(Json("type" to "refused", "message" to message("mobile.errors.phoneUnknown")))
        assertEquals(QrRequestOutcome.LOGIN_FIRST, requested.await())
        until { states.lastOrNull()?.computers?.any { !it.known } == true }
        assertEquals(QrRequestOutcome.LOGIN_FIRST, bridge.requestQr(listed.id))
    }

    @Test
    fun `a computer that shows no code`() = bridgeScene {
        getKnown()
        val id = search().computers.single().id
        for ((key, outcome) in listOf("mobile.errors.qrBusy" to QrRequestOutcome.BUSY, "mobile.errors.other" to null)) {
            val requested = async { runCatching { bridge.requestQr(id) } }
            val (desk, _) = asking()
            desk.send(Json("type" to "refused", "message" to message(key)))
            val answer = requested.await()
            assertEquals(outcome, answer.getOrNull())
            if (outcome == null) assertSame(BridgeFailure.unexpected, answer.exceptionOrNull())
        }
        // The list is asked again before the screen says it was refreshed (FR-10).
        states.clear()
        computer.certificate = null
        assertEquals(QrRequestOutcome.UNAVAILABLE, bridge.requestQr(id))
        until { states.isNotEmpty() }
        assertEquals(DiscoveryStatus.NO_ACCOUNT, states.single().status)
    }
}
