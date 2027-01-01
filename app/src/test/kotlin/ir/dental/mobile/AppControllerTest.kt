package ir.dental.mobile

import ir.dental.mobile.assistant.*
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.async
import ir.dental.mobile.bridge.*
import ir.dental.mobile.platform.*
import ir.dental.mobile.support.*
import ir.dental.mobile.update.Updates
import org.junit.Assert.*
import org.junit.Test

private val known = Computer("pc-1", "Colleague", "PC-1", known = true)
private val stranger = Computer("pc-2", "Other", "PC-2", known = false)
private const val MINUTE = 60_000L

private class AppScene {
    var bridge = ManualBridge()
    val camera = FakeCamera()
    val files = FakeFiles()
    val media = FakeMedia()
    var now = 60 * MINUTE
    val updater = FakeUpdater()
    val app = AppController(bridge, camera, files, media, Updates(updater) { now }, clock = { now })

    /** The app comes on screen, and the server offers [version]. */
    suspend fun offers(version: String, required: Boolean = false) {
        updater.found = done(newVersion(version, required))
        app.onVisible()
        settle()
    }

    val chat get() = app.chat
    val items get() = chat.items

    /** What the bridge was asked after the login. */
    val asked get() = bridge.calls.drop(1)

    fun logins(session: Session = bridge.newSession()) {
        bridge.loginAnswer = done(Connected(session))
    }

    suspend fun connect() {
        logins()
        app.login("user", "password").await()
        settle()
        assertEquals(AppScreen.ASSISTANT, app.screen)
    }

    suspend fun happens(vararg events: SessionEvent) {
        events.forEach(bridge.sessionEvents::add)
        settle()
    }

    suspend fun say(event: AssistantEvent) = happens(AssistantUpdate(event))

    suspend fun link(down: Boolean) = happens(LinkChanged(down))

    suspend fun ends(reason: EndReason = EndReason.LINK_LOST) = happens(SessionEnded(reason))

    suspend fun found(vararg computers: Computer) {
        bridge.discovery.add(Discovery(DiscoveryStatus.FOUND, computers.asList()))
        settle()
    }

    /** Asks for a code, which the computer shows. */
    suspend fun openScanner() {
        app.openQrList()
        bridge.qrAnswer = done(QrRequestOutcome.SHOWN)
        app.pickComputer(known)
        settle()
        assertEquals(AppScreen.SCANNER, app.screen)
    }

    /** Shows conversation [id]. */
    suspend fun show(id: String, state: ConversationState = ConversationState.OPEN, vararg live: AssistantEvent) =
        happens(ConversationOpened(ConversationView(id, state, live = live.asList())))

    suspend fun openList(more: Boolean = false) {
        bridge.pageAnswer = done(ConversationPage(listOf(a, b), more))
        app.openChats()
        settle()
        assertEquals(AppScreen.CHATS, app.screen)
        assertEquals(listOf(a, b), app.chats.items)
    }

    fun assertWiped(reason: EndReason?) {
        assertEquals(AppScreen.CONNECT, app.screen)
        assertNull(app.session)
        assertTrue(chat.isEmpty)
        assertEquals("", app.username)
        assertEquals("", app.draft.text)
        assertFalse(app.running || app.reconnecting || app.computerOffline)
        assertNull(app.turnError)
        assertTrue(app.attachments.photos.isEmpty())
        assertNull(app.attachments.voice)
        assertEquals(reason, app.endReason)
    }

    val a = ListedConversation("a", "A", 2)
    val b = ListedConversation("b", "B", 1)
}

private fun appScene(work: suspend AppScene.() -> Unit) = test { AppScene().work() }

private val card = ConfirmCard("t", CardAction.CREATE, PatientView("p", "a", "b"))

class AppControllerTest {
    // New versions of the app.

    @Test
    fun `a required version ends the session at once and lets nobody in`() = appScene {
        connect()
        app.draft.text = "text"
        offers("1.1.0", required = true)
        assertWiped(null)
        assertEquals(1, asked.count { it == "disconnect" })
        assertTrue(app.updates.required)
    }

    @Test
    fun `a login that a required version overtakes is ended on the computer`() = appScene {
        val login = app.login("user", "password")
        offers("1.1.0", required = true)
        bridge.loginAnswer.complete(Connected(bridge.newSession()))
        login.await()
        assertNull(app.session)
        assertEquals("disconnect", bridge.calls.last())
    }

    @Test
    fun `an optional version leaves the session alone and waits until nothing is being done`() = appScene {
        connect()
        assertTrue(app.isQuiet)
        app.draft.text = "text"
        offers("1.1.0")
        assertNotNull(app.session)
        assertTrue(app.updates.waitsToAsk)
        assertFalse(app.isQuiet)
        app.draft.text = ""
        assertTrue(app.isQuiet)
        app.openSettings()
        assertFalse(app.isQuiet)
    }

    // Photos and sound.

    @Test
    fun `the end of a session empties the cache folder and forgets photos and sound`() = appScene {
        connect()
        assertTrue(media.calls.isEmpty())
        ends()
        assertEquals(listOf("reset"), media.calls)
    }

