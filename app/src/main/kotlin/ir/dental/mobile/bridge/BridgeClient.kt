package ir.dental.mobile.bridge

import ir.dental.mobile.async.Events

/**
 * The phone's only door to the clinic computers; [LanBridge] is the real one. Everything that protects the colleague
 * (certificate checks, the signed username match, QR fingerprints, attempt limits, the resume secret) happens behind this
 * interface, never in the screens. See docs/bridge-interface.md.
 *
 * Every call that fails throws [BridgeFailure], with a locale key and never free text; no other error leaves this interface
 * (MC-4). All of it belongs to the main thread.
 */
interface BridgeClient {
    /**
     * Finding computers (FR-2): the current state at once, then every change. The search runs while the app is on screen; the
     * screens call [searchAgain] for «دوباره جست‌وجو».
     */
    val discovery: Events<Discovery>

    fun searchAgain()

    /**
     * The app went to the background or came back (MC-2). While it is hidden the bridge searches for nothing, and after 2
     * minutes it closes the link, not the session. Back on screen it searches again, and brings a dropped link back by itself
     * for as long as that takes (FR-19).
     */
    fun setVisible(visible: Boolean)

    /**
     * Method a (FR-4..FR-9): the password goes only to the computer whose signed username matches. That computer knows this
     * phone from then on ([Computer.known]).
     */
    suspend fun login(username: String, password: String): ConnectOutcome

    /**
     * Method b (FR-11): asks the computer to show its code, which it does only for a phone it knows. Call after the camera
     * permission is granted. The bridge makes a new handshake with it, and answers [QrRequestOutcome.UNAVAILABLE] without
     * asking for a code when its certificate key is not the one [computerId] stands for (MC-3).
     */
    suspend fun requestQr(computerId: String): QrRequestOutcome

    /** A scanned code for the computer of the last [requestQr] (FR-12, FR-13). */
    suspend fun submitQr(scannedText: String): QrSubmitOutcome

    /** The colleague left the scanner: the code closes on the computer (FR-13). */
    fun closeQr()

    /**
     * The code of the last [requestQr] closed on the computer while the scanner was open (FR-13); null: a fault. Nothing comes
     * for a code that [closeQr] or a scan already closed.
     */
    val qrClosed: Events<QrCloseReason?>

    /**
     * Sends a message with [photos] (FR-24, FR-37). [onProgress]: how much of the photos arrived, 0 to 1. Like [decide],
     * [undo], [recheck] and [retryTurn], it returns when the turn waits for a card or ends (its events come before that), and
     * throws [BridgeFailure] when the computer refuses it.
     */
    suspend fun sendTurn(text: String, photos: List<ByteArray> = emptyList(), onProgress: (Double) -> Unit = {})

    /**
     * The text of [sound], a WAV file of PhoneMedia (FR-27, FR-36). Nothing is asked of the assistant with it. Fails with
     * [BridgeFailure.stopped] after [stopTurn].
     */
    suspend fun transcribe(kind: AttachmentKind, sound: ByteArray, onProgress: (Double) -> Unit): String

    /**
     * Has the computer download the speech model it offers ([SpeechModel.offer]), which it does itself: it goes on when the link
     * drops. Returns when the model is there and recordings are taken; how far it is comes as [MediaAccessChanged].
     */
    suspend fun installSpeechModel()

    /** The text of the last [transcribe] is not wanted. */
    suspend fun discardTranscript()

    /** «توقف» (FR-29a), also while photos or sound go over (FR-37). */
    suspend fun stopTurn()

    /** A card button: [confirm] true for its action (or a chooser row), false for «انصراف» (FR-28). */
    suspend fun decide(token: String, confirm: Boolean)

    /**
     * «ثبت دریافتی» on a payment card: all the phone adds is the [method] and the tick [advance] (FR-117). Like every tap it is
     * sent once and never again by itself (FR-121).
     */
    suspend fun pay(token: String, method: String, advance: Boolean)

