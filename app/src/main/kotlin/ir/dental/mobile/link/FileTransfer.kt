// Files between the phone and the computer (files.rs of the desktop's crate `phone-protocol`): the receiver first says where
// the file goes, then it follows in pieces, at most [PIECES_AHEAD] more than the receiver has written. Never in memory as a
// whole, so its size has no limit. A file on its way ends with its link, and what was written of it is deleted. An offer that
// waits for an answer outlives its link: Android cuts the network while its own screen asks for the place.
package ir.dental.mobile.link

import ir.dental.mobile.async.InOrder
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.launch
import ir.dental.mobile.bridge.BridgeFailure
import ir.dental.mobile.bridge.FileOfferEnded
import ir.dental.mobile.bridge.FileOffered
import ir.dental.mobile.bridge.FileReader
import ir.dental.mobile.bridge.FileWriter
import ir.dental.mobile.bridge.SessionEvent
import kotlin.math.min

val fileBroken get() = BridgeFailure("mobile.files.broken")
val fileUnreadable get() = BridgeFailure("mobile.files.unreadable")

/** The file on its way to the computer. Its request is the session's: this only sends the pieces. */
class OutgoingFile {
    private class Sending(
        val request: Long,
        val size: Long,
        val content: FileReader,
        val link: Link,
        val onAccepted: () -> Unit,
        val onUnreadable: () -> Unit,
    ) {
        var accepted = false
        var reading = false
        var sent = 0L
        var received = 0L
    }

    private var file: Sending? = null

    val isBusy get() = file != null

    /** Its pieces go over; before that the colleague may still choose a place. */
    val isMoving get() = file?.accepted ?: false

    val request get() = file?.request

    /** [onUnreadable]: the file cannot be read any more, or got shorter meanwhile. */
    fun start(request: Long, size: Long, content: FileReader, link: Link, onAccepted: () -> Unit, onUnreadable: () -> Unit) {
        file = Sending(request, size, content, link, onAccepted, onUnreadable)
    }

    fun accepted() {
        val file = file ?: return
        if (file.accepted) return
        file.accepted = true
        file.onAccepted()
        launch { send(file) }
    }

    /** The computer has written [bytes] of it. */
    fun received(bytes: Long) {
        val file = file ?: return
        file.received = min(bytes, file.sent)
        launch { send(file) }
    }

    /** It is over; a piece being read is not sent any more. */
    fun clear() {
        file = null
    }

    private suspend fun send(file: Sending) {
        if (file.reading || !file.accepted) return
        file.reading = true
        try {
            while (this.file === file && file.sent < file.size && file.sent - file.received < PIECES_AHEAD * PIECE_BYTES) {
                val length = min(PIECE_BYTES.toLong(), file.size - file.sent).toInt()
                val piece = file.content.read(length)
                if (this.file !== file) return
                if (piece.size != length) throw fileUnreadable
                file.link.sendPiece(file.request, piece)
                file.sent += length
            }
        } catch (_: Exception) {
            if (this.file === file) file.onUnreadable()
        } finally {
            file.reading = false
        }
    }
}