    @Test
    fun `photos that were stopped stay in the box, without a message`() = appScene {
        connect()
        app.attachments.allow(MediaAccess(photos = 2))
        app.attachments.addPhoto(ByteArray(3))
        app.send("look", withPhotos = true)
        assertTrue(app.running)
        assertEquals("send look +1", bridge.calls.last())
        bridge.turnAnswer.fail(BridgeFailure.stopped)
        settle()
        assertFalse(app.running)
        assertNull(app.turnError)
        assertEquals(1, app.attachments.photos.size)
    }

    @Test
    fun `sent photos leave the box for their message, and go when the conversation is read again`() = appScene {
        connect()
        val photos = listOf(ByteArray(3), ByteArray(4))
        app.attachments.allow(MediaAccess(photos = 2))
        photos.forEach(app.attachments::addPhoto)
        app.send("look", withPhotos = true)
        say(SentEvent("look", photos = 2))
        bridge.turnAnswer.complete(Unit)
        settle()
        assertTrue(app.attachments.photos.isEmpty())
        assertEquals(photos, (items.single() as UserLine).pictures)
        say(TextEvent("seen"))
        assertEquals(photos, (items.first() as UserLine).pictures)
        // A message of the computer's own list has none.
        say(SentEvent("other", photos = 1))
        assertTrue((items.last() as UserLine).pictures.isEmpty())
        ends()
        assertTrue(items.isEmpty())
    }

    @Test
    fun `picked photos beyond the maximum are left out, and that is said`() = appScene {
        connect()
        val attachments = app.attachments
        attachments.allow(MediaAccess(photos = 2))
        media.photos = PickedPhotos(List(2) { ByteArray(it) }, tooMany = 1)
        attachments.pickPhotos()
        assertEquals("pickPhotos 2", media.calls.last())
        assertEquals(2 to "mobile.photos.max", attachments.photos.size to attachments.failure?.key)
        attachments.pickPhotos()
        assertEquals("nothing else fits", 1, media.calls.size)
        // The computer takes fewer now.
        attachments.allow(MediaAccess(photos = 1))
        assertEquals(1, attachments.photos.size)
    }

    @Test
    fun `a recording is heard, turned into text and sent`() = appScene {
        connect()
        happens(MediaAccessChanged(MediaAccess(voice = true)))
        val attachments = app.attachments
        app.useMicrophone()
        settle()
        media.events.add(Heard(1200, 0.5, isFull = false))
        settle()
        assertEquals(1200L, (attachments.voice as Recording).millis)
        // The limit ends it by itself.
        media.events.add(Heard(120_000, 0.5, isFull = true))
        settle()
        assertEquals(1000L, (attachments.voice as SoundReady).millis)
        attachments.togglePlaying()
        media.events.add(Played(300, isOver = false))
        settle()
        assertEquals(300L, (attachments.voice as SoundReady).position)
        media.events.add(Played(1000, isOver = true))
        settle()
        assertNull((attachments.voice as SoundReady).position)

        app.sendSound()
        settle()
        assertTrue(attachments.voice is Transcribing && !app.canLeave)
        // Its text goes by itself.
        val heard = bridge.turnAnswer
        bridge.turnAnswer = Promise()
        heard.complete(Unit)
        settle()
        assertEquals("send spoken", asked.last())
        assertTrue(attachments.voice is SendingTranscript && app.running)
        say(SentEvent("spoken"))
        assertNull(attachments.voice)
        assertEquals("", attachments.transcript.text)
    }

    /** A sound of [kind] was sent, and the computer has its text. */
    private suspend fun AppScene.hears(kind: AttachmentKind, meanwhile: () -> Unit = {}) {
        connect()
        happens(MediaAccessChanged(MediaAccess(voice = true)))
        if (kind == AttachmentKind.RECORDING) {
            app.useMicrophone()
            settle()
            app.attachments.finishRecording()
        } else {
            media.sound = { ByteArray(44 + 32_000) }
            app.attachments.pickSound()
        }
        app.sendSound()
        settle()
        meanwhile()
        val heard = bridge.turnAnswer
        bridge.turnAnswer = Promise()
        heard.complete(Unit)
        settle()
    }

    @Test
    fun `the text of an audio file waits for the colleague`() = appScene {
        hears(AttachmentKind.AUDIO_FILE)
        assertTrue(app.attachments.voice is TranscriptReady)
        assertTrue(asked.none { it.startsWith("send") })
    }

    @Test
    fun `the text of a recording that was stopped is not sent by itself`() = appScene {
        hears(AttachmentKind.RECORDING) { app.stop() }
        assertTrue(app.attachments.voice is TranscriptReady)
        assertTrue(asked.none { it.startsWith("send") })
    }

    @Test
    fun `a text that could not go stays to be sent again`() = appScene {
        hears(AttachmentKind.RECORDING)
        bridge.turnAnswer.fail(BridgeFailure("assistant.errors.busy"))
        settle()
        assertTrue(app.attachments.voice is TranscriptReady)
        assertEquals("spoken", app.attachments.transcript.text)
        assertEquals("assistant.errors.busy", app.turnError?.key)
    }