    /** «برگرداندن», one tap (FR-29). */
    suspend fun undo(token: String)

    /** «بررسی دوباره» on a card whose other computers were not checked. */
    suspend fun recheck(token: String)

    /** «تلاش دوباره» after a [NoticeEvent] that allows it. */
    suspend fun retryTurn()

    /** «گفت‌وگوی جدید». Its [ConversationOpened] comes before this returns, as for [openConversation]. */
    suspend fun newConversation()

    /**
     * The colleague's own conversations on the computer (FR-32), newest activity first, those after [after]; from the first one
     * without it. Reading fails when the link drops, and is not tried again.
     */
    suspend fun conversations(after: ListedConversation? = null): ConversationPage

    /**
     * What the colleague may want to ask in an empty conversation, the best first. [onRead] gets what the computer finds itself
     * at once, and may get the assistant's sentences some seconds later, in place of those. Returns after the last ones; nothing
     * comes when the computer is too old to suggest.
     */
    suspend fun suggestions(onRead: (List<Suggestion>) -> Unit)

    /** Shows the conversation [id] on the phone in place of the one it has (FR-33). */
    suspend fun openConversation(id: String)

    /** The messages of conversation [id] before number [before] ([HistoryPart.from]). */
    suspend fun messagesBefore(id: String, before: Int): HistoryPart

    /**
     * Deletes a conversation on the computer (FR-34). When the link drops meanwhile, this fails although it may have happened;
     * the bridge never repeats it. Deleting the open one opens an empty new one.
     */
    suspend fun deleteConversation(id: String)

    /**
     * Sends a file to the computer, where the colleague is asked first where to save it: [onAccepted] says that they were.
     * [onProgress]: how many bytes are saved there. Returns when all of it is. Fails with [BridgeFailure.stopped] after
     * [stopSending]; one file at a time. While the link is down it waits a moment for it. Whoever calls it closes [content].
     */
    suspend fun sendFile(name: String, size: Long, content: FileReader, onAccepted: () -> Unit, onProgress: (Long) -> Unit)

    /** The colleague stopped [sendFile]. */
    fun stopSending()

    /**
     * Takes the file of a [FileOffered] into [target], where the colleague wants it. Returns when all of it is there; when it
     * fails, [target] was discarded. [BridgeFailure.stopped] after [stopTaking]. Waits for the link as [sendFile].
     */
    suspend fun takeFile(file: Long, target: FileWriter, onProgress: (Long) -> Unit)

    /** The colleague does not want the offered file. */
    fun declineFile(file: Long)

    /** The colleague stopped [takeFile]. */
    fun stopTaking()

    /**
     * The screens dropped the conversation (FR-19): the bridge hands over nothing more of it until it has read it from the
     * computer again, as a [ConversationOpened].
     */
    fun forgetConversation()

    /**
     * «قطع اتصال» (FR-18). The computer session is not affected. Ends [session] only: nothing happens when it is already over or
     * another one took its place.
     */
    fun disconnect(session: Session)
}

/** A file of this phone, read from its start to its end. */
interface FileReader {
    /** The next [length] bytes; fewer only at the end of the file. */
    suspend fun read(length: Int): ByteArray
}

/** A new file at the place the colleague chose. */
interface FileWriter {
    suspend fun write(bytes: ByteArray)

    /** All of it is written: it must be there when this returns. */
    suspend fun finish()

    /** Deletes what is written. */
    suspend fun discard()
}

/** A verified computer with a colleague logged in and unlocked, from its signed certificate (FR-2, FR-10). */
class Computer(
    /**
     * A handle the bridge makes up for one verified certificate key (MC-3): the same computer with another key gets another id.
     * The screens only hand it back.
     */
    val id: String,
    val fullName: String,
    /** The Windows hostname, shown in Latin as Windows shows it. */
    val hostname: String,
    /** The colleague logged in there from this phone with the password before: it may be asked for a QR code. */
    val known: Boolean,
)

