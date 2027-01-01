package ir.dental.mobile

import ir.dental.mobile.assistant.*
import ir.dental.mobile.async.*
import ir.dental.mobile.bridge.*
import ir.dental.mobile.files.FileTransfers
import ir.dental.mobile.platform.CameraAccess
import ir.dental.mobile.platform.Files
import ir.dental.mobile.platform.Media
import ir.dental.mobile.update.Updates

/**
 * [CONNECTING]: a session whose conversation left the screen and is read again (FR-19). [CHATS]: the list (FR-32).
 * [CAMERA]: a photo for the next message (FR-25).
 */
enum class AppScreen { CONNECT, QR_LIST, SCANNER, CAMERA_DENIED, CONNECTING, ASSISTANT, CHATS, CAMERA }

/** A message on the QR list (FR-10, FR-12, FR-13). */
enum class QrListMessage { STALE, EXPIRED, CANCELLED_ON_COMPUTER, BUSY, FAILED }

enum class ScanState { SCANNING, WRONG_COMPUTER, READ }

/**
 * After this long in the background or without a link, what the computer sent leaves the memory and the screen until it is read
 * again (FR-19).
 */
const val AWAY_LIMIT = 2 * 60_000L

/** Where the colleague wants to go while a card waits; [to] null is an empty new conversation. */
class Leaving(val to: ListedConversation?)

/**
 * The app's whole state: which screen shows and what it holds. Everything lives in memory only and is dropped by [wipe] (FR-20,
 * FR-29f).
 */