    @Test
    fun `a refused microphone and a recording that ended in the background`() = appScene {
        connect()
        happens(MediaAccessChanged(MediaAccess(voice = true)))
        val attachments = app.attachments
        for ((access, key, settings) in listOf(
            Triple(Access.REFUSED, "mobile.voice.askAgain", false),
            Triple(Access.REFUSED_FOR_GOOD, "mobile.voice.denied", true),
        )) {
            media.access = access
            attachments.record()
            assertEquals(key to settings, attachments.failure?.key to attachments.offersSettings)
            assertNull(attachments.voice)
        }
        media.access = Access.GRANTED
        attachments.record()
        assertTrue(attachments.voice is Recording)
        media.events.add(RecordingDiscarded)
        settle()
        assertNull(attachments.voice)
    }

    @Test
    fun `a refused sound file says why`() = appScene {
        connect()
        for ((reason, key) in listOf(
            MediaFailure.Reason.TOO_LARGE to "mobile.audio.tooLarge",
            MediaFailure.Reason.TOO_LONG to "mobile.audio.tooLong",
            MediaFailure.Reason.UNREADABLE to "mobile.audio.unreadable",
        )) {
            media.sound = { throw MediaFailure(reason) }
            app.attachments.pickSound()
            assertEquals(key, app.attachments.failure?.key)
            assertNull(app.attachments.voice)
        }
    }

    // The speech model of the computer.

    private val first = SpeechOffer("1.0.0", 5)

    private suspend fun AppScene.speech(
        voice: Boolean = false,
        installed: Boolean = false,
        offer: SpeechOffer? = null,
        downloading: Int? = null,
    ) = happens(MediaAccessChanged(MediaAccess(voice = voice, speech = SpeechModel(installed, offer, downloading))))

    private suspend fun AppScene.microphone() {
        app.useMicrophone()
        settle()
    }

    private val AppScene.recordings get() = media.calls.count { it == "record" }

    @Test
    fun `the microphone offers the speech model, and the download locks nothing`() = appScene {
        connect()
        assertFalse(app.hasMicrophone || app.canUseMicrophone)
        // Also when the server takes recordings.
        for (voice in listOf(true, false)) {
            speech(voice = voice, offer = first)
            microphone()
            assertEquals(true to 0, app.offeringSpeech to recordings)
            app.closeSpeechOffer()
        }
        // «بعداً» puts nothing off without a model.
        microphone()
        app.installSpeech()
        app.installSpeech()
        assertEquals(1, bridge.calls.count { it == "installSpeech" })
        assertEquals(0, app.speechDownload)
        assertTrue(app.canSend && app.canLeave)
        speech(offer = first, downloading = 40)
        assertEquals(40, app.speechDownload)
        speech(voice = true, installed = true)
        bridge.speechAnswer.complete(Unit)
        settle()
        assertFalse(app.offeringSpeech)
        assertNull(app.speechDownload)
        assertEquals(0, recordings)
        microphone()
        assertEquals(false to 1, app.offeringSpeech to recordings)
    }

    @Test
    fun `a failed download says why, until the next one`() = appScene {
        connect()
        speech(offer = first)
        microphone()
        app.installSpeech()
        bridge.speechAnswer.fail(BridgeFailure("speechModel.errors.failed", mapOf("details" to "x")))
        settle()
        assertTrue(app.offeringSpeech)
        assertNull(app.speechDownload)
        assertEquals("speechModel.errors.failed", app.speechFailure?.key)

        // Meanwhile it was started at the computer: that one shows, not that this one was refused.
        bridge.speechAnswer = Promise()
        app.installSpeech()
        speech(offer = first, downloading = 5)
        bridge.speechAnswer.fail(BridgeFailure("assistant.errors.busy"))
        settle()
        assertNull(app.speechFailure)
        assertEquals(5 to false, app.speechDownload to app.canInstallSpeech)
    }

    @Test
    fun `a newer speech model is offered once, and the one that is there goes on`() = appScene {
        connect()
        speech(voice = true, installed = true, offer = first)
        microphone()
        assertTrue(app.offeringSpeech)
        app.closeSpeechOffer()
        microphone()
        assertEquals(false to 1, app.offeringSpeech to recordings)
        speech(voice = true, installed = true, offer = SpeechOffer("1.1.0", 5))
        microphone()
        assertEquals(true to 1, app.offeringSpeech to recordings)
        ends()
        assertFalse(app.offeringSpeech)
    }

    @Test
    fun `the progress of the download does not close a message about photos`() = appScene {
        connect()
        speech(offer = first)
        app.attachments.tell(BridgeFailure("mobile.photos.cameraFailed"))
        speech(offer = first, downloading = 5)
        assertNotNull(app.attachments.failure)
    }

    // Suggestions.

    private val some = listOf(NextAppointmentSuggestion("A patient"))
    private val better = listOf(TextSuggestion("Ask this"))

    private fun suggesting(work: suspend AppScene.() -> Unit) = appScene {
        bridge.suggestAnswer = Promise()
        connect()
        work()
    }

    private val AppScene.askedForSuggestions get() = bridge.calls.count { it == "suggest" }