enum class DiscoveryStatus {
    SEARCHING,

    /** No presence record and no verified computer. */
    NO_COMPUTER,

    /** Presence records, but no verified computer with an account open. */
    NO_ACCOUNT,

    /**
     * No computer can be used, and at least one answered with another bridge version (FR-7 b, AC-59): [Discovery.otherVersion]
     * says which side is older. Neither the password nor QR works.
     */
    OTHER_VERSION,
    FOUND,
}

/** Which side has the older bridge version, when computers answered with another one than the phone's. */
enum class OtherVersion {
    COMPUTER_OLDER,
    PHONE_OLDER,

    /** The phone cannot tell, or it found both older and newer computers: update both. */
    UNCLEAR,
}

class Discovery(
    val status: DiscoveryStatus,
    /** Computers where a colleague with `mobile.use` is logged in (the QR list), in the order they appeared. */
    val computers: List<Computer> = emptyList(),
    /** Set exactly when [status] is [DiscoveryStatus.OTHER_VERSION]. */
    val otherVersion: OtherVersion? = null,
)

/** [wire]: its name in the protocol. */
enum class AttachmentKind(val wire: String) {
    PHOTO("photo"),

    /** Spoken just now on this phone. */
    RECORDING("recording"),

    /** A picked file: whatever it asks for needs a card (FR-36). */
    AUDIO_FILE("audioFile"),
}

/** What the computer's assistant takes besides text now. */
class MediaAccess(
    /** How many photos a message may have; 0: none (FR-25). */
    val photos: Int = 0,
    /** Recordings and audio files. */
    val voice: Boolean = false,
    /** Null: a computer from before it could download one for a phone; it is not asked to, as it would close the link. */
    val speech: SpeechModel? = null,
)

/** What turns Persian speech into text on the computer. It is not part of the computer's app and is downloaded once. */
class SpeechModel(
    val installed: Boolean,
    /** The first version, or a newer one than the computer has; null: nothing to download. */
    val offer: SpeechOffer? = null,
    /** How much of the offer is there while the computer downloads it, in percent. */
    val downloading: Int? = null,
)

/** [size] in bytes. */
class SpeechOffer(val version: String, val size: Long)

/** The connected session (FR-6, FR-22). */
class Session(
    /**
     * Everything that happens to this session, and to no other (MC-1): assistant events, link changes, the computer going
     * offline, the end. One listener; events before it listens wait for it. The last one is [SessionEnded].
     */
    val events: Events<SessionEvent>,
    val fullName: String,
    val hostname: String,
    val media: MediaAccess = MediaAccess(),
    /**
     * The colleague's latest phone conversation on that computer, if it still takes messages; null for an empty new one, which
     * the first message starts.
     */
    val conversation: ConversationView? = null,
    val computerOffline: Boolean = false,
    /** The computer is in demo mode: its clinic is invented. */
    val isDemo: Boolean = false,
)

sealed class ConnectOutcome

class Connected(val session: Session) : ConnectOutcome()

enum class RefusalReason {
    NO_COMPUTER,
    NO_ACCOUNT,

    /**
     * The account is not open on any verified computer; the password never left the phone (FR-4). With [Refused.otherVersion]
     * when a computer was left out because of its version.
     */
    NOT_OPEN,
    WRONG_PASSWORD,

    /** Too many wrong passwords (FR-9); [Refused.lockMinutes] says for how long. */
    LOCKED,

    /** Correct password, but the role lacks `mobile.use` (FR-30). */
    ROLE_NOT_ALLOWED,

    /**
     * The certificate has no signed username (FR-7 a, AC-63), so the password was not sent. The only reason whose message offers
     * QR.
     */
    NO_SIGNED_USERNAME,

    /** No computer can be used because of its bridge version (FR-7 b), with [Refused.otherVersion]. */
    OTHER_VERSION,

