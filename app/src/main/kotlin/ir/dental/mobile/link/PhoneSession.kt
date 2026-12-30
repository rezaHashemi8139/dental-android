// One connected session: carries requests to the computer and hands what comes back to the screens, until either side ends
// it. A dropped link does not end it: while the app is on screen the session comes back by itself, for as long as it takes
// (FR-19), with a secret that lives only here. After an end nothing of it reaches the screens any more (MC-10).
package ir.dental.mobile.link

import ir.dental.mobile.async.Events
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.launch
import ir.dental.mobile.bridge.*
import kotlin.math.max
import kotlin.math.min

private const val PING_EVERY = 10_000L

/** The computer answers every ping: silent this long, the link is gone. */
private const val SILENCE_LIMIT = 30_000L

/** Back on screen, the link has this long to prove that it still works. */
const val PROOF_TIME = 3000L

/** A file chosen while Android had cut the network waits this long for the link. */
private const val LINK_TIME = 20_000L

/** How often a quiet link looks at the clock. */
private const val POLL = 500L
private const val FRAME_TIME = 15_000L

/** After this long in the background the link is closed: it would only cost battery. Android cuts it anyway. */
const val HIDDEN_LIMIT = 120_000L

/** The longest wait between two tries to come back; the first one is at once. */
private const val MAX_WAIT = 5000L

/** Refusing the resume secret; the older one may still work (RC-5). */
private const val LOST = "mobile.ended.lost"

/** The computer never got it, so nothing was done (FR-121). */
val notArrived get() = BridgeFailure("mobile.errors.notArrived")

/** The frames that answer a request; the computer sends them again to a phone that comes back. */
private val answers = setOf("transcript", "done", "failed")

/** What only shows something: asked again by whoever still wants it. */
private val reading = setOf("conversations", "messages", "suggestions", "open", "delete", "dropAttachments")

/** What needs a conversation on the computer, and starts one when there is none. */
private val startsConversation = setOf("send", "transcribe")

private val goodbye get() = Json("id" to 0L, "type" to "disconnect")

/** Whoever waits for the end of a request, and what it read so far. */
private class Asked(val onProgress: (Long) -> Unit = {}, val onSuggestions: (List<Suggestion>) -> Unit = {}) {
    val end = Promise<Any?>()
    var read: Any? = null

    fun done() = end.complete(read)

    fun fail(failure: BridgeFailure) = end.fail(failure)
}

private class Pending(
    val id: Long,
    /** Null: asked by this session. */
    val asked: Asked?,
    val reads: Boolean,
    /** The first message, for the conversation this request starts. */
    val then: Json?,
)

/** A photo or recording on its way; [id]: the request that announced it. */
private class Upload(val id: Long, val data: ByteArray) {
    var sent = 0
    var received = 0

    /** The next piece, unless enough are on their way. */
    fun nextPiece(): ByteArray? {
        if (sent == data.size || sent - received >= PIECES_AHEAD * PIECE_BYTES) return null
        val start = sent
        sent = min(start + PIECE_BYTES, data.size)
        return data.copyOfRange(start, sent)
    }
}

private class Status(json: Json) {
    val offline = json.flag("offline")
    val mayCreatePatients = json.flag("canCreatePatients")
    val media = mediaFrom(json)
}

/** The computer's `connected` frame. Reading a frame of another shape throws. */
private class ConnectedFrame(json: Json) {
    val secret = json.text("resumeSecret")

    /** The phone keeps its screen, and the frames it missed follow. Otherwise it shows [conversation]. */
    val resumed = json.flag("resumed")

    /** The last numbered frame that [conversation] or the phone's screen has already. */
    val lastSeq = json.long("lastSeq")

    /** The last request the computer took from this phone, 0 for none, and those of them not ended yet. */
    val lastRequest = json.long("lastRequest")
    val running = json.longs("running").toSet()
    val status = Status(json)

    /** Whether the computer answers a request for suggestions; an older one would close the link. */
    val suggests = json["suggestions"] == true