    @Test
    fun `suggestions are asked for each empty conversation, and for no other`() = suggesting {
        assertEquals(1 to null, askedForSuggestions to app.suggestions)
        bridge.suggest(some)
        assertEquals(some, app.suggestions)
        happens(
            ConversationOpened(ConversationView("a", part = HistoryPart(listOf(HistoryText(fromColleague = true, text = "x"))))),
        )
        assertEquals(1 to null, askedForSuggestions to app.suggestions)
        happens(ConversationOpened(null))
        assertEquals(2 to null, askedForSuggestions to app.suggestions)
        // Nothing came: the general ones.
        bridge.suggestAnswer!!.fail(BridgeFailure.unexpected)
        settle()
        assertEquals(emptyList<Suggestion>(), app.suggestions)
    }

    @Test
    fun `suggestions of the assistant come later, but not while the colleague uses the others`() = suggesting {
        bridge.suggest(some)
        // Nothing this app knows, or the computer failed after all: the first ones stay.
        bridge.suggest(emptyList())
        assertEquals(some, app.suggestions)
        app.pressSuggestions(true)
        bridge.suggest(better)
        assertEquals(some, app.suggestions)
        app.pressSuggestions(false)
        assertEquals("the tap comes first", some, app.suggestions)
        settle()
        assertEquals(better, app.suggestions)

        app.pressSuggestions(true)
        bridge.suggest(some)
        app.pressSuggestions(false)
        app.draft.text = "the tapped one"
        settle()
        assertEquals(better, app.suggestions)
        bridge.suggest(some)
        assertEquals(better, app.suggestions)
        bridge.suggestAnswer!!.fail(BridgeFailure.unexpected)
        settle()
        assertEquals(better, app.suggestions)
    }

    @Test
    fun `suggestions leave the memory with the session, and a late answer changes nothing`() = suggesting {
        bridge.suggest(some)
        val late = bridge.suggest
        link(down = true)
        link(down = false)
        assertEquals(2 to null, askedForSuggestions to app.suggestions)
        late(better)
        assertNull(app.suggestions)
        ends(EndReason.COMPUTER_SESSION_ENDED)
        bridge.suggest(some)
        bridge.suggestAnswer!!.complete(Unit)
        settle()
        assertNull(app.suggestions)
    }

    // Login.

    @Test
    fun `a refusal keeps the username and says why`() = appScene {
        bridge.loginAnswer = done(Refused(RefusalReason.WRONG_PASSWORD))
        app.login("user", "password").await()
        assertEquals(AppScreen.CONNECT, app.screen)
        assertEquals(RefusalReason.WRONG_PASSWORD, app.refusal?.reason)
        assertEquals("user" to false, app.username to app.signingIn)
    }

    @Test
    fun `a broken link or an unexpected error does not leave the screen waiting`() = appScene {
        for (error in listOf(BridgeFailure("mobile.errors.unexpected"), IllegalStateException("a name"))) {
            bridge.loginAnswer = failed(error)
            app.login("user", "password").await()
            assertEquals(false to RefusalReason.FAILED, app.signingIn to app.refusal?.reason)
        }
    }

    @Test
    fun `a second tap while signing in sends nothing`() = appScene {
        app.login("user", "password")
        app.login("user", "password").await()
        assertEquals(listOf("login user"), bridge.calls)
    }

    // QR.

    @Test
    fun `one computer skips the list, several show it`() = appScene {
        found(known)
        bridge.qrAnswer.complete(QrRequestOutcome.SHOWN)
        app.startQr()
        settle()
        assertEquals(AppScreen.SCANNER to known, app.screen to app.qrComputer)
        app.cancelScan()
        app.backToConnect()
        found(known, stranger)
        app.startQr()
        assertEquals(AppScreen.QR_LIST, app.screen)
    }

    @Test
    fun `a computer that does not know the phone gets the password first`() = appScene {
        found(stranger)
        assertFalse(app.mayUseQr)
        app.startQr()
        assertEquals(AppScreen.CONNECT to true, app.screen to app.loginFirst)
        // From the list too, and nobody was asked for anything.
        found(known, stranger)
        app.startQr()
        assertEquals(AppScreen.QR_LIST to false, app.screen to app.loginFirst)
        app.pickComputer(stranger)
        assertEquals(AppScreen.CONNECT to true, app.screen to app.loginFirst)
        assertEquals(0, camera.asked)
        assertTrue(bridge.calls.isEmpty())

        // It knew the phone, and does not any more.
        app.openQrList()
        bridge.qrAnswer.complete(QrRequestOutcome.LOGIN_FIRST)
        app.pickComputer(known)
        settle()
        assertEquals(AppScreen.CONNECT to true, app.screen to app.loginFirst)
        connect()
        assertFalse(app.loginFirst)
    }

    @Test
    fun `without the camera no computer is asked for a code`() = appScene {
        camera.granted = false
        found(known)
        app.startQr()
        settle()
        assertEquals(AppScreen.CAMERA_DENIED, app.screen)
        assertTrue(bridge.calls.isEmpty())
    }

    @Test
    fun `a login and a QR request do not run at once`() = appScene {
        found(known)
        app.startQr()
        app.login("user", "password").await()
        assertTrue(bridge.calls.none { it.startsWith("login") })
        bridge.qrAnswer.complete(QrRequestOutcome.SHOWN)
        settle()
        app.cancelScan()
        app.backToConnect()

        bridge.calls.clear()
        app.login("user", "password")
        app.startQr()
        app.pickComputer(known)
        settle()
        assertEquals(listOf("login user"), bridge.calls)
        assertEquals(AppScreen.CONNECT, app.screen)
    }