class AppController(
    val bridge: BridgeClient,
    val camera: CameraAccess,
    val phoneFiles: Files,
    val phoneMedia: Media,
    /** New versions of this app. A required one ends the session and stands in the place of every screen. */
    val updates: Updates,
    /** Time that goes on while the phone sleeps, in ms. */
    private val clock: () -> Long,
) : Notifier() {
    /** The open session's events; cancelled with it, so nothing of it reaches the next one (MC-1). */
    private var sessionEvents: Events<SessionEvent>? = null

    /** When the app went to the background; null while it is on screen. */
    private var hiddenAt: Long? = null

    /** Times the app was away longer than [AWAY_LIMIT]; the connect screen drops a typed password then. */
    var longAbsences = 0
        private set

    /** Counts openings and wipes, so an answer that belongs to an earlier connection is dropped. */
    private var generation = 0

    var screen = AppScreen.CONNECT
        private set
    var discovery = Discovery(DiscoveryStatus.SEARCHING)
        private set

    // Connect screen.
    var signingIn = false
        private set
    var refusal: Refused? = null
        private set
    var endReason: EndReason? = null
        private set

    /** «ورود با کد QR» was tapped, but the computer does not know this phone yet: the password comes first. */
    var loginFirst = false
        private set

    /** Kept in memory after a refused login (FR-3), forgotten on wipe. */
    var username = ""
        private set

    // QR.
    var requestingQr = false
        private set

    /** The screen the QR request started from. */
    private var qrFrom: AppScreen? = null
    var qrMessage: QrListMessage? = null
        private set
    var qrComputer: Computer? = null
        private set
    var scanState = ScanState.SCANNING
        private set

    /** Counts scanner openings, so an answer to a code of an earlier one is dropped. */
    private var scannerOpening = 0

    // Assistant.
    var session: Session? = null
        private set
    var chat = ChatState.EMPTY
        private set

    /** What is typed and not sent: it outlives the absence of the conversation, not the connection. */
    val draft = Draft()

    /** The message on its way, until the computer took it. */
    private var sending: String? = null
    var running = false
        private set

    /** Another conversation is being opened. */
    private var moving = false
    var reconnecting = false
        private set
    var computerOffline = false
        private set

    /**
     * Photos and sound of the next message. It changes many times a second while it records, so the message box listens to it
     * itself.
     */
    val attachments = Attachments(bridge, phoneMedia)
    private var transcribing = false

    /** The stop button was touched: a text that was already on its way from the computer is not sent by itself. */
    private var stopsSound = false

    /** Files to and from the computer: apart from the conversation, and shown over every screen of the session. */
    val files = FileTransfers(bridge, phoneFiles)

    /** The «+» sheet is open. */
    var picking = false
        private set

    /** The «تنظیمات» sheet is open. */
    var settingsOpen = false
        private set

    /** The question whether the computer may download its speech model is open. */
    var offeringSpeech = false
        private set

    /** This phone asked for the download, which has not ended yet. Nothing waits for it. */
    private var installingSpeech = false

    /** Why the last download did not end well. */
    var speechFailure: BridgeFailure? = null
        private set

    /**
     * The newer version that was put off: the computer goes on with the one it has. In memory only, so it is offered again when
     * the app was closed.
     */
    private var speechPutOff: String? = null
    var turnError: BridgeFailure? = null
        private set

    /** The card button on its way, until the computer answered (FR-121). */
    var tapped: String? = null
        private set

    /** The «ثبت دریافتی» that never reached the computer: nothing is recorded, and its card says so. */
    var lostPayment: String? = null
        private set

    /** Cancels what runs while the link is down. */
    private var stopAwayTimer: (() -> Unit)? = null
    var loadingOlder = false
        private set

    /**
     * What the computer suggests to ask in an empty conversation; null while it is asked. They name patients, so they leave the
     * memory with the conversation.
     */
    var suggestions: List<Suggestion>? = null
        private set

    /** Counts readings of them, so an answer to an earlier one is dropped. */
    private var suggestionReading = 0

    /** A finger is on them: what comes meanwhile waits in [lateSuggestions]. */
    private var suggestionsPressed = false
    private var lateSuggestions: List<Suggestion>? = null

    /** The last try to read older messages failed. */
    var olderFailed = false
        private set

    /** Set while the question shows whether to leave a waiting card. */
    var leaving: Leaving? = null
        private set

    // The list.
    var chats = ChatList.EMPTY
        private set

    /** Counts readings of the list, so an answer to an earlier one is dropped. */
    private var listReading = 0

    /** One line above the list. */
    var chatsNotice: BridgeFailure? = null
        private set

    /** The conversation of the delete question, and whether the computer is deleting it. */
    var deleting: ListedConversation? = null
        private set
    var deletingNow = false
        private set

    /** Whether the offer of a new version would interrupt nothing. */
    val isQuiet
        get() = when (screen) {
            AppScreen.CONNECT -> !signingIn && !requestingQr
            AppScreen.ASSISTANT, AppScreen.CHATS -> canDecide && !chat.cardWaits
            else -> false
        } && draft.text.isEmpty() && attachments.isEmpty && files.isIdle &&
            leaving == null && !picking && !settingsOpen && !offeringSpeech && deleting == null

    /** The connection was ended for a required version. */
    private var stoppedForUpdate = false

    init {
        updates.listen {
            if (updates.required && !stoppedForUpdate) onClosed()
            stoppedForUpdate = updates.required
            changed()
        }
        bridge.discovery.listen {
            discovery = it
            changed()
        }
        bridge.qrClosed.listen {
            if (it == null) failScan() else if (screen == AppScreen.SCANNER) leaveScanner(closeMessage(it))
        }
        attachments.listen {
            if (attachments.transcribing != transcribing) {
                transcribing = attachments.transcribing
                changed()
            }
        }
    }

    /** Nothing to connect to: both ways in are closed, and the screen says why. */
    val blockedByDiscovery
        get() = discovery.status != DiscoveryStatus.SEARCHING && discovery.status != DiscoveryStatus.FOUND

    val media get() = attachments.access

    /**
     * Another conversation can be opened: not while a turn runs, a sound is turned into text or the link is down (FR-19, FR-33).
     */
    val canLeave get() = session != null && !running && !moving && !reconnecting && !attachments.transcribing

    /** Card buttons work: one turn at a time, in a conversation that is on the phone. */
    val canDecide get() = canLeave && !chat.busy

    val canSend get() = canDecide && !computerOffline && !chat.ended

    fun searchAgain() = quietly(bridge::searchAgain)

    fun login(typedUsername: String, password: String) = async {
        if (signingIn || session != null || qrRequestedHere) return@async
        val generation = generation
        username = typedUsername
        signingIn = true
        refusal = null
        endReason = null
        loginFirst = false
        changed()
        val outcome = try {
            bridge.login(typedUsername, password)
        } catch (_: Exception) {
            // A BridgeFailure, or an error that should have been one.
            Refused(RefusalReason.FAILED)
        }
        signingIn = false
        if (generation != this.generation) {
            // The app was closed meanwhile.
            if (outcome is Connected) quietly { bridge.disconnect(outcome.session) }
            return@async
        }
        when (outcome) {
            is Connected -> open(outcome.session)
            is Refused -> {
                refusal = outcome
                changed()
            }
        }
    }

    /** Whether a QR code is a way in now: some computer here knows this phone. */
    val mayUseQr get() = discovery.computers.any { it.known }

    /** «ورود با کد QR»: with exactly one computer, straight to its code (AC-11); otherwise the list. */
    fun startQr() {
        val computers = discovery.computers
        when {
            signingIn || requestingQr -> {}
            computers.isNotEmpty() && !mayUseQr -> askPassword()
            computers.size == 1 -> pickComputer(computers[0])
            else -> openQrList()
        }
    }

    fun openQrList() {
        loginFirst = false
        endReason = null
        refusal = null
        qrMessage = null
        screen = AppScreen.QR_LIST
        changed()
    }

    /** The computer shows no code to a phone it does not know: back to the username and password, which say why. */
    private fun askPassword() {
        loginFirst = true
        endReason = null
        refusal = null
        backToConnect()
    }

    fun backToConnect() {
        qrMessage = null
        qrComputer = null
        screen = AppScreen.CONNECT
        changed()
    }

    /**
     * A QR request that will open the scanner over the connect screen: no login meanwhile, or its code would stay on the
     * computer.
     */
    private val qrRequestedHere get() = requestingQr && qrFrom == screen

    /** Asks [computer] for a code, after the camera permission, so no code shows for nothing (FR-11, AC-16). */
    fun pickComputer(computer: Computer) {
        if (requestingQr || signingIn || session != null) return
        if (!computer.known) return askPassword()
        requestingQr = true
        loginFirst = false
        qrMessage = null
        endReason = null
        refusal = null
        val from = screen
        qrFrom = from
        val generation = generation
        fun left() = screen != from || generation != this.generation
        changed()
        launch {
            try {
                if (!camera.ensure()) {
                    if (!left()) screen = AppScreen.CAMERA_DENIED
                } else if (!left()) {
                    val outcome = bridge.requestQr(computer.id)
                    // When the colleague left meanwhile, the code must not stay on the computer.
                    if (!left()) showQrAnswer(computer, outcome)
                    else if (outcome == QrRequestOutcome.SHOWN) quietly(bridge::closeQr)
                }
            } catch (_: Exception) {
                if (!left()) {
                    screen = AppScreen.QR_LIST
                    qrMessage = QrListMessage.FAILED
                }
                // Whether the code appeared is not known.
                quietly(bridge::closeQr)
            }
            requestingQr = false
            changed()
        }
    }

    private fun showQrAnswer(computer: Computer, outcome: QrRequestOutcome) {
        when (outcome) {
            QrRequestOutcome.SHOWN -> {
                qrComputer = computer
                scanState = ScanState.SCANNING
                scannerOpening++
                screen = AppScreen.SCANNER
            }
            QrRequestOutcome.LOGIN_FIRST -> askPassword()
            else -> {
                screen = AppScreen.QR_LIST
                qrMessage = if (outcome == QrRequestOutcome.BUSY) QrListMessage.BUSY else QrListMessage.STALE
            }
        }
    }

    fun submitScan(text: String) {
        if (scanState == ScanState.READ || screen != AppScreen.SCANNER) return
        scanState = ScanState.READ
        val opening = scannerOpening
        fun left() = screen != AppScreen.SCANNER || opening != scannerOpening
        changed()
        launch {
            val outcome = try {
                bridge.submitQr(text)
            } catch (_: Exception) {
                if (!left()) failScan()
                return@launch
            }
            if (left()) {
                // The code closed or the colleague left while the computer was answering, perhaps to another computer's code.
                if (outcome is QrConnected) quietly { bridge.disconnect(outcome.session) }
                return@launch
            }
            when (outcome) {
                is QrConnected -> open(outcome.session)
                is QrWrongComputer -> {
                    scanState = ScanState.WRONG_COMPUTER
                    changed()
                }
                is QrRejected -> leaveScanner(closeMessage(outcome.reason))
            }
        }
    }

    private fun closeMessage(reason: QrCloseReason) = when (reason) {
        QrCloseReason.EXPIRED -> QrListMessage.EXPIRED
        QrCloseReason.CANCELLED_ON_COMPUTER -> QrListMessage.CANCELLED_ON_COMPUTER
    }

    /** Whether the code still shows on the computer is not known, so it is closed. */
    private fun failScan() {
        if (screen == AppScreen.SCANNER) leaveScanner(QrListMessage.FAILED)
        quietly(bridge::closeQr)
    }

    /** «انصراف» or back in the scanner: the code closes on the computer, no message (FR-13). */
    fun cancelScan() {
        leaveScanner(null)
        quietly(bridge::closeQr)
    }

    private fun leaveScanner(message: QrListMessage?) {
        qrComputer = null
        qrMessage = message
        screen = AppScreen.QR_LIST
        changed()
    }

    private fun open(value: Session) {
        generation++
        session = value
        sessionEvents?.cancel()
        sessionEvents = value.events.also { it.listen(::onEvent) }
        chat = ChatState.of(value.conversation)
        draft.text = ""
        computerOffline = value.computerOffline
        attachments.allow(value.media)
        reconnecting = false
        turnError = null
        refusal = null
        endReason = null
        loginFirst = false
        qrComputer = null
        username = ""
        screen = AppScreen.ASSISTANT
        readSuggestions()
        changed()
    }

    private fun dropSuggestions() {
        suggestionReading++
        suggestions = null
        suggestionsPressed = false
        lateSuggestions = null
    }

    /** Asks anew for each empty conversation: what is near today changes, and so does whom the colleague asked about. */
    private fun readSuggestions() {
        dropSuggestions()
        if (!chat.isEmpty || chat.state != ConversationState.OPEN) return
        val reading = suggestionReading
        launch {
            quietly { bridge.suggestions { if (reading == suggestionReading) suggest(it) } }
            // Nothing came: the general ones show.
            if (reading == suggestionReading && suggestions == null) suggest(emptyList())
        }
    }

    private fun suggest(read: List<Suggestion>) {
        if (suggestions != null) {
            // Later ones only take the place of others while nobody is using them.
            if (read.isEmpty() || draft.text.isNotEmpty() || running) return
            if (suggestionsPressed) {
                lateSuggestions = read
                return
            }
        }
        suggestions = read
        changed()
    }

    /** A finger went down on the suggestions, or left them. */
    fun pressSuggestions(pressed: Boolean) {
        suggestionsPressed = pressed
        val late = lateSuggestions
        if (pressed || late == null) return
        lateSuggestions = null
        val reading = suggestionReading
        // After the tap, which fills the message box.
        loop.post { if (reading == suggestionReading) suggest(late) }
    }

    /** [withPhotos]: from the message box; a button in the conversation sends its words alone. */
    fun send(text: String, withPhotos: Boolean = false) {
        val message = text.trim()
        val photos = if (withPhotos) attachments.photos.toList() else emptyList()
        if (message.isEmpty() && photos.isEmpty() || !canSend) return
        sending = message
        val generation = generation
        launch {
            runTurn { bridge.sendTurn(message, photos) { if (photos.isNotEmpty()) attachments.photosOnTheirWay(it) } }.await()
            if (generation != this.generation) return@launch
            attachments.photosTaken(0)
            attachments.transcriptLeft()
        }
    }

    /**
     * Sends the sound that is ready. The text of a recording goes to the assistant by itself, with the photos. That of an audio
     * file waits for the colleague, as it may be somebody else's words; so does one that is too long or cannot go now.
     */
    fun sendSound() {
        val ready = attachments.voice as? SoundReady ?: return
        if (!canSend) return
        stopsSound = false
        launch {
            attachments.transcribe()
            if (ready.kind != AttachmentKind.RECORDING || attachments.voice !is TranscriptReady) return@launch
            val text = attachments.transcript.text
            if (stopsSound || !canSend || isTooLong(text.trim())) return@launch
            attachments.transcriptOnItsWay(ready.sound)
            send(text, withPhotos = true)
        }
    }

    /**
     * The computer took [text] with [photos]: the message box empties, unless something else is typed by now. Until then it keeps
     * them, so an ended conversation does not lose them (desktop AC-83). Returns its photos.
     */
    private fun taken(text: String, photos: Int): List<ByteArray> {
        if (text != sending) return emptyList()
        sending = null
        val pictures = attachments.photosTaken(photos)
        if (attachments.transcript.text.trim() == text) attachments.transcriptTaken()
        if (draft.text.trim() == text) draft.text = ""
        return pictures
    }

    fun openPicker() {
        if (screen != AppScreen.ASSISTANT) return
        picking = true
        changed()
    }

    fun closePicker() {
        picking = false
        changed()
    }

    /** The microphone button is there: recordings are taken, or will be after a download. */
    val hasMicrophone get() = media.voice || media.speech?.offer != null || media.speech?.installed == true

    val canUseMicrophone get() = canSend && (media.voice || offersSpeech)

    /** The download comes before a recording: always while the computer has no model, once for each newer version. */
    private val offersSpeech: Boolean
        get() {
            val speech = media.speech ?: return false
            val offer = speech.offer ?: return false
            return !speech.installed || offer.version != speechPutOff
        }

    /** How far the download is, in percent, whoever started it; null when there is none. */
    val speechDownload get() = media.speech?.downloading ?: if (installingSpeech) 0 else null

    val canInstallSpeech get() = speechDownload == null && !reconnecting && !computerOffline

    fun useMicrophone() {
        if (screen != AppScreen.ASSISTANT || !canUseMicrophone) return
        if (!offersSpeech) return launch(attachments::record)
        offeringSpeech = true
        changed()
    }

    /** A download goes on without the question. */
    fun closeSpeechOffer() {
        speechPutOff = media.speech?.offer?.version
        offeringSpeech = false
        changed()
    }

    fun installSpeech() {
        if (!offeringSpeech || !canInstallSpeech) return
        val generation = generation
        installingSpeech = true
        speechFailure = null
        changed()
        launch {
            val failed = failureOf { bridge.installSpeechModel() }
            if (generation != this.generation) return@launch
            installingSpeech = false
            if (failed == null) {
                offeringSpeech = false
            } else if (media.speech?.downloading == null) {
                speechFailure = failed
            }
            // Otherwise it was started at the computer at the same moment, and that download shows.
            changed()
        }
    }

    private fun allowMedia(value: MediaAccess) {
        attachments.allow(value)
        if (value.speech?.downloading != null) speechFailure = null
        // Downloaded, or not on offer any more.
        if (value.speech?.offer == null) offeringSpeech = false
    }

    fun openSettings() {
        if (screen != AppScreen.ASSISTANT) return
        settingsOpen = true
        changed()
    }

    fun closeSettings() {
        settingsOpen = false
        changed()
    }

    /** The camera for a photo, after its permission; not when no other photo fits. */
    fun openCamera() {
        if (screen != AppScreen.ASSISTANT || !attachments.hasRoom()) return
        val generation = generation
        launch {
            val allowed = camera.ensure()
            if (generation != this.generation || screen != AppScreen.ASSISTANT) return@launch
            if (!allowed) return@launch attachments.tell(BridgeFailure("mobile.photos.cameraDenied"), settings = true)
            screen = AppScreen.CAMERA
            changed()
        }
    }

    /** [photo]: «همین عکس». */
    fun closeCamera(photo: ByteArray? = null) {
        if (screen != AppScreen.CAMERA) return
        if (photo != null) attachments.addPhoto(photo)
        screen = AppScreen.ASSISTANT
        changed()
    }

    fun decide(token: String, confirm: Boolean) {
        runTurn(token) { bridge.decide(token, confirm) }
    }

    /** Records a payment. It goes once: only another tap of the colleague sends it again (FR-121). */
    fun pay(token: String, method: String, advance: Boolean) {
        runTurn(
            token,
            onFailure = {
                val lost = it.key == NOT_ARRIVED
                if (lost) lostPayment = token
                lost
            },
        ) { bridge.pay(token, method, advance) }
    }

    fun undo(token: String) {
        runTurn(token, onDone = { chat = chat.spendUndo(token) }) { bridge.undo(token) }
    }

    fun recheck(token: String) {
        runTurn(token) { bridge.recheck(token) }
    }

    fun retry() {
        runTurn { bridge.retryTurn() }
    }

    fun stop() {
        stopsSound = true
        val generation = generation
        launch {
            val failed = failureOf { bridge.stopTurn() } ?: return@launch
            if (generation != this.generation) return@launch
            turnError = failed
            changed()
        }
    }

    /** Why [work] failed. Any other error than a [BridgeFailure] shows the general message (MC-4). */
    private inline fun failureOf(work: () -> Unit): BridgeFailure? = try {
        work()
        null
    } catch (failure: Exception) {
        failure as? BridgeFailure ?: BridgeFailure.unexpected
    }

    /** Earlier messages of the open conversation, while the colleague scrolls up (FR-33). */
    fun loadOlder() {
        val id = chat.conversation
        if (id == null || !chat.more || loadingOlder || reconnecting) return
        val generation = generation
        val before = chat.from
        loadingOlder = true
        olderFailed = false
        changed()
        launch {
            var part: HistoryPart? = null
            quietly { part = bridge.messagesBefore(id, before) }
            // What was read may belong to a conversation that is not on screen any more, or came anew meanwhile.
            if (generation != this.generation) return@launch
            loadingOlder = false
            if (chat.conversation == id && chat.from == before) {
                val read = part
                if (read == null) olderFailed = true else chat = chat.withOlder(read)
            }
            changed()
        }
    }

    fun openChats() {
        if (screen == AppScreen.ASSISTANT && !reconnecting) showChats(null)
    }

    private fun showChats(notice: BridgeFailure?) {
        screen = AppScreen.CHATS
        chats = ChatList.EMPTY
        chatsNotice = notice
        changed()
        loadChats()
    }

    fun closeChats() {
        dropChats()
        screen = AppScreen.ASSISTANT
        changed()
    }

    private fun dropChats() {
        listReading++
        chats = ChatList.EMPTY
        chatsNotice = null
        deleting = null
        leaving = null
    }

    /** Reads the list from its start; the rows on screen stay until the answer is there. */
    fun loadChats() = readChats(ChatList.EMPTY)

    fun loadMoreChats() {
        if (chats.more && !chats.loading) readChats(chats)
    }

    /** Reads the page after the rows of [before]. */
    private fun readChats(before: ChatList) {
        if (session == null || reconnecting) return
        val reading = ++listReading
        chats = chats.asLoading()
        changed()
        launch {
            var read: ChatList? = null
            quietly { read = before.withNext(bridge.conversations(before.items.lastOrNull())) }
            if (reading != listReading) return@launch
            chats = read ?: chats.asFailed()
            changed()
        }
    }

    fun openChat(chosen: ListedConversation) {
        if (!canLeave) return
        if (chosen.id == chat.conversation) closeChats() else leave(Leaving(chosen))
    }

    fun newConversation() = leave(Leaving(null))

    /** A waiting card closes with nothing recorded: that is said first. */
    private fun leave(to: Leaving) {
        if (!canLeave) return
        if (!chat.cardWaits) return move(to)
        leaving = to
        changed()
    }

    fun stay() {
        leaving = null
        changed()
    }

    fun leaveCard() {
        val to = leaving
        if (to == null || !canLeave) return
        leaving = null
        move(to)
    }

    private fun move(leaving: Leaving) {
        val generation = generation
        val to = leaving.to
        moving = true
        turnError = null
        chatsNotice = null
        changed()
        launch {
            val failed = failureOf { if (to == null) bridge.newConversation() else bridge.openConversation(to.id) }
            if (generation != this.generation) return@launch
            moving = false
            if (failed == null) {
                if (screen == AppScreen.CHATS) return@launch closeChats()
            } else if (screen == AppScreen.CHATS) {
                val isGone = failed.key == NOT_FOUND
                chatsNotice = if (isGone) gone else failed
                if (isGone && to != null) chats = chats.without(to.id)
            } else {
                turnError = failed
            }
            changed()
        }
    }

    /** The bin only asks (FR-34). */
    fun askDelete(chosen: ListedConversation) {
        if (reconnecting || deletingNow) return
        if (running && chosen.id == chat.conversation) {
            chatsNotice = BridgeFailure("assistant.errors.deleteWhileRunning")
        } else {
            chatsNotice = null
            deleting = chosen
        }
        changed()
    }

    fun keepChat() {
        if (deletingNow) return
        deleting = null
        changed()
    }

    fun deleteChat() {
        val chosen = deleting
        if (chosen == null || deletingNow || reconnecting) return
        val generation = generation
        deletingNow = true
        changed()
        launch {
            val failed = failureOf { bridge.deleteConversation(chosen.id) }
            if (generation != this.generation) return@launch
            deletingNow = false
            // Closed meanwhile: the link dropped, and the list is read again.
            if (deleting === chosen) {
                deleting = null
                // One that is gone already is deleted.
                if (failed == null || failed.key == NOT_FOUND) chats = chats.without(chosen.id) else chatsNotice = failed
            }
            changed()
        }
    }

    /**
     * One turn at a time (FR-24); the box stays locked until it waits for a card or ends. [token]: the card button behind it.
     * [onFailure]: true when it shows the failure itself.
     */
    private fun runTurn(
        token: String? = null,
        onDone: () -> Unit = {},
        onFailure: (BridgeFailure) -> Boolean = { false },
        work: suspend () -> Unit,
    ): Promise<Unit> = async {
        if (!canDecide) return@async
        val generation = generation
        running = true
        tapped = token
        lostPayment = null
        turnError = null
        changed()
        var failed = failureOf { work() }
        if (generation != this.generation) return@async
        // «توقف» while the photos went over: the message is still in the box.
        if (failed?.key == BridgeFailure.stopped.key) failed = null
        if (failed == null) onDone()
        turnError = if (failed != null && onFailure(failed)) null else failed
        running = false
        tapped = null
        // It told to wait for this turn.
        chatsNotice = null
        chat = chat.idle()
        changed()
    }

    /** «قطع اتصال»: no reason line (design notes, `ended`). Wipes first, then tells the computer: the screen never waits for it. */
    fun disconnect() {
        val ended = session
        wipe(null)
        if (ended != null) quietly { bridge.disconnect(ended) }
    }

    private fun onEvent(event: SessionEvent) {
        when (event) {
            is AssistantUpdate -> {
                val news = event.event
                chat = chat.apply(news, System.currentTimeMillis())
                if (news is SentEvent) chat = chat.withPictures(taken(news.text, news.photos))
            }
            is ConversationOpened -> return show(event.conversation)
            is LinkChanged -> return linkChanged(event.reconnecting)
            is ComputerOfflineChanged -> computerOffline = event.offline
            is MediaAccessChanged -> allowMedia(event.media)
            is FileOffered -> return files.offered(event)
            is FileOfferEnded -> return files.offerEnded(event)
            is SessionEnded -> return wipe(event.reason)
        }
        changed()
    }

    private fun show(conversation: ConversationView?) {
        chat = ChatState.of(conversation)
        olderFailed = false
        leaving = null
        conversation?.live?.forEach { if (it is SentEvent) chat = chat.withPictures(taken(it.text, it.photos)) }
        if (conversation?.state == ConversationState.GONE) return showChats(gone)
        if (screen == AppScreen.CONNECTING) screen = AppScreen.ASSISTANT
        // Otherwise as soon as the link is back.
        if (!reconnecting) readSuggestions()
        changed()
    }

    private fun linkChanged(isReconnecting: Boolean) {
        reconnecting = isReconnecting
        stopAwayTimer?.invoke()
        if (isReconnecting) {
            if (screen != AppScreen.CONNECTING) stopAwayTimer = loop.later(AWAY_LIMIT, ::dropConversation)
            if (deletingNow) {
                deleting = null
                chatsNotice = BridgeFailure("mobile.chats.deleteUnknown")
            }
        } else {
            readSuggestions()
            if (screen == AppScreen.CHATS) {
                chatsNotice = null
                loadChats()
            }
        }
        changed()
    }

    /** The computer's content leaves the memory; the connecting screen shows until it is read again (FR-19). */
    private fun dropConversation() {
        stopAwayTimer?.invoke()
        chat = ChatState.EMPTY
        dropSuggestions()
        loadingOlder = false
        olderFailed = false
        turnError = null
        dropChats()
        picking = false
        settingsOpen = false
        offeringSpeech = false
        screen = AppScreen.CONNECTING
        quietly(bridge::forgetConversation)
        changed()
    }

    /** Drops everything the connection showed (FR-17, FR-20, FR-29f). */
    private fun wipe(reason: EndReason?) {
        generation++
        sessionEvents?.cancel()
        sessionEvents = null
        session = null
        stopAwayTimer?.invoke()
        chat = ChatState.EMPTY
        dropSuggestions()
        draft.text = ""
        sending = null
        running = false
        tapped = null
        lostPayment = null
        moving = false
        loadingOlder = false
        olderFailed = false
        dropChats()
        deletingNow = false
        reconnecting = false
        computerOffline = false
        picking = false
        settingsOpen = false
        offeringSpeech = false
        installingSpeech = false
        speechFailure = null
        attachments.clear()
        files.clear()
        turnError = null
        qrComputer = null
        qrMessage = null
        refusal = null
        username = ""
        endReason = reason
        screen = AppScreen.CONNECT
        changed()
    }

    /** The app left the screen. */
    fun onHidden() {
        updates.onHidden()
        if (hiddenAt != null) return
        hiddenAt = clock()
        quietly { bridge.setVisible(false) }
    }

    /** The app comes back, before anything of it is drawn: a conversation that has to go is gone by then (AC-45). */
    fun onVisible() {
        updates.onVisible()
        val since = hiddenAt ?: return
        hiddenAt = null
        if (clock() - since > AWAY_LIMIT) {
            longAbsences++
            if (session == null) changed() else dropConversation()
        }
        quietly { bridge.setVisible(true) }
    }

    /** The app is closing: the connection goes with it (AC-48). */
    fun onClosed() {
        disconnect()
        quietly(bridge::closeQr)
    }

    private companion object {
        const val NOT_ARRIVED = "mobile.errors.notArrived"
        const val NOT_FOUND = "assistant.errors.conversationNotFound"
        val gone = BridgeFailure("mobile.chats.gone")
    }
}