    /** Anything else, such as a link that broke during the login. */
    FAILED,
}

class Refused(
    val reason: RefusalReason,
    val lockMinutes: Int = 0,
    /** Which side to update; only with [RefusalReason.OTHER_VERSION] and [RefusalReason.NOT_OPEN]. */
    val otherVersion: OtherVersion? = null,
) : ConnectOutcome()

enum class QrRequestOutcome {
    /** The computer shows its code; open the scanner. */
    SHOWN,

    /**
     * The computer no longer qualifies; the discovery list was refreshed without it (FR-10). Also when its colleague's role lost
     * `mobile.use`, or its app is of another version: such a computer is never listed.
     */
    UNAVAILABLE,

    /** The computer does not know this phone, or not any more: a login with the password comes first. */
    LOGIN_FIRST,

    /** Already showing a code, asked too often, or within 60 s after «انصراف» (FR-12). */
    BUSY,
}

sealed class QrSubmitOutcome

class QrConnected(val session: Session) : QrSubmitOutcome()

/** A code from another computer or a forged one: nothing was sent, stay in the scanner (FR-12). */
object QrWrongComputer : QrSubmitOutcome()

class QrRejected(val reason: QrCloseReason) : QrSubmitOutcome()

enum class QrCloseReason {
    /** Expired or burnt: «این کد دیگر معتبر نیست». */
    EXPIRED,

    /** «انصراف» on the computer. */
    CANCELLED_ON_COMPUTER,
}

enum class EndReason {
    /** Locked, logged out, another colleague logged in or session ended on the computer (FR-17). */
    COMPUTER_SESSION_ENDED,

    /** The computer does not know the session any more, and not why: its app was closed (AC-41). */
    LINK_LOST,

    /** Another phone connected to the same session (FR-16). */
    REPLACED,

    /** `mobile.use` was removed from the role (AC-54), while connected or while the link was down. */
    ROLE_REMOVED,

    /** «قطع اتصال گوشی» on the computer (FR-31). */
    BY_COMPUTER,
}

sealed class SessionEvent

class AssistantUpdate(val event: AssistantEvent) : SessionEvent()

/**
 * The conversation the phone shows from now on, in place of what is on screen: another one, the same after a return, or the one
 * that was busy on the computer. Null: an empty new one.
 */
class ConversationOpened(val conversation: ConversationView?) : SessionEvent()

/** The link dropped and the bridge is resuming (FR-19), or it is back. */
class LinkChanged(val reconnecting: Boolean) : SessionEvent()

/** The computer lost or regained the internet (AC-20); the connection stays. */
class ComputerOfflineChanged(val offline: Boolean) : SessionEvent()

/** The owner switched voice or photos on or off, or the internet is back; the connection stays. */
class MediaAccessChanged(val media: MediaAccess) : SessionEvent()

/**
 * The computer wants to send a file. Nothing of it comes before [BridgeClient.takeFile]; one at a time. [name] is as the
 * computer sent it: one to show or to save under goes through [ir.dental.mobile.files.fileName].
 */
class FileOffered(val file: Long, val name: String, val size: Long) : SessionEvent()

/** The offered file does not come any more, because of [reason]. Nothing comes for one that was taken or declined. */
class FileOfferEnded(val file: Long, val reason: BridgeFailure) : SessionEvent()

/** The connection is over; the screens wipe everything and return to the connect screen. */
class SessionEnded(val reason: EndReason) : SessionEvent()

/** A refused request: a locale key (desktop keys such as `assistant.errors.busy`) with its values. */
class BridgeFailure(val key: String, val values: Map<String, String> = emptyMap()) : Exception(key) {
    companion object {
        /** Anything without a message of its own. */
        val unexpected = BridgeFailure("mobile.errors.unexpected")

        /** The colleague stopped it: never shown. */
        val stopped = BridgeFailure("assistant.voice.errors.stopped")
    }
}