    @Test
    fun `an unexpected error closes the code and shows the general message`() = appScene {
        app.openQrList()
        bridge.qrAnswer = failed(IllegalStateException("a name"))
        app.pickComputer(known)
        settle()
        assertEquals(false to QrListMessage.FAILED, app.requestingQr to app.qrMessage)
        assertEquals("closeQr", bridge.calls.last())

        openScanner()
        bridge.scanAnswer = failed(IllegalStateException("a name"))
        app.submitScan("code")
        settle()
        assertEquals(AppScreen.QR_LIST to QrListMessage.FAILED, app.screen to app.qrMessage)
        assertEquals("closeQr", bridge.calls.last())
    }

    @Test
    fun `a refused request comes back to the list with its message`() = appScene {
        app.openQrList()
        bridge.qrAnswer.complete(QrRequestOutcome.BUSY)
        app.pickComputer(known)
        settle()
        assertEquals(AppScreen.QR_LIST to QrListMessage.BUSY, app.screen to app.qrMessage)
    }

    @Test
    fun `leaving before the computer answers closes its code`() = appScene {
        app.openQrList()
        app.pickComputer(known)
        settle()
        app.backToConnect()
        bridge.qrAnswer.complete(QrRequestOutcome.SHOWN)
        settle()
        assertEquals(AppScreen.CONNECT, app.screen)
        assertEquals("closeQr", bridge.calls.last())
    }

    @Test
    fun `a code of another computer keeps the scanner open for the right one`() = appScene {
        openScanner()
        bridge.scanAnswer = done(QrWrongComputer)
        app.submitScan("other")
        settle()
        assertEquals(AppScreen.SCANNER to ScanState.WRONG_COMPUTER, app.screen to app.scanState)
        bridge.scanAnswer = done(QrConnected(bridge.newSession()))
        app.submitScan("right")
        settle()
        assertEquals(AppScreen.ASSISTANT, app.screen)
    }

    @Test
    fun `a code is submitted once while the computer answers`() = appScene {
        openScanner()
        repeat(2) { app.submitScan("code") }
        settle()
        assertEquals(1, bridge.calls.count { it == "submitQr" })
    }

    @Test
    fun `an accepted code after leaving the scanner does not open the session`() = appScene {
        openScanner()
        app.submitScan("code")
        app.cancelScan()
        bridge.scanAnswer.complete(QrConnected(bridge.newSession()))
        settle()
        assertEquals(AppScreen.QR_LIST, app.screen)
        assertNull(app.session)
        assertEquals("disconnect", bridge.calls.last())
    }

    @Test
    fun `a late answer to an earlier code changes nothing in the scanner of the next one`() = appScene {
        for (answer in listOf(
            Result.success(QrConnected(bridge.newSession())),
            Result.success(QrRejected(QrCloseReason.EXPIRED)),
            Result.success(QrWrongComputer),
            Result.failure(IllegalStateException("a name")),
        )) {
            val late = Promise<QrSubmitOutcome>().also { bridge.scanAnswer = it }
            openScanner()
            app.submitScan("code of A")
            app.cancelScan()
            openScanner()
            bridge.calls.clear()
            late.settle(answer)
            settle()
            assertEquals("$answer", AppScreen.SCANNER to ScanState.SCANNING, app.screen to app.scanState)
            assertNull(app.session)
            assertEquals("$answer", if (answer.getOrNull() is QrConnected) listOf("disconnect") else emptyList<String>(), bridge.calls)
            app.cancelScan()
        }
    }

    @Test
    fun `a code closed on the computer names the reason`() = appScene {
        openScanner()
        bridge.qrClosed.add(QrCloseReason.CANCELLED_ON_COMPUTER)
        settle()
        assertEquals(AppScreen.QR_LIST to QrListMessage.CANCELLED_ON_COMPUTER, app.screen to app.qrMessage)
    }

    // Turns.

    @Test
    fun `one turn at a time`() = appScene {
        connect()
        app.send(" hello ")
        assertTrue(app.running)
        app.send("again")
        app.decide("token", confirm = true)
        assertEquals(listOf("send hello"), asked)
        bridge.turnAnswer.complete(Unit)
        settle()
        assertFalse(app.running)
    }

    @Test
    fun `nothing is sent while offline, reconnecting or after the end of the conversation`() = appScene {
        connect()
        happens(ComputerOfflineChanged(true))
        app.send("a")
        assertTrue(app.canDecide)
        happens(ComputerOfflineChanged(false), LinkChanged(true))
        app.send("b")
        app.decide("token", confirm = true)
        link(down = false)
        say(ConversationEndedEvent)
        app.send("c")
        settle()
        assertEquals(listOf("login user"), bridge.calls)
    }

    @Test
    fun `a refused request shows its message and frees the box, an unexpected error never its own text`() = appScene {
        connect()
        for ((error, key) in listOf(
            BridgeFailure("assistant.errors.busy") to "assistant.errors.busy",
            IllegalStateException("a name") to BridgeFailure.unexpected.key,
        )) {
            bridge.turnAnswer = failed(error)
            app.send("a")
            settle()
            assertEquals(key to false, app.turnError?.key to app.running)
        }
    }