    /** The computer's file that still waits for an answer. */
    val fileOffer = json.jsonOrNull("fileOffer")?.let(::offerFrom)
    val conversation = json.jsonOrNull("conversation")?.let { conversationFrom(it, status.mayCreatePatients) }
}

private fun offerFrom(json: Json) = FileOffered(json.long("file"), name = json.text("name"), size = json.long("size"))

/**
 * Serves the link of [loggedIn] from its making on. Throws, with the link closed, when the computer's answer has another shape.
 */
class PhoneSession(
    loggedIn: LoggedIn,
    private val clock: () -> Long,
    /** Looks for the session's computer at these addresses, the first being where it was last. */
    private val reach: suspend (List<Address>) -> Reached,
    /** [reconnecting] changed. */
    private val onLink: (PhoneSession) -> Unit,
    /** The session is over, however it ended. Called once. */
    private val onEnd: (PhoneSession) -> Unit,
    /** The app is in the background already, since then by [clock]. */
    private var hiddenSince: Long? = null,
) {
    private val events = Events<SessionEvent>()

    /** What the screens get of it. */
    val session: Session
    private var over = false

    /** Null while the link is down. */
    private var link: Link? = loggedIn.computer.link

    /** The conversation on screen; null until the first message starts one. */
    private var conversation: String?
    private var mayCreatePatients: Boolean
    private var suggests: Boolean

    /** The number of the last request sent; the computer knows them by it, on every link. */
    private var lastRequest = 0L

    /** Requests without an answer yet, in the order they were sent. */
    private var pending = ArrayList<Pending>()

    /** Those of an earlier link that ended meanwhile: whatever is kept of them comes before the next pong. */
    private var settling = emptyList<Long>()

    /** What is on its way to the computer, one at a time. */
    private var upload: Upload? = null

    /** Files on their way, one in each direction. They end with their link. */
    private val outgoing = OutgoingFile()
    private val incoming = IncomingFile(events::add)

    /** Completed when the colleague stops a file that waits for the link. */
    private var sendWaits: Promise<Unit>? = null
    private var takeWaits: Promise<Unit>? = null

    /** For the next link, and the one before it until the computer proved that it counts no more (RC-5). */
    private var secret: String
    private var olderSecret: String? = null

    /** The last numbered frame. */
    private var lastSeq: Long

    /** The screens dropped what they showed: no events until the conversation came anew. */
    private var needsConversation = false

    /** Back on screen: the link must prove itself. */
    private var probe = false

    /** It was asked to, and has not answered yet. */
    private var proving = false

    /** Something changed that is worth a try at once. */
    private var woken = false
    private var addresses = listOf(loggedIn.computer.address)
    private var change = Promise<Unit>()

    val reconnecting get() = !over && link == null

    init {
        val computer = loggedIn.computer
        val connected = try {
            ConnectedFrame(loggedIn.connected)
        } catch (_: Exception) {
            computer.link.destroy()
            throw BridgeFailure.unexpected
        }
        secret = connected.secret
        lastSeq = connected.lastSeq
        mayCreatePatients = connected.status.mayCreatePatients
        suggests = connected.suggests
        conversation = idOf(connected.conversation)
        session = Session(
            events = events,
            fullName = computer.certificate.fullName,
            hostname = computer.hostname,
            media = connected.status.media,
            conversation = connected.conversation,
            computerOffline = connected.status.offline,
            isDemo = computer.certificate.isDemo,
        )
        launch { serve(computer.link) }
    }

    // What the screens ask.

    /** Sends a request; returns what it read when it ended or waits for a card's button. Throws [BridgeFailure]. */
    suspend fun request(frame: Json): Any? {
        val asked = Asked()
        if (frame["type"] in startsConversation && conversation == null) {
            ask(asked, Json("type" to "newConversation"), then = frame)
        } else {
            ask(asked, frame)
        }
        return asked.end.await()
    }

    /** See [BridgeClient.suggestions]. */
    suspend fun suggestions(onRead: (List<Suggestion>) -> Unit) {
        if (!suggests) return
        val asked = Asked(onSuggestions = onRead)
        ask(asked, Json("type" to "suggestions"))
        asked.end.await()
    }

    /**
     * Sends a photo or recording ahead of the message it belongs to, one at a time; returns the number that the message names it
     * by. It never survives its link: the colleague sends again.
     */
    suspend fun attach(kind: AttachmentKind, data: ByteArray, onProgress: (Long) -> Unit): Long {
        if (over || upload != null) throw BridgeFailure.unexpected
        val link = link ?: throw notArrived
        val asked = Asked(onProgress)
        val id = number(asked, reads = true)
        upload = Upload(id, data)
        link.send(Json("id" to id, "type" to "attach", "kind" to kind.wire, "size" to data.size))
        sendPieces(link)
        asked.end.await()
        return id
    }

    /**
     * The colleague stopped, or a part of the message failed: the computer forgets what was attached. The attachment on its way
     * fails with [BridgeFailure.stopped].
     */
    fun dropAttachments() {
        upload?.let { answered(it.id)?.asked?.fail(BridgeFailure.stopped) }
        ask(null, Json("type" to "dropAttachments"))
    }

    /** See [BridgeClient.sendFile]. */
    suspend fun sendFile(name: String, size: Long, content: FileReader, onAccepted: () -> Unit, onProgress: (Long) -> Unit) {
        if (over || outgoing.isBusy || sendWaits != null) throw BridgeFailure.unexpected
        var link = provenLink
        if (link == null) {
            val stopped = Promise<Unit>().also { sendWaits = it }
            try {
                link = linkBack(stopped)
            } finally {
                sendWaits = null
            }
            if (link == null) throw fileBroken
        }
        val asked = Asked(onProgress)
        val id = number(asked, reads = true)
        outgoing.start(id, size, content, link, onAccepted, onUnreadable = { stopSending(fileUnreadable) })
        link.send(Json("id" to id, "type" to "sendFile", "name" to name, "size" to size))
        asked.end.await()
    }

    /** See [BridgeClient.stopSending]. */
    fun stopSending() {
        val waits = sendWaits
        if (waits != null) waits.complete(Unit) else stopSending(BridgeFailure.stopped)
    }

    private fun stopSending(why: BridgeFailure) {
        val id = outgoing.request ?: return
        link?.send(Json("type" to "stopFile", "request" to id))
        answered(id)?.asked?.fail(why)
    }

    /** See [BridgeClient.takeFile]. */
    suspend fun takeFile(file: Long, target: FileWriter, onProgress: (Long) -> Unit) {
        var link = provenLink
        if (link == null) {
            val stopped = Promise<Unit>().also { takeWaits = it }
            try {
                link = linkBack(stopped)
            } catch (failure: BridgeFailure) {
                declineFile(file)
                IncomingFile.discard(target)
                throw failure
            } finally {
                takeWaits = null
            }
        }
        incoming.take(file, target, link, onProgress)
    }

    /** See [BridgeClient.declineFile]. */
    fun declineFile(file: Long) = incoming.decline(file, link)

    /** See [BridgeClient.stopTaking]. */
    fun stopTaking() {
        val waits = takeWaits
        if (waits != null) waits.complete(Unit) else incoming.stop()
    }

    /** The link, unless Android may have cut it without a word. */
    private val provenLink: Link? get() = if (hiddenSince != null || probe || proving) null else link

    /**
     * Android cuts the network while one of its own screens covers the app: the link after that, null when it does not come back
     * soon. Throws [BridgeFailure.stopped] once [stopped] completes.
     */
    private suspend fun linkBack(stopped: Promise<Unit>): Link? {
        val deadline = ticks() + LINK_TIME
        stopped.then { changed() }
        while (provenLink == null && !over && !stopped.isDone) {
            if (!change.within(deadline - ticks())) return null
        }
        if (stopped.isDone) throw BridgeFailure.stopped
        return provenLink
    }

    /** The app went to the background or came back. */
    fun setVisible(visible: Boolean) {
        hiddenSince = if (visible) null else clock()
        probe = visible
        woken = visible
        changed()
    }

    /** Where computers were found on the network now: this one may have another address. */
    fun setAddresses(found: List<Address>) {
        val home = addresses.first()
        addresses = listOf(home) + found.filter { it != home }
        woken = true
        changed()
    }

    /** The screens dropped everything they showed: the conversation comes anew, on this link or with the next one. */
    fun forgetConversation() {
        needsConversation = true
        if (link != null) readConversation()
    }

    /** Ends the session without telling the screens, which asked for it. */
    fun disconnect() = end(null)

    // The end.

    private fun end(reason: EndReason?) {
        if (over) return
        over = true
        if (reason != null) events.add(SessionEnded(reason))
        val waiting = pending
        pending = ArrayList()
        settling = emptyList()
        upload = null
        outgoing.clear()
        incoming.end()
        secret = ""
        olderSecret = null
        val link = link
        this.link = null
        if (link != null) launch { link.closeAfter(goodbye) }
        changed()
        onEnd(this)
        for (request in waiting) request.asked?.fail(BridgeFailure.unexpected)
    }

    // Requests.

    /** The number of a request that goes out now. */
    private fun number(asked: Asked?, reads: Boolean, then: Json? = null): Long {
        pending += Pending(++lastRequest, asked, reads, then)
        return lastRequest
    }

    private fun ask(asked: Asked?, frame: Json, then: Json? = null) {
        val link = link
        if (over || link == null) {
            asked?.fail(if (over) BridgeFailure.unexpected else notArrived)
            return
        }
        val id = number(asked, reads = frame["type"] in reading, then = then)
        link.send(frame.after("id" to id))
    }

    private fun ping() = link?.send(Json("id" to 0L, "type" to "ping"))

    private fun sendPieces(link: Link) {
        val upload = upload ?: return
        while (true) link.sendPiece(upload.id, upload.nextPiece() ?: return)
    }

    /** The computer has [bytes] of the attachment or file of request [request]. */
    private fun received(request: Long, bytes: Long) {
        val upload = upload
        if (outgoing.request == request) {
            outgoing.received(bytes)
        } else if (upload != null && upload.id == request) {
            upload.received = min(bytes, upload.sent.toLong()).toInt()
            link?.let(::sendPieces)
        } else {
            return
        }
        asked(request)?.onProgress?.invoke(bytes)
    }

    private fun asked(request: Long): Asked? = pending.find { it.id == request }?.asked

    /** Takes a request out that has its answer now; null when it had one. */
    private fun answered(request: Long): Pending? {
        if (upload?.id == request) upload = null
        if (outgoing.request == request) outgoing.clear()
        return pending.find { it.id == request }?.also { pending -= it }
    }

    /** Request [request] is done; the first message goes into the conversation it started. */
    private fun settle(request: Long) {
        val pending = answered(request) ?: return
        if (pending.then != null) ask(pending.asked, pending.then) else pending.asked?.done()
    }

    // The conversation.

    private fun idOf(conversation: ConversationView?) = conversation?.takeIf { it.state != ConversationState.GONE }?.id

    /** Asks for the conversation on screen again; without one there is nothing to wait for. */
    private fun readConversation() {
        val conversation = conversation
        if (conversation != null) ask(null, Json("type" to "open", "conversation" to conversation)) else show(null)
    }

    private fun show(conversation: ConversationView?) {
        this.conversation = idOf(conversation)
        needsConversation = false
        events.add(ConversationOpened(conversation))
    }

    private fun tellStatus(status: Status) {
        mayCreatePatients = status.mayCreatePatients
        events.add(ComputerOfflineChanged(status.offline))
        events.add(MediaAccessChanged(status.media))
    }

    // The links.

    private suspend fun serve(link: Link) {
        val reason = try {
            serveLinks(link)
        } catch (_: Exception) {
            EndReason.LINK_LOST
        }
        end(reason)
    }

    /** Reads links until the session is over; returns why. */
    private suspend fun serveLinks(first: Link): EndReason {
        var link = first
        while (true) {
            serveLink(link)?.let { return it }
            linkDropped(link)
            val back = comeBack()
            link = back.link ?: return back.over ?: EndReason.LINK_LOST
        }
    }

    /** Reads one link; null when it dropped. */
    private suspend fun serveLink(link: Link): EndReason? {
        var pinged = clock()
        var heard = pinged
        var mustAnswerBy: Long? = null
        while (true) {
            if (over) return EndReason.LINK_LOST
            // A file on its way goes on, as long as Android lets it.
            val transfers = outgoing.isMoving || incoming.isMoving
            val since = hiddenSince
            if (since != null && !transfers && clock() - since >= HIDDEN_LIMIT) return null
            val probe = probe
            this.probe = false
            if (probe) {
                mustAnswerBy = clock() + PROOF_TIME
                proving = true
            }
            if (probe || clock() - pinged >= PING_EVERY) {
                ping()
                pinged = clock()
            }
            try {
                // First what arrived while the phone slept: it may say why the session ended.
                if (!link.wait(POLL)) {
                    val now = clock()
                    if (now - heard > SILENCE_LIMIT || (mustAnswerBy != null && now >= mustAnswerBy)) return null
                    continue
                }
                val next = link.receiveAny(FRAME_TIME)
                if (over) return EndReason.LINK_LOST
                heard = clock()
                mustAnswerBy = null
                if (proving) {
                    proving = false
                    changed()
                }
                when (next) {
                    is IncomingPiece -> incoming.piece(next.file, next.bytes)
                    is IncomingFrame -> take(next.json)?.let { return it }
                }
            } catch (_: LinkBroken) {
                return null
            } catch (_: Exception) {
                // Not a frame this app knows: it must not come again.
                needsConversation = true
                return null
            }
        }
    }

    /** Handles one frame; the reason when it ends the session. Throws when it has another shape. */
    private fun take(frame: Json): EndReason? {
        val type = frame.text("type")
        val seq = frame.longOrNull("seq")
        if (seq != null) {
            // Answers may come twice; the first one settles the request.
            if (seq <= lastSeq && type !in answers) return null
            lastSeq = max(lastSeq, seq)
        }
        when (type) {
            "assistant" -> if (!needsConversation && conversation != null && frame["conversation"] == conversation) {
                events.add(AssistantUpdate(eventFrom(frame.json("event"), mayCreatePatients)))
            }
            "conversation" -> show(conversationFrom(frame, mayCreatePatients))
            "conversations" -> pageFrom(frame).let { asked(frame.long("request"))?.read = it }
            "messages" -> partFrom(frame).let { asked(frame.long("request"))?.read = it }
            "suggestions" -> suggestionsFrom(frame).let { asked(frame.long("request"))?.onSuggestions?.invoke(it) }
            "transcript" -> frame.text("text").let { asked(frame.long("request"))?.read = it }
            "done" -> settle(frame.long("request"))
            "failed" -> {
                val failure = failureFrom(frame.json("message"))
                val pending = answered(frame.long("request")) ?: return null
                if (pending.asked != null) {
                    pending.asked.fail(failure)
                } else {
                    // What the session itself asked for: the next link starts afresh.
                    needsConversation = true
                    link?.destroy()
                }
            }
            "connectivity" -> tellStatus(Status(frame))
            "received" -> received(frame.long("request"), frame.long("bytes"))
            "fileAccepted" -> if (outgoing.request == frame.long("request")) outgoing.accepted()
            "fileOffer" -> incoming.offered(offerFrom(frame))
            "fileWithdrawn" -> incoming.withdrawn(frame.long("file"), failureFrom(frame.json("message")))
            "ended" -> return endReason(messageKey(frame))
            "pong" -> {
                olderSecret = null
                val settled = settling
                settling = emptyList()
                settled.forEach(::settle)
            }
            // Before a session only.
            "welcome", "qrShown", "refused", "connected" -> return EndReason.LINK_LOST
            else -> throw LinkRefused("unknown frame")
        }
        return null
    }

    private fun endReason(key: String?) = when (key) {
        "mobile.ended.locked" -> EndReason.COMPUTER_SESSION_ENDED
        "mobile.ended.replaced" -> EndReason.REPLACED
        "mobile.ended.byComputer" -> EndReason.BY_COMPUTER
        "mobile.errors.roleNotAllowed" -> EndReason.ROLE_REMOVED
        else -> EndReason.LINK_LOST
    }

    private fun linkDropped(link: Link) {
        link.destroy()
        if (over) return
        this.link = null
        proving = false
        val reads = pending.filter { it.reads }
        pending.removeAll { it.reads }
        val uploading = upload?.id
        val sending = outgoing.request
        upload = null
        outgoing.clear()
        events.add(LinkChanged(reconnecting = true))
        incoming.linkDropped()
        onLink(this)
        for (read in reads) {
            read.asked?.fail(
                when (read.id) {
                    // Its message was not sent yet.
                    uploading -> notArrived
                    sending -> fileBroken
                    else -> BridgeFailure.unexpected
                },
            )
        }
    }

    /** The link when the session is back, why when it is over, neither to try again. */
    private class Back(val link: Link?, val over: EndReason?)

    /** Tries to come back until it works or the session is over, only while the app is on screen. */
    private suspend fun comeBack(): Back {
        var wait = 0L
        var others = 0
        while (true) {
            pause(wait)
            if (over) return Back(null, EndReason.LINK_LOST)
            when (val reached = reach(addresses)) {
                is ReachedOpen -> {
                    val back = resume(reached.computer)
                    if (back.link != null || back.over != null) return back
                    others = 0
                }
                // Asked twice: the network's records of a computer with a new address may come a moment later.
                is ReachedOther -> if (++others == 2) return Back(null, EndReason.COMPUTER_SESSION_ENDED)
                is ReachedNobody -> others = 0
            }
            wait = min(wait + 1000, MAX_WAIT)
        }
    }

    private fun changed() {
        val changed = change
        change = Promise()
        changed.complete(Unit)
    }

    /** Waits [wait] ms, or less when something changes, and in any case until the app is on screen. */
    private suspend fun pause(wait: Long) {
        val deadline = ticks() + wait
        while (!woken && !over && ticks() < deadline) change.within(deadline - ticks())
        while (hiddenSince != null && !over) change.await()
        woken = false
    }

    /** Shows the secret on a new link to the session's computer. */
    private suspend fun resume(computer: OpenComputer): Back {
        val link = computer.link
        var back = false
        try {
            if (over) return Back(null, EndReason.LINK_LOST)
            link.send(Json("type" to "resume", "secret" to secret, "lastSeq" to if (needsConversation) null else lastSeq))
            val answer = link.receive(FRAME_TIME)
            if (answer["type"] == "connected") {
                val connected = ConnectedFrame(answer)
                back = true
                if (over) {
                    // The colleague disconnected meanwhile.
                    launch { link.closeAfter(goodbye) }
                    return Back(null, EndReason.LINK_LOST)
                }
                resumed(computer.address, link, connected)
                return Back(link, null)
            }
            if (over) return Back(null, EndReason.LINK_LOST)
            if (answer["type"] != "refused") return Back(null, null)
            val key = messageKey(answer)
            val older = olderSecret
            if (key != LOST || older == null) return Back(null, endReason(key))
            secret = older
            olderSecret = null
            return Back(null, null)
        } catch (_: Exception) {
            return Back(null, null)
        } finally {
            if (!back) link.destroy()
        }
    }

    private fun resumed(address: Address, link: Link, connected: ConnectedFrame) {
        olderSecret = secret
        secret = connected.secret
        suggests = connected.suggests
        addresses = listOf(address) + addresses.filter { it != address }
        probe = false
        if (!connected.resumed) lastSeq = connected.lastSeq
        val lost = pending.filter { it.id > connected.lastRequest }
        pending.removeAll { it.id > connected.lastRequest }
        settling = pending.map { it.id }.filter { it !in connected.running }
        this.link = link
        // These never reached the computer, so nothing was done; never sent again by itself.
        for (request in lost) request.asked?.fail(notArrived)
        if (!connected.resumed) {
            show(connected.conversation)
        } else if (needsConversation) {
            // Dropped while this link was opening.
            readConversation()
        }
        tellStatus(connected.status)
        events.add(LinkChanged(reconnecting = false))
        incoming.resumed(connected.fileOffer, link)
        onLink(this)
        changed()
        // Proves that the new secret arrived: the old one counts no more.
        ping()
    }
}
