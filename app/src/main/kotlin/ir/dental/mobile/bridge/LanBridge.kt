package ir.dental.mobile.bridge

import ir.dental.mobile.async.Events
import ir.dental.mobile.async.launch
import ir.dental.mobile.async.loop
import ir.dental.mobile.link.*

/**
 * Where computers may be listening, as "192.168.1.5:47616", in the order they appeared. Only a hint from the network: the bridge
 * (Computers.kt) drops every address outside it, and trusts a computer only after its handshake.
 */
interface ComputerFinder {
    val addresses: List<String>

    /** Looks for computers until [stop]; [changed] is called when [addresses] changed. */
    fun start(changed: () -> Unit)

    fun stop()
}

private const val CHECK_EVERY = 10_000L

/** Presence records take a moment to arrive; before that "no computer" would be wrong. */
private const val FIRST_ANSWERS = 4000L

/** The real client: the package `link` makes every connection and every check, this class searches and keeps the screens told. */
class LanBridge(
    private val finder: ComputerFinder,
    private val computers: Computers,
    /** Time that goes on while the phone sleeps, in ms. */
    private val clock: () -> Long,
) : BridgeClient {
    override val discovery = Events<Discovery>()
    override val qrClosed = Events<QrCloseReason?>()

    /** The last answer that is on screen; null while it says "searching". */
    private var shown: Discovery? = null
    private var stopChecks = {}
    private var checking = false
    private var searchStart = ticks()

    /** Grows whenever the search starts or stops, so an answer of an earlier one is dropped. */
    private var search = 0

    /** Since when the app is in the background; null while it is on screen. A session that starts meanwhile gets it. */
    private var hiddenSince: Long? = null
    private var visible = true
    private var loggingIn = false
    private val scanner = QrScanner(computers, onClosed = qrClosed::add)

    /** The app's one session, if any. */
    private var session: PhoneSession? = null

    private val addresses get() = computers.usable(finder.addresses)

    init {
        searchAgain()
    }

    override fun searchAgain() {
        if (session != null) return
        shown = null
        discovery.add(Discovery(DiscoveryStatus.SEARCHING))
        startSearch()
    }

    /** Searches while the app is on screen and nothing is connected. */
    private fun startSearch() {
        search++
        stopChecks()
        searchStart = ticks()
        // Without the service nothing is found, and the screen says so.
        runCatching { finder.start { launch { check() } } }
        val first = loop.later(FIRST_ANSWERS) { launch { check() } }
        var next = {}
        fun again() {
            next = loop.later(CHECK_EVERY) {
                again()
                launch { check() }
            }
        }
        again()
        stopChecks = {
            first()
            next()
        }
    }

    private fun stopSearch() {
        search++
        stopChecks()
        runCatching { finder.stop() }
    }

    /** Asks the found computers who is logged in, and shows the answer when it changed. */
    private suspend fun check() {
        if (checking || loggingIn || scanner.isShown || session != null || !visible) return
        val addresses = finder.addresses
        if (addresses.isEmpty() && ticks() - searchStart < FIRST_ANSWERS) return
        checking = true
        val search = search
        try {
            val found = computers.askAll(computers.usable(addresses))
            val state = discoveryOf(found)
            found.close()
            if (search != this.search || loggingIn || isSame(state, shown)) return
            shown = state
            discovery.add(state)
        } finally {
            checking = false
            // The search started again or a computer appeared while the others were asked.
            if (search != this.search || addresses.toSet() != finder.addresses.toSet()) launch { check() }
        }
    }

    private fun isSame(a: Discovery, b: Discovery?): Boolean =
        b != null && a.status == b.status && a.otherVersion == b.otherVersion && a.computers.size == b.computers.size &&
            a.computers.indices.all {
                val one = a.computers[it]
                val other = b.computers[it]
                one.id == other.id && one.known == other.known && one.fullName == other.fullName && one.hostname == other.hostname
            }

    /** Names come from the certificate, except the computer's own name (MC-7). */
    private suspend fun discoveryOf(found: Found): Discovery {
        val otherVersion = found.otherVersion
        return when {
            found.computers.isNotEmpty() -> Discovery(
                DiscoveryStatus.FOUND,
                found.computers.filter { it.mobileAllowed }.map {
                    Computer(
                        id = it.certificate.fingerprint,
                        fullName = it.certificate.fullName,
                        hostname = it.hostname,
                        known = computers.known.keyFor(it.certificate) != null,
                    )
                },
            )
            otherVersion != null -> Discovery(DiscoveryStatus.OTHER_VERSION, otherVersion = otherVersion)
            found.noAccount -> Discovery(DiscoveryStatus.NO_ACCOUNT)
            else -> Discovery(DiscoveryStatus.NO_COMPUTER)
        }
    }

    override fun setVisible(visible: Boolean) {
        this.visible = visible
        val session = session
        hiddenSince = if (visible) null else clock()
        if (session != null) {
            session.setVisible(visible)
            seek(session)
        } else if (visible) {
            startSearch()
        } else {
            stopSearch()
        }
    }

    /** Looks for the computer of [session] while its link is down: its address may have changed. */
    private fun seek(session: PhoneSession) {
        if (this.session !== session) return
        // It is still tried where it was last.
        runCatching {
            if (session.reconnecting && visible) finder.start { session.setAddresses(addresses) } else finder.stop()
        }
    }

    override suspend fun login(username: String, password: String): ConnectOutcome = guarded {
        loggingIn = true
        try {
            // The session of before, if any, ends first (MC-10).
            scanner.close()
            session?.disconnect()
            Connected(open(computers.login(addresses, username, password)))
        } catch (refused: RefusedLogin) {
            refused.refused
        } finally {
            loggingIn = false
        }
    }

    /** Makes a logged-in link the app's one session. */
    private fun open(loggedIn: LoggedIn): Session {
        val fingerprint = loggedIn.computer.certificate.fingerprint
        val opened = PhoneSession(
            loggedIn,
            clock = clock,
            reach = { computers.reach(it, fingerprint) },
            onLink = ::seek,
            onEnd = ::ended,
            hiddenSince = hiddenSince,
        )
        session = opened
        stopSearch()
        return opened.session
    }

    private fun ended(session: PhoneSession) {
        if (this.session !== session) return
        this.session = null
        shown = null
        discovery.add(Discovery(DiscoveryStatus.SEARCHING))
        if (visible) startSearch()
    }

    override fun disconnect(session: Session) {
        this.session?.let { if (it.session === session) it.disconnect() }
    }

    private val connected get() = session ?: throw BridgeFailure.unexpected

    /** Sends a request of the app's session; what it reads, if anything. */
    private suspend fun request(vararg frame: Pair<String, Any?>): Any? = guarded { connected.request(Json(*frame)) }

    override suspend fun sendTurn(text: String, photos: List<ByteArray>, onProgress: (Double) -> Unit) {
        guarded {
            val session = connected
            val attached = attach(session, AttachmentKind.PHOTO, photos, onProgress)
            val frame = Json("type" to "send", "text" to text, TIME_ZONE)
            session.request(if (photos.isEmpty()) frame else frame.after("photos" to attached))
        }
    }

    override suspend fun transcribe(kind: AttachmentKind, sound: ByteArray, onProgress: (Double) -> Unit): String = guarded {
        val session = connected
        val attached = attach(session, kind, listOf(sound), onProgress).single()
        session.request(Json("type" to "transcribe", "attachment" to attached, TIME_ZONE)) as? String ?: throw BridgeFailure.unexpected
    }

    override suspend fun installSpeechModel() {
        request("type" to "installSpeechModel")
    }

    override suspend fun discardTranscript() {
        request("type" to "discardTranscript")
    }

    /** Photos or sound are on their way to [session]. */
    private var attaching = false

    /**
     * Sends [all] ahead of the message they belong to (FR-37); returns their numbers when the computer has them whole. When one
     * fails, it forgets the others too: nothing is sent again by itself.
     */
    private suspend fun attach(
        session: PhoneSession,
        kind: AttachmentKind,
        all: List<ByteArray>,
        onProgress: (Double) -> Unit,
    ): List<Long> {
        if (all.isEmpty()) return emptyList()
        if (attaching) throw BridgeFailure.unexpected
        val size = all.sumOf { it.size }.toDouble()
        val numbers = ArrayList<Long>()
        var before = 0L
        attaching = true
        try {
            onProgress(0.0)
            for (data in all) {
                numbers += session.attach(kind, data) { onProgress((before + it) / size) }
                before += data.size
                onProgress(before / size)
            }
            return numbers
        } catch (failure: BridgeFailure) {
            if (failure !== BridgeFailure.stopped) session.dropAttachments()
            throw failure
        } finally {
            attaching = false
        }
    }

    override suspend fun stopTurn() {
        guarded {
            // Nothing was asked yet: what is on its way fails with [BridgeFailure.stopped].
            if (attaching) connected.dropAttachments() else connected.request(Json("type" to "stop"))
        }
    }

    override suspend fun decide(token: String, confirm: Boolean) {
        request("type" to "decide", "token" to token, "confirm" to confirm)
    }

    override suspend fun pay(token: String, method: String, advance: Boolean) {
        request("type" to "decide", "token" to token, "confirm" to true, "payment" to Json("method" to method, "advance" to advance))
    }

    override suspend fun undo(token: String) {
        request("type" to "undo", "token" to token)
    }

    override suspend fun recheck(token: String) {
        request("type" to "recheck", "token" to token)
    }

    override suspend fun retryTurn() {
        request("type" to "retry")
    }

    override suspend fun newConversation() {
        request("type" to "newConversation")
    }

    override suspend fun conversations(after: ListedConversation?): ConversationPage = request(
        "type" to "conversations",
        "after" to after?.let { Json("updatedAt" to it.updatedAt, "id" to it.id) },
    ) as? ConversationPage ?: throw BridgeFailure.unexpected

    override suspend fun suggestions(onRead: (List<Suggestion>) -> Unit) = guarded { connected.suggestions(onRead) }

    override suspend fun openConversation(id: String) {
        request("type" to "open", "conversation" to id)
    }

    override suspend fun messagesBefore(id: String, before: Int): HistoryPart =
        request("type" to "messages", "conversation" to id, "before" to before) as? HistoryPart ?: throw BridgeFailure.unexpected

    override suspend fun deleteConversation(id: String) {
        request("type" to "delete", "conversation" to id)
    }

    override suspend fun sendFile(name: String, size: Long, content: FileReader, onAccepted: () -> Unit, onProgress: (Long) -> Unit) =
        guarded { connected.sendFile(name, size, content, onAccepted, onProgress) }

    override fun stopSending() {
        session?.stopSending()
    }

    override suspend fun takeFile(file: Long, target: FileWriter, onProgress: (Long) -> Unit) = guarded {
        val session = session
        if (session == null) {
            target.discard()
            throw BridgeFailure.unexpected
        }
        session.takeFile(file, target, onProgress)
    }

    override fun declineFile(file: Long) {
        session?.declineFile(file)
    }

    override fun stopTaking() {
        session?.stopTaking()
    }

    override fun forgetConversation() {
        session?.forgetConversation()
    }

    override suspend fun requestQr(computerId: String): QrRequestOutcome = guarded {
        try {
            scanner.request(addresses, computerId)
            QrRequestOutcome.SHOWN
        } catch (no: NoCodeShown) {
            when (no.why) {
                NoCode.BUSY -> QrRequestOutcome.BUSY
                NoCode.UNKNOWN_PHONE -> {
                    // The list learns it first, so the next tap does not ask that computer again.
                    check()
                    QrRequestOutcome.LOGIN_FIRST
                }
                NoCode.UNAVAILABLE -> {
                    // The list without it comes first: the screen says it was refreshed (FR-10).
                    check()
                    QrRequestOutcome.UNAVAILABLE
                }
                NoCode.FAILED -> throw BridgeFailure.unexpected
            }
        }
    }

    override suspend fun submitQr(scannedText: String): QrSubmitOutcome = guarded {
        when (val scanned = scanner.submit(scannedText)) {
            is ScannedForeign -> QrWrongComputer
            is ScannedClosed -> QrRejected(scanned.reason ?: throw BridgeFailure.unexpected)
            is ScannedConnected -> {
                // An earlier session ends before the new one starts (MC-10).
                session?.disconnect()
                QrConnected(open(scanned.loggedIn))
            }
        }
    }

    override fun closeQr() = scanner.close()

    /** Any other error becomes a general one, without its text (MC-4). */
    private inline fun <T> guarded(work: () -> T): T = try {
        work()
    } catch (failure: BridgeFailure) {
        throw failure
    } catch (_: Exception) {
        throw BridgeFailure.unexpected
    }

    private companion object {
        /** The phone's time zone is not known yet; the computer works in its own. */
        val TIME_ZONE = "timeZone" to ""
    }
}