    /** FR-121: a payment that never reached the computer says so on its card, and only another tap sends it again. */
    @Test
    fun `a payment goes once`() = appScene {
        connect()
        bridge.turnAnswer = failed(BridgeFailure("mobile.errors.notArrived"))
        app.pay("t", "card", advance = false)
        assertEquals("t", app.tapped)
        settle()
        assertEquals("t" to null, app.lostPayment to app.turnError)
        assertEquals(listOf("pay t card false"), asked)
        bridge.turnAnswer = failed(BridgeFailure("assistant.errors.cardExpired"))
        app.pay("t", "card", advance = false)
        settle()
        assertEquals(null to "assistant.errors.cardExpired", app.lostPayment to app.turnError?.key)
    }

    @Test
    fun `an undo that fails keeps its button, one that works spends it`() = appScene {
        connect()
        say(CardEvent("c", DoneCard(CardAction.CREATE, card.patient, SlotView(0), undoToken = "u", undoUntil = 0)))
        fun token() = ((items.single() as CardLine).card as DoneCard).undoToken
        bridge.turnAnswer = failed(BridgeFailure("assistant.errors.changed"))
        app.undo("u")
        settle()
        assertEquals("u", token())
        bridge.turnAnswer = done(Unit)
        app.undo("u")
        settle()
        assertNull(token())
    }

    @Test
    fun `a reloaded conversation takes the place of what is on screen`() = appScene {
        connect()
        say(SentEvent("a"))
        val part = HistoryPart(listOf(HistoryText(fromColleague = true, text = "b"), HistoryCard("create_appointment", "expired")))
        happens(ConversationOpened(ConversationView("a", part = part)))
        assertEquals(listOf(UserLine::class, PastCardLine::class), items.map { it::class })
    }

    @Test
    fun `a new conversation empties the screen`() = appScene {
        connect()
        say(SentEvent("a"))
        app.newConversation()
        assertFalse(app.canSend || app.canLeave)
        happens(ConversationOpened(null))
        bridge.turnAnswer.complete(Unit)
        settle()
        assertTrue(chat.isEmpty && app.canSend)
    }

    @Test
    fun `what is typed stays until the computer took it, and what is typed meanwhile stays too`() = appScene {
        connect()
        app.draft.text = "first"
        app.send("first")
        assertEquals("first", app.draft.text)
        say(SentEvent("first"))
        assertEquals("", app.draft.text)
        app.draft.text = "second"
        say(SentEvent("first"))
        assertEquals("second", app.draft.text)
    }

    // The end of a connection wipes everything.

    @Test
    fun `every end wipes everything`() = appScene {
        for (reason in EndReason.entries) {
            connect()
            app.draft.text = "typed"
            app.attachments.allow(MediaAccess(photos = 1))
            app.attachments.addPhoto(ByteArray(1))
            bridge.turnAnswer = Promise()
            app.send("more")
            happens(AssistantUpdate(SentEvent("a name")), ComputerOfflineChanged(true), LinkChanged(true), SessionEnded(reason))
            assertWiped(reason)
        }
    }

    @Test
    fun `disconnecting shows no reason and wipes before the computer answers`() = appScene {
        connect()
        say(SentEvent("a name"))
        app.disconnect()
        assertWiped(null)
        assertEquals("disconnect", bridge.calls.last())
    }

    @Test
    fun `closing the app disconnects, also after a login that was on its way`() = appScene {
        connect()
        app.onClosed()
        assertWiped(null)
        assertTrue("disconnect" in bridge.calls)

        bridge.loginAnswer = Promise()
        app.login("user", "password")
        app.onClosed()
        bridge.loginAnswer.complete(Connected(bridge.newSession()))
        settle()
        assertNull(app.session)
        assertEquals("disconnect", bridge.calls.last())
    }

    @Test
    fun `a late event of one session never shows in the next`() = appScene {
        connect()
        val first = bridge.sessionEvents
        // Both are on their way when the first session ends.
        first.add(SessionEnded(EndReason.REPLACED))
        first.add(AssistantUpdate(TextEvent("a name")))
        settle()
        connect()
        first.add(AssistantUpdate(TextEvent("a name")))
        first.add(SessionEnded(EndReason.LINK_LOST))
        settle()
        assertEquals(AppScreen.ASSISTANT, app.screen)
        assertTrue(items.isEmpty())
    }

    @Test
    fun `events sent before the screen listens are not lost`() = appScene {
        val session = bridge.newSession()
        bridge.sessionEvents.add(AssistantUpdate(TextEvent("early")))
        logins(session)
        app.login("user", "password").await()
        settle()
        assertEquals(1, items.size)
    }

    @Test
    fun `late events and answers of the old connection change nothing`() = appScene {
        connect()
        app.send("a")
        ends(EndReason.REPLACED)
        say(TextEvent("late"))
        ends(EndReason.LINK_LOST)
        assertWiped(EndReason.REPLACED)

        connect()
        say(SentEvent("new"))
        bridge.turnAnswer.fail(BridgeFailure("assistant.errors.busy"))
        settle()
        assertNull(app.turnError)
        assertEquals(1, items.size)
    }

    // The own conversations.

