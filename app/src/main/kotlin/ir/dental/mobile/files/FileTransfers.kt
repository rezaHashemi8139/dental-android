package ir.dental.mobile.files

import ir.dental.mobile.async.Notifier
import ir.dental.mobile.async.quietly
import ir.dental.mobile.bridge.BridgeClient
import ir.dental.mobile.bridge.BridgeFailure
import ir.dental.mobile.bridge.FileOfferEnded
import ir.dental.mobile.bridge.FileOffered
import ir.dental.mobile.bridge.FileWriter
import ir.dental.mobile.platform.Files
import ir.dental.mobile.platform.PickedFile

/** [WAITING]: the colleague chooses the place on the computer. */
enum class TransferStep { WAITING, MOVING, DONE, FAILED }

/** A file on its way, or how it ended, until the colleague closes it. */
class Transfer(val name: String, val size: Long, var step: TransferStep, var failure: BridgeFailure? = null) {
    var bytes = 0L

    val isOver get() = step == TransferStep.DONE || step == TransferStep.FAILED

    /** 0 to 1. */
    val share get() = if (size == 0L) 1.0 else bytes.toDouble() / size
}

/**
 * Files between the phone and the computer, one in each direction. They go straight from and to the place the colleague chose in
 * Android's own screens; the app keeps nothing of them, and they never reach the assistant.
 */
class FileTransfers(private val bridge: BridgeClient, private val files: Files) : Notifier() {
    var outgoing: Transfer? = null
        private set
    var incoming: Transfer? = null
        private set

    /** The file the computer wants to send, until it is taken or declined. */
    var offer: FileOffered? = null
        private set

    /** Android asks where to save it. */
    var choosingPlace = false
        private set
    private var picking = false

    /** Counts up when the session ends: whatever is still awaited belongs to the one before. */
    private var round = 0

    val isSending get() = picking || isMoving(outgoing)

    /** Nothing is on its way or asked. */
    val isIdle get() = !isSending && !isMoving(incoming) && offer == null

    private fun isMoving(transfer: Transfer?) = transfer != null && !transfer.isOver

    private fun failed(name: String, size: Long, why: String) =
        Transfer(name, size, TransferStep.FAILED, BridgeFailure("mobile.files.$why"))

    /** «ارسال فایل به کامپیوتر». */
    suspend fun send() {
        if (isSending) return
        val round = round
        picking = true
        outgoing = null
        changed()
        var picked: PickedFile? = null
        var failed = false
        try {
            picked = files.pick()
        } catch (_: Exception) {
            failed = true
        }
        if (round != this.round) {
            picked?.close()
            return
        }
        picking = false
        if (picked == null) {
            if (failed) outgoing = failed("", 0, "unreadable")
            changed()
            return
        }
        val name = fileName(picked.name)
        if (isProgram(name)) {
            outgoing = failed(name, picked.size, "program")
            changed()
            picked.close()
            return
        }
        val transfer = Transfer(name, picked.size, TransferStep.WAITING)
        outgoing = transfer
        run(transfer) {
            try {
                bridge.sendFile(
                    name,
                    picked.size,
                    picked,
                    onAccepted = {
                        transfer.step = TransferStep.MOVING
                        changed()
                    },
                    onProgress = { progress(transfer, it) },
                )
            } finally {
                picked.close()
            }
        }
    }

    fun offered(value: FileOffered) {
        if (isProgram(value.name)) {
            quietly { bridge.declineFile(value.file) }
            incoming = failed(fileName(value.name), value.size, "program")
        } else {
            offer = value
            incoming = null
        }
        changed()
    }

    fun offerEnded(event: FileOfferEnded) {
        val ended = offer ?: return
        if (ended.file != event.file) return
        offer = null
        choosingPlace = false
        incoming = Transfer(fileName(ended.name), ended.size, TransferStep.FAILED, event.reason)
        changed()
    }

    /** «ذخیره در…»: nothing is taken before the colleague chose the place; without one the question stays. */
    suspend fun save() {
        val wanted = offer ?: return
        if (choosingPlace) return
        val name = fileName(wanted.name)
        choosingPlace = true
        changed()
        var place: FileWriter? = null
        var failed = false
        try {
            place = files.create(name)
        } catch (_: Exception) {
            failed = true
        }
        if (offer !== wanted) {
            // It ended meanwhile; the new, empty file goes.
            quietly { place?.discard() }
            return
        }
        choosingPlace = false
        if (place == null) {
            if (failed) {
                offer = null
                incoming = failed(name, wanted.size, "failed")
                quietly { bridge.declineFile(wanted.file) }
            }
            changed()
            return
        }
        offer = null
        val transfer = Transfer(name, wanted.size, TransferStep.MOVING)
        incoming = transfer
        run(transfer) { bridge.takeFile(wanted.file, place) { progress(transfer, it) } }
    }

    /** «نمی‌خواهم». */
    fun decline() {
        val unwanted = offer ?: return
        if (choosingPlace) return
        offer = null
        changed()
        quietly { bridge.declineFile(unwanted.file) }
    }

    /** «لغو» while it goes on, «بستن» after that. */
    fun dismiss(transfer: Transfer) {
        val sending = transfer === outgoing
        if (!transfer.isOver) return quietly { if (sending) bridge.stopSending() else bridge.stopTaking() }
        if (sending) outgoing = null
        if (transfer === incoming) incoming = null
        changed()
    }

    /** The session is over: nothing goes on, and nothing of it stays. */
    fun clear() {
        val wasOpen = isSending || choosingPlace || isMoving(incoming)
        round++
        offer = null
        outgoing = null
        incoming = null
        picking = false
        choosingPlace = false
        // An unfinished file is deleted, whatever the bridge still does.
        if (wasOpen) quietly { files.reset() }
        changed()
    }

    private suspend fun run(transfer: Transfer, work: suspend () -> Unit) {
        changed()
        keepAwake()
        var failed: BridgeFailure? = null
        try {
            work()
        } catch (error: Exception) {
            failed = error as? BridgeFailure ?: BridgeFailure.unexpected
        }
        // Nobody looks at it any more after [clear].
        if (transfer !== outgoing && transfer !== incoming) return
        if (failed?.key == BridgeFailure.stopped.key) {
            if (transfer === outgoing) outgoing = null
            if (transfer === incoming) incoming = null
        } else {
            transfer.failure = failed
            transfer.step = if (failed == null) TransferStep.DONE else TransferStep.FAILED
        }
        keepAwake()
        changed()
    }

    private fun keepAwake() = quietly { files.keepAwake(isMoving(outgoing) || isMoving(incoming)) }

    private fun progress(transfer: Transfer, bytes: Long) {
        transfer.bytes = bytes
        changed()
    }
}