/** The file on its way from the computer. */
class IncomingFile(
    /** Gets what happens to an offer before it is taken. */
    private val tell: (SessionEvent) -> Unit,
) {
    private class Taking(
        val file: Long,
        val size: Long,
        val target: FileWriter,
        val link: Link,
        val onProgress: (Long) -> Unit,
    ) {
        val end = Promise<Unit>()

        /** Everything asked of [target], in order. */
        val work = InOrder()
        var arrived = 0L
        var written = 0L
        var finishing = false
    }

    /** The file waiting for an answer. */
    private var offer: FileOffered? = null
    private var taking: Taking? = null

    /** An offer declined while there was no link to say it on. */
    private var declined: Long? = null

    val isMoving get() = taking != null

    fun offered(offer: FileOffered) {
        if (this.offer != null || taking != null || offer.size < 0) throw LinkRefused("unexpected file")
        this.offer = offer
        tell(offer)
    }

    /** [open]: the offer that still waits for an answer at the computer, on the session's new [link]. */
    fun resumed(open: FileOffered?, link: Link) {
        val declined = declined
        this.declined = null
        if (open != null && open.file == declined) return ended(link, open.file, "declined")
        val known = offer
        if (known != null && known.file != open?.file) {
            offer = null
            tell(FileOfferEnded(known.file, fileBroken))
        }
        if (open != null && offer == null) offered(open)
    }

    /** See [ir.dental.mobile.bridge.BridgeClient.takeFile]. [link] is null when it did not come back. */
    suspend fun take(file: Long, target: FileWriter, link: Link?, onProgress: (Long) -> Unit) {
        val offer = offer
        if (offer == null || offer.file != file || link == null) {
            // It ended while the colleague chose the place. Without a link it is asked again on the next one.
            if (offer?.file == file) this.offer = null
            discard(target)
            throw fileBroken
        }
        this.offer = null
        val taking = Taking(file, offer.size, target, link, onProgress).also { this.taking = it }
        link.send(Json("type" to "takeFile", "file" to file))
        if (offer.size == 0L) write(taking, null)
        taking.end.await()
    }

    fun decline(file: Long, link: Link?) {
        if (offer?.file != file) return
        offer = null
        if (link == null) declined = file else ended(link, file, "declined")
    }

    fun stop() {
        val taking = taking ?: return
        if (fail(taking, BridgeFailure.stopped)) ended(taking.link, taking.file, "cancelled")
    }

    /** The next bytes of [file]; those of one that is over are still on their way when it ends. */
    fun piece(file: Long, bytes: ByteArray) {
        val taking = taking
        if (taking == null || taking.file != file) return
        taking.arrived += bytes.size
        if (taking.arrived > taking.size) refuse(taking) else write(taking, bytes)
    }

    fun withdrawn(file: Long, reason: BridgeFailure) {
        val taking = taking
        if (offer?.file == file) {
            offer = null
            tell(FileOfferEnded(file, reason))
        } else if (taking != null && taking.file == file) {
            fail(taking, reason)
        }
    }

    fun linkDropped() {
        taking?.let { fail(it, fileBroken) }
    }

    /** The session is over: nothing is told any more. */
    fun end() {
        offer = null
        linkDropped()
    }

    /** Writes [bytes] (null: an empty file) after what came before, and finishes the file with its last ones. */
    private fun write(taking: Taking, bytes: ByteArray?) {
        taking.work.run {
            if (this.taking !== taking) return@run
            try {
                if (bytes != null) {
                    taking.target.write(bytes)
                    if (this.taking !== taking) return@run
                    taking.written += bytes.size
                    taking.link.send(Json("type" to "fileReceived", "file" to taking.file, "bytes" to taking.written))
                    taking.onProgress(taking.written)
                }
                if (taking.written < taking.size) return@run
                taking.finishing = true
                taking.target.finish()
                this.taking = null
                ended(taking.link, taking.file, "saved")
                taking.end.complete(Unit)
            } catch (_: Exception) {
                taking.finishing = false
                if (this.taking === taking) refuse(taking)
            }
        }
    }

    private fun refuse(taking: Taking) {
        if (fail(taking, BridgeFailure("mobile.files.failed"))) ended(taking.link, taking.file, "failed")
    }

    /** Ends [taking] and deletes what it wrote; false when all of it is written already and only has to be closed. */
    private fun fail(taking: Taking, why: BridgeFailure): Boolean {
        if (taking.finishing) return false
        this.taking = null
        // Not while a piece is written.
        taking.work.run {
            discard(taking.target)
            taking.end.fail(why)
        }
        return true
    }

    private fun ended(link: Link, file: Long, end: String) = link.send(Json("type" to "fileEnded", "file" to file, "end" to end))

    companion object {
        suspend fun discard(target: FileWriter) {
            try {
                target.discard()
            } catch (_: Exception) {
                // Nothing more can be done about it.
            }
        }
    }
}