    @Test
    fun `the list is read page by page and forgotten when it closes`() = appScene {
        connect()
        openList(more = true)
        bridge.pageAnswer = done(ConversationPage(listOf(b, ListedConversation("c", "C", 0))))
        app.loadMoreChats()
        settle()
        assertEquals(listOf("a", "b", "c"), app.chats.items.map { it.id })
        assertFalse(app.chats.more)
        assertEquals(listOf("list null", "list b"), asked)
        app.closeChats()
        assertTrue(app.chats.items.isEmpty())
    }

    @Test
    fun `a list that could not be read can be read again, and a late answer to it changes nothing`() = appScene {
        connect()
        val late = bridge.pageAnswer
        app.openChats()
        app.closeChats()
        late.complete(ConversationPage(listOf(a)))
        settle()
        assertTrue(app.chats.items.isEmpty())

        bridge.pageAnswer = failed(IllegalStateException("a name"))
        app.openChats()
        settle()
        assertTrue(app.chats.failed)
        bridge.pageAnswer = done(ConversationPage(listOf(a)))
        app.loadChats()
        settle()
        assertEquals(listOf(a) to false, app.chats.items to app.chats.failed)
    }

    @Test
    fun `opening one brings it to the chat screen, the one that is open is only shown`() = appScene {
        connect()
        openList()
        app.openChat(b)
        app.openChat(a)
        show("b")
        bridge.turnAnswer.complete(Unit)
        settle()
        assertEquals(AppScreen.ASSISTANT to "b", app.screen to chat.conversation)
        openList()
        app.openChat(b)
        settle()
        assertEquals(AppScreen.ASSISTANT, app.screen)
        assertEquals(listOf("open b"), bridge.calls.filter { it.startsWith("open") })
    }

    @Test
    fun `one that is gone leaves the list and says so`() = appScene {
        connect()
        openList()
        bridge.turnAnswer = failed(BridgeFailure("assistant.errors.conversationNotFound"))
        app.openChat(b)
        settle()
        assertEquals(AppScreen.CHATS to listOf(a), app.screen to app.chats.items)
        assertEquals("mobile.chats.gone", app.chatsNotice?.key)
    }

    @Test
    fun `nothing opens while a turn runs or the link is down`() = appScene {
        connect()
        app.send("a")
        openList()
        app.openChat(b)
        app.newConversation()
        bridge.turnAnswer.complete(Unit)
        settle()
        link(down = true)
        app.openChat(b)
        settle()
        assertTrue(bridge.calls.none { it.startsWith("open") || it == "new" })
    }

    @Test
    fun `a waiting card is asked about first`() = appScene {
        connect()
        show("a", live = arrayOf(CardEvent("c", card)))
        openList()
        app.openChat(b)
        assertSame(b, app.leaving?.to)
        app.stay()
        assertFalse("open b" in bridge.calls)
        app.openChat(b)
        bridge.turnAnswer.complete(Unit)
        app.leaveCard()
        settle()
        assertNull(app.leaving)
        assertTrue("open b" in bridge.calls)
    }

    @Test
    fun `one that runs on the computer is only to read, until the computer hands it over`() = appScene {
        connect()
        show("a", ConversationState.BUSY, CardEvent("c", card))
        assertEquals(Triple(false, false, true), Triple(app.canSend, app.canDecide, app.canLeave))
        app.decide("t", confirm = true)
        app.send("x")
        settle()
        assertEquals(listOf("login user"), bridge.calls)
        show("a")
        assertTrue(app.canSend && app.canDecide)
    }

    @Test
    fun `deleting takes a question and one tap, and removes the row`() = appScene {
        connect()
        openList()
        app.askDelete(b)
        app.keepChat()
        app.deleteChat()
        app.askDelete(b)
        repeat(2) { app.deleteChat() }
        app.keepChat()
        assertSame(b, app.deleting)
        bridge.deleteAnswer.complete(Unit)
        settle()
        assertNull(app.deleting)
        assertEquals(listOf(a), app.chats.items)
        assertEquals(listOf("delete b"), bridge.calls.filter { it.startsWith("delete") })
    }

    @Test
    fun `one that is gone already counts as deleted, another failure keeps the row`() = appScene {
        connect()
        openList()
        bridge.deleteAnswer = failed(BridgeFailure("assistant.errors.conversationNotFound"))
        app.askDelete(b)
        app.deleteChat()
        settle()
        assertEquals(listOf(a) to null, app.chats.items to app.chatsNotice)
        bridge.deleteAnswer = failed(BridgeFailure.unexpected)
        app.askDelete(a)
        app.deleteChat()
        settle()
        assertEquals(listOf(a) to BridgeFailure.unexpected, app.chats.items to app.chatsNotice)
    }

    @Test
    fun `the one whose turn runs is not deleted, the others are`() = appScene {
        connect()
        show("a")
        app.send("x")
        openList()
        app.askDelete(a)
        assertEquals(null to "assistant.errors.deleteWhileRunning", app.deleting to app.chatsNotice?.key)
        app.askDelete(b)
        assertEquals(b to null, app.deleting to app.chatsNotice)
    }

