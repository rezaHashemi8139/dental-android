// Connecting with the code on the computer's screen (FR-10..FR-13, MC-3, MC-8). Only a phone that logged in there with the
// password before gets one: it shows the key it was given then (KnownComputers.kt). The code belongs to the link that asked for
// it: closing the link closes the code on the computer, which also may close it at any time. The scanned text is kept
// nowhere and never printed.
package ir.dental.mobile.link

import ir.dental.mobile.async.launch
import ir.dental.mobile.bridge.QrCloseReason

/** The computer answers at once; reading the conversation may take it a moment. */
private const val ANSWER_TIME = 15_000L

/** Why no code shows on the computer. */
enum class NoCode {
    /** Gone, locked, with another certificate key, or its colleague may not use the phone. */
    UNAVAILABLE,

    /** It does not know this phone: the colleague logs in with the password first. */
    UNKNOWN_PHONE,

    /** It shows a code already, was asked too often, or «انصراف» was pressed there just now. */
    BUSY,
    FAILED,
}

class NoCodeShown(val why: NoCode) : Exception(why.name)

/** What came of a scanned text. */
sealed class Scanned

class ScannedConnected(val loggedIn: LoggedIn) : Scanned()

/** Not the code of the asked computer: nothing was sent, and its code still shows. */
object ScannedForeign : Scanned()

/** The code is closed. [reason] is null for a fault or a broken link. */
class ScannedClosed(val reason: QrCloseReason?) : Scanned()

/** The app's one code, from the request until it is used or closed. */
class QrScanner(
    private val computers: Computers,
    /** The computer closed the code, or its link broke (null), before anything was scanned or this phone closed it. */
    private val onClosed: (QrCloseReason?) -> Unit,
) {
    private class Shown(val computer: OpenComputer) {
        /** The scanned code is with the computer. */
        var submitted = false
    }

    private var shown: Shown? = null

    /** Counts the requests and closings, so that a request that was closed meanwhile shows nothing. */
    private var turn = 0

    val isShown get() = shown != null

    /**
     * Asks the computer with the certificate key [id] stands for to show a code, on a new link; an earlier code closes first.
     * Throws [NoCodeShown].
     */
    suspend fun request(addresses: List<Address>, id: String) {
        close()
        val turn = turn
        fun checkTurn() {
            if (turn != this.turn) throw NoCodeShown(NoCode.FAILED)
        }
        val reached = computers.reach(addresses, id) as? ReachedOpen ?: throw NoCodeShown(NoCode.UNAVAILABLE)
        val computer = reached.computer
        var shows = false
        try {
            if (!computer.mobileAllowed) throw NoCodeShown(NoCode.UNAVAILABLE)
            val key = computers.known.keyFor(computer.certificate)
            val phone = computers.known.phone()
            checkTurn()
            if (key == null) throw NoCodeShown(NoCode.UNKNOWN_PHONE)
            computer.link.send(Json("type" to "qrRequest", "key" to key, "phone" to phone))
            val answer = try {
                computer.link.receive(ANSWER_TIME)
            } catch (_: LinkError) {
                throw NoCodeShown(NoCode.UNAVAILABLE)
            }
            if (answer["type"] != "qrShown") {
                val why = noCode(refusedKey(answer))
                if (why == NoCode.UNKNOWN_PHONE) computers.known.forget(computer.certificate, key)
                throw NoCodeShown(why)
            }
            checkTurn()
            shows = true
        } finally {
            if (!shows) computer.link.destroy()
        }
        val now = Shown(computer).also { shown = it }
        launch { watch(now) }
    }

    private fun noCode(key: String?): NoCode = when (key) {
        "mobile.errors.qrBusy" -> NoCode.BUSY
        "mobile.errors.phoneUnknown" -> NoCode.UNKNOWN_PHONE
        "mobile.errors.notOpen",
        "mobile.errors.roleNotAllowed",
        // It locked, or «انصراف» came, before the code was on its screen.
        "mobile.errors.qrInvalid",
        "mobile.errors.qrCancelled",
        -> NoCode.UNAVAILABLE
        else -> NoCode.FAILED
    }

    /** The computer is silent while the code shows. */
    private suspend fun watch(shown: Shown) {
        val link = shown.computer.link
        link.arrival()
        if (this.shown !== shown || shown.submitted) return
        this.shown = null
        val reason = try {
            why(link.receive(ANSWER_TIME))
        } catch (_: LinkError) {
            // It broke.
            null
        }
        link.destroy()
        onClosed(reason)
    }

    /**
     * A scanned text. Only its secret is sent, once, and only after its fingerprint proved to be the one of the computer that
     * shows the code.
     */
    suspend fun submit(scanned: String): Scanned {
        val expired = ScannedClosed(QrCloseReason.EXPIRED)
        val shown = shown
        if (shown == null || shown.submitted) return expired
        val link = shown.computer.link
        val secret = secretOf(scanned, shown.computer.certificate.publicKey) ?: return ScannedForeign
        shown.submitted = true
        var connects = false
        try {
            // Closed there a moment ago: its reason is read below, and nothing is sent any more.
            if (!hasArrived(link)) link.send(Json("type" to "qrSubmit", "code" to secret))
            val answer = link.receive(ANSWER_TIME)
            if (answer["type"] != "connected") return ScannedClosed(why(answer))
            connects = true
            // The colleague left the scanner meanwhile.
            if (this.shown !== shown) {
                launch { link.closeAfter(Json("id" to 0L, "type" to "disconnect")) }
                return expired
            }
            return ScannedConnected(LoggedIn(shown.computer, answer))
        } catch (_: LinkError) {
            return ScannedClosed(null)
        } finally {
            if (this.shown === shown) this.shown = null
            if (!connects) link.destroy()
        }
    }

    private suspend fun hasArrived(link: Link) = try {
        link.wait(0)
    } catch (_: LinkBroken) {
        true
    }

    /** The colleague left the scanner: the code closes on the computer. */
    fun close() {
        turn++
        val shown = shown
        this.shown = null
        if (shown != null && !shown.submitted) shown.computer.link.destroy()
    }

    private fun why(lastWord: Json): QrCloseReason? = when (refusedKey(lastWord)) {
        "mobile.errors.qrInvalid" -> QrCloseReason.EXPIRED
        "mobile.errors.qrCancelled" -> QrCloseReason.CANCELLED_ON_COMPUTER
        else -> null
    }
}

/**
 * The secret in a scanned text, if that is exactly a code of the computer with [publicKey]: `DQR1.<secret>.<fingerprint>`, 16
 * bytes each, in lower-case hex.
 */
fun secretOf(scanned: String, publicKey: ByteArray): String? {
    val parts = scanned.split('.')
    return if (parts.size == 3 && parts[0] == "DQR1" && isHex(parts[1], 32) && parts[2] == keyFingerprint(publicKey)) parts[1] else null
}
