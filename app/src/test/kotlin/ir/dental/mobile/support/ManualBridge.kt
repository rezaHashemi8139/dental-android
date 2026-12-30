package ir.dental.mobile.support

import ir.dental.mobile.async.Events
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.delay
import ir.dental.mobile.bridge.*
import ir.dental.mobile.platform.*

/** Lets everything that is due happen. */
suspend fun settle() = repeat(20) { delay(0) }

fun <T> done(value: T) = Promise<T>().also { it.complete(value) }

fun <T> failed(error: Throwable) = Promise<T>().also { it.fail(error) }

class FakeCamera : CameraAccess {
    var granted = true
    var asked = 0

    override suspend fun ensure(): Boolean {
        asked++
        return granted
    }

    override fun openPhoneSettings() {}
}

class FakePicked(override val name: String, override val size: Long) : PickedFile {
    private val content = MemoryFile(ByteArray(size.toInt()))
    var closed = false

    override suspend fun read(length: Int) = content.read(length)

    override fun close() {
        closed = true
    }
}

/** Android's screens for files, answered by the test. */
class FakeFiles : Files {
    /** What the colleague picks next; null: nothing. */
    var picked: FakePicked? = null

    /** Where they save; null: they went back. */
    var target: MemoryTarget? = null

    /** Set to answer later. */
    var choosing: Promise<Unit>? = null
    val names = ArrayList<String>()
    var awake = false
    var resets = 0

    override suspend fun pick() = picked

    override suspend fun create(name: String): FileWriter? {
        names += name
        choosing?.await()
        return target
    }

    override fun keepAwake(on: Boolean) {
        awake = on
    }

    override fun reset() {
        resets++
    }
}

class FakeMedia : Media {
    override val events = Events<MediaEvent>()
    val calls = ArrayList<String>()
    var access = Access.GRANTED
    var recorded: ByteArray? = ByteArray(44 + 32_000)
    var photos: PickedPhotos? = null

    /** Null: nothing was picked. */
    var sound: () -> ByteArray? = { null }

    override suspend fun pickPhotos(max: Int): PickedPhotos? {
        calls += "pickPhotos $max"
        return photos
    }

    override suspend fun photoFromFrame(nv21: ByteArray, width: Int, height: Int, degrees: Int): ByteArray? = null

    override suspend fun pickAudio(): ByteArray? {
        calls += "pickAudio"
        return sound()
    }

    override fun stopReading() {
        calls += "stopReading"
    }

    override suspend fun startRecording(): Access {
        calls += "record"
        return access
    }

    override fun stopRecording(): ByteArray? {
        calls += "stopRecording"
        return recorded
    }

    override fun play(sound: ByteArray) {
        calls += "play"
    }

    override fun stopPlaying() {
        calls += "stopPlaying"
    }

    override fun reset() {
        calls += "reset"
    }
}

/** A bridge whose answers the test gives by hand. */
class ManualBridge : BridgeClient {
    override val discovery = Events<Discovery>()
    override val qrClosed = Events<QrCloseReason?>()

    /** The events of the latest [newSession]. */
    lateinit var sessionEvents: Events<SessionEvent>
    val calls = ArrayList<String>()
    var loginAnswer = Promise<ConnectOutcome>()
    var qrAnswer = Promise<QrRequestOutcome>()
    var scanAnswer = Promise<QrSubmitOutcome>()
    var turnAnswer = Promise<Unit>()
    var pageAnswer = Promise<ConversationPage>()
    var partAnswer = Promise<HistoryPart>()
    var deleteAnswer = Promise<Unit>()
    var speechAnswer = Promise<Unit>()

    /** Null: nothing to suggest, and [calls] does not name the question. */
    var suggestAnswer: Promise<Unit>? = null
    lateinit var suggest: (List<Suggestion>) -> Unit

    fun newSession(conversation: ConversationView? = null): Session {
        sessionEvents = Events()
        return Session(sessionEvents, fullName = "Colleague", hostname = "PC-1", conversation = conversation)
    }

    override fun setVisible(visible: Boolean) {
        calls += "visible $visible"
    }

    override fun searchAgain() {
        calls += "search"
    }

    override suspend fun login(username: String, password: String): ConnectOutcome {
        calls += "login $username"
        return loginAnswer.await()
    }

    override suspend fun requestQr(computerId: String): QrRequestOutcome {
        calls += "requestQr $computerId"
        return qrAnswer.await()
    }

    override suspend fun submitQr(scannedText: String): QrSubmitOutcome {
        calls += "submitQr"
        return scanAnswer.await()
    }

    override fun closeQr() {
        calls += "closeQr"
    }

    private suspend fun turn(call: String) {
        calls += call
        turnAnswer.await()
    }

    override suspend fun sendTurn(text: String, photos: List<ByteArray>, onProgress: (Double) -> Unit) =
        turn("send $text" + if (photos.isEmpty()) "" else " +${photos.size}")

    override suspend fun pay(token: String, method: String, advance: Boolean) = turn("pay $token $method $advance")

    override suspend fun transcribe(kind: AttachmentKind, sound: ByteArray, onProgress: (Double) -> Unit): String {
        turn("transcribe ${kind.wire} ${sound.size}")
        return "spoken"
    }

    override suspend fun installSpeechModel() {
        calls += "installSpeech"
        speechAnswer.await()
    }

    override suspend fun discardTranscript() {
        calls += "discard"
    }

    override suspend fun stopTurn() {
        calls += "stop"
    }

    override suspend fun decide(token: String, confirm: Boolean) = turn("decide $token $confirm")

    override suspend fun undo(token: String) = turn("undo $token")

    override suspend fun recheck(token: String) = turn("recheck $token")

    override suspend fun retryTurn() = turn("retry")

    override suspend fun newConversation() = turn("new")

    override suspend fun openConversation(id: String) = turn("open $id")

    override suspend fun conversations(after: ListedConversation?): ConversationPage {
        calls += "list ${after?.id}"
        return pageAnswer.await()
    }

    override suspend fun suggestions(onRead: (List<Suggestion>) -> Unit) {
        val answer = suggestAnswer ?: return
        calls += "suggest"
        suggest = onRead
        answer.await()
    }

    override suspend fun messagesBefore(id: String, before: Int): HistoryPart {
        calls += "messages $id $before"
        return partAnswer.await()
    }

    override suspend fun deleteConversation(id: String) {
        calls += "delete $id"
        deleteAnswer.await()
    }

    /** What the bridge was given for the file on its way, one per direction. */
    lateinit var fileAccepted: () -> Unit
    lateinit var fileProgress: (Long) -> Unit
    var sendAnswer = Promise<Unit>()
    var takeAnswer = Promise<Unit>()

    override suspend fun sendFile(name: String, size: Long, content: FileReader, onAccepted: () -> Unit, onProgress: (Long) -> Unit) {
        calls += "sendFile $name $size"
        fileAccepted = onAccepted
        fileProgress = onProgress
        sendAnswer.await()
    }

    override fun stopSending() {
        calls += "stopSending"
    }

    override suspend fun takeFile(file: Long, target: FileWriter, onProgress: (Long) -> Unit) {
        calls += "takeFile $file"
        fileProgress = onProgress
        takeAnswer.await()
    }

    override fun declineFile(file: Long) {
        calls += "declineFile $file"
    }

    override fun stopTaking() {
        calls += "stopTaking"
    }

    override fun forgetConversation() {
        calls += "forget"
    }

    override fun disconnect(session: Session) {
        calls += "disconnect"
    }
}