    @Test
    fun `a link lost during a delete says it is not known, and the list is read again`() = appScene {
        connect()
        openList()
        app.askDelete(b)
        app.deleteChat()
        link(down = true)
        assertEquals(null to "mobile.chats.deleteUnknown", app.deleting to app.chatsNotice?.key)
        bridge.pageAnswer = done(ConversationPage(listOf(a)))
        bridge.deleteAnswer.complete(Unit)
        link(down = false)
        assertEquals(listOf(a) to null, app.chats.items to app.chatsNotice)
        assertFalse(app.deletingNow)
        assertEquals(listOf("delete b"), bridge.calls.filter { it.startsWith("delete") })
    }

    @Test
    fun `one deleted on the computer while it is open leaves the screen`() = appScene {
        connect()
        show("a", live = arrayOf(TextEvent("a name")))
        show("a", ConversationState.GONE)
        assertEquals(AppScreen.CHATS to "mobile.chats.gone", app.screen to app.chatsNotice?.key)
        assertTrue(items.isEmpty())
    }

    @Test
    fun `earlier messages come before the first one, once, and not into another conversation`() = appScene {
        val text = HistoryText(fromColleague = true, text = "x")
        connect()
        happens(ConversationOpened(ConversationView("a", part = HistoryPart(listOf(text), from = 5, more = true))))
        repeat(2) { app.loadOlder() }
        bridge.partAnswer.complete(HistoryPart(listOf(text, text), from = 3, more = true))
        settle()
        assertEquals(3 to 3, items.size to chat.from)

        bridge.partAnswer = Promise()
        app.loadOlder()
        show("b")
        bridge.partAnswer.complete(HistoryPart(listOf(text, text)))
        settle()
        assertTrue(items.isEmpty())
        assertFalse(app.loadingOlder)
        assertEquals(listOf("messages a 5", "messages a 3"), asked)
    }

    // The background.

    private fun AppScene.away(time: Long) {
        app.onHidden()
        now += time
    }

    private fun AppScene.assertDropped() {
        assertEquals(AppScreen.CONNECTING, app.screen)
        assertNotNull(app.session)
        assertTrue(items.isEmpty() && app.chats.items.isEmpty())
    }

    @Test
    fun `a long absence drops the conversation before any frame, and the session goes on`() = appScene {
        connect()
        say(SentEvent("a name"))
        app.draft.text = "typed"
        away(9 * 60 * MINUTE)
        app.onVisible()
        assertDropped()
        assertEquals(listOf("visible false", "forget", "visible true"), asked)
        show("a", live = arrayOf(SentEvent("a name"), TextEvent("answered meanwhile")))
        assertEquals(AppScreen.ASSISTANT to 2, app.screen to items.size)
        assertEquals("typed", app.draft.text)
    }

    @Test
    fun `it comes back to the chat also from the list, with nothing left of it`() = appScene {
        connect()
        openList()
        app.askDelete(a)
        away(3 * MINUTE)
        app.onVisible()
        assertDropped()
        assertNull(app.deleting)
        happens(ConversationOpened(null))
        assertEquals(AppScreen.ASSISTANT, app.screen)
    }

    @Test
    fun `a computer that locked meanwhile wipes everything`() = appScene {
        connect()
        app.draft.text = "typed"
        away(3 * MINUTE)
        app.onVisible()
        ends(EndReason.COMPUTER_SESSION_ENDED)
        assertWiped(EndReason.COMPUTER_SESSION_ENDED)
    }

    @Test
    fun `the bridge ends the session while the app is still hidden`() = appScene {
        connect()
        say(SentEvent("a name"))
        away(2 * MINUTE)
        ends()
        assertWiped(EndReason.LINK_LOST)
    }

    @Test
    fun `a shorter absence keeps the conversation`() = appScene {
        connect()
        say(SentEvent("a"))
        away(MINUTE)
        app.onVisible()
        assertEquals(AppScreen.ASSISTANT to 1, app.screen to items.size)
        // The next absence counts from its own start.
        away(90_000)
        app.onVisible()
        assertEquals(AppScreen.ASSISTANT, app.screen)
    }

    /** With a loop whose timers the test runs: two minutes are too long to wait. */
    @Test
    fun `two minutes without a link in the foreground drop the conversation too`() = timed { pass ->
        connect()
        say(SentEvent("a name"))
        link(down = true)
        pass(AWAY_LIMIT - 1)
        assertEquals(1, items.size)
        pass(1)
        assertDropped()
        happens(ConversationOpened(null), LinkChanged(false))
        assertEquals(AppScreen.ASSISTANT, app.screen)

        // A link that comes back in time drops nothing.
        say(SentEvent("a name"))
        link(down = true)
        pass(MINUTE)
        link(down = false)
        pass(5 * MINUTE)
        assertEquals(1, items.size)
    }
}

private fun timed(work: suspend AppScene.(pass: suspend (Long) -> Unit) -> Unit) = test {
    val real = ir.dental.mobile.async.loop
    var now = 0L
    val timers = ArrayList<Pair<Long, () -> Unit>>()
    ir.dental.mobile.async.loop = object : ir.dental.mobile.async.Loop by real {
        override fun later(millis: Long, work: () -> Unit): () -> Unit {
            if (millis < 1000) return real.later(millis, work)
            val timer = now + millis to work
            timers += timer
            return { timers -= timer }
        }
    }
    AppScene().work { time ->
        now += time
        timers.filter { it.first <= now }.forEach {
            timers -= it
            it.second()
        }
        settle()
    }
}
