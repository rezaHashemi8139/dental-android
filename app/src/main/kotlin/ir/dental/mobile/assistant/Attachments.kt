package ir.dental.mobile.assistant

import ir.dental.mobile.async.Draft
import ir.dental.mobile.async.Notifier
import ir.dental.mobile.async.launch
import ir.dental.mobile.async.quietly
import ir.dental.mobile.bridge.AttachmentKind
import ir.dental.mobile.bridge.BridgeClient
import ir.dental.mobile.bridge.BridgeFailure
import ir.dental.mobile.bridge.MediaAccess
import ir.dental.mobile.platform.*

/** Desktop FR-5: the longest message. */
const val MAX_MESSAGE = 2000

fun isTooLong(message: String) = message.codePointCount(0, message.length) > MAX_MESSAGE

/** What stands in the place of the message box while a sound is made, checked and turned into text. */
sealed class VoiceStep

/** [level]: 0 to 1. */
class Recording(val millis: Long, val level: Double) : VoiceStep()

/** The picker is open, or the picked file is being read. */
object PreparingSound : VoiceStep()

/** A recording or file to listen to, then to send or drop. [position]: where the playing is; null when it does not play. */
class SoundReady(val sound: ByteArray, val kind: AttachmentKind, val position: Long? = null) : VoiceStep() {
    /** The phone's one WAV form: 16 kHz, mono, 16 bit. */
    val millis get() = (sound.size - WAV_HEADER) * 1000L / WAV_BYTES_PER_SECOND

    private companion object {
        const val WAV_HEADER = 44
        const val WAV_BYTES_PER_SECOND = 32_000
    }
}

/** [sound] is on its way to the computer, or being turned into text there. [sent]: how much arrived, 0 to 1. */
class Transcribing(val sound: ByteArray, val sent: Double) : VoiceStep()

/** The text of the recording [sound] goes as a message by itself (the client, 2027-01-01). */
class SendingTranscript(val sound: ByteArray) : VoiceStep()

/** The text to check, [Attachments.transcript]: of an audio file, or of a recording whose text could not go by itself. */
object TranscriptReady : VoiceStep()

/** Photos and sound of the next message, in memory only and dropped with the connection (FR-25 to FR-27, FR-36). */
class Attachments(private val bridge: BridgeClient, private val media: Media) : Notifier() {
    /** What the computer takes now. */
    var access = MediaAccess()
        private set
    val photos = ArrayList<ByteArray>()
    var readingPhotos = false
        private set
    var voice: VoiceStep? = null
        private set

    /** What was said, for the colleague to correct. */
    val transcript = Draft()
    var failure: BridgeFailure? = null
        private set

    /** [failure] is a refused permission that only the phone's settings can give. */
    var offersSettings = false
        private set

    /** How much of the photos of the message on its way arrived, 0 to 1; null when none are. */
    var sentPhotos: Double? = null
        private set

    /** Count up when an answer still awaited is no longer wanted. */
    private var photoRound = 0
    private var voiceRound = 0

    /** Android's question is open. */
    private var askingForMicrophone = false

    val transcribing get() = voice is Transcribing

    val isEmpty get() = photos.isEmpty() && !readingPhotos && voice == null

    init {
        media.events.listen(::onMedia)
    }

    fun allow(value: MediaAccess) {
        val wasOn = access.voice
        access = value
        while (photos.size > value.photos) photos.removeAt(photos.lastIndex)
        // A text that is already there can still be sent.
        if (wasOn && !value.voice && voice !is TranscriptReady && voice !is SendingTranscript) drop() else changed()
    }

    /** [settings]: only the phone's settings help. */
    fun tell(value: BridgeFailure?, settings: Boolean = false) {
        failure = value
        offersSettings = settings
        changed()
    }

    fun closeMessage() = tell(null)

    // Photos.

    private val full get() = photos.size >= access.photos

    /** Says so when no other photo fits. */
    fun hasRoom(): Boolean {
        tell(if (full) tooMany() else null)
        return !full
    }

    private fun tooMany() = BridgeFailure("mobile.photos.max", mapOf("number" to "${access.photos}"))

    private fun unreadable(number: Int) = BridgeFailure("mobile.photos.unreadable", mapOf("number" to "$number"))

    suspend fun pickPhotos() {
        if (readingPhotos || !hasRoom()) return
        val round = photoRound
        readingPhotos = true
        changed()
        var picked: PickedPhotos? = null
        var failed: BridgeFailure? = null
        try {
            picked = media.pickPhotos(access.photos - photos.size)
        } catch (_: MediaFailure) {
            failed = unreadable(1)
        }
        if (round != photoRound) return
        readingPhotos = false
        if (picked != null) {
            photos += picked.photos.take(maxOf(0, access.photos - photos.size))
            if (picked.unreadable > 0) failed = unreadable(picked.unreadable) else if (picked.tooMany > 0) failed = tooMany()
        }
        tell(failed)
    }

    fun addPhoto(photo: ByteArray) {
        if (hasRoom()) photos += photo
        changed()
    }

    fun removePhoto(index: Int) {
        photos.removeAt(index)
        tell(null)
    }

    fun photosOnTheirWay(sent: Double?) {
        sentPhotos = sent
        changed()
    }

    /** The computer took the message with [number] photos: they leave the message box, and are returned for the conversation. */
    fun photosTaken(number: Int): List<ByteArray> {
        val taken = if (number > 0) photos.toList() else emptyList()
        if (number > 0) photos.clear()
        sentPhotos = null
        changed()
        return taken
    }

    // Sound.

    suspend fun record() {
        if (voice != null || askingForMicrophone) return
        tell(null)
        val round = voiceRound
        askingForMicrophone = true
        val answer = try {
            media.startRecording()
        } catch (_: MediaFailure) {
            if (round == voiceRound) tell(BridgeFailure("assistant.voice.errors.microphone"))
            return
        } finally {
            askingForMicrophone = false
        }
        if (round != voiceRound || voice != null) {
            if (answer == Access.GRANTED) quietly { media.stopRecording() }
            return
        }
        when (answer) {
            Access.GRANTED -> step(Recording(0, 0.0))
            Access.REFUSED -> tell(BridgeFailure("mobile.voice.askAgain"))
            Access.REFUSED_FOR_GOOD -> tell(BridgeFailure("mobile.voice.denied"), settings = true)
        }
    }

    fun finishRecording() {
        if (voice !is Recording) return
        voiceRound++
        val sound = try {
            media.stopRecording()
        } catch (_: MediaFailure) {
            null
        }
        if (sound == null) {
            voice = null
            tell(BridgeFailure("assistant.voice.errors.empty"))
        } else {
            step(SoundReady(sound, AttachmentKind.RECORDING))
        }
    }

    suspend fun pickSound() {
        if (voice != null) return
        val round = ++voiceRound
        voice = PreparingSound
        tell(null)
        var sound: ByteArray? = null
        var failed: BridgeFailure? = null
        try {
            sound = media.pickAudio()
        } catch (failure: MediaFailure) {
            failed = BridgeFailure(
                when (failure.reason) {
                    MediaFailure.Reason.TOO_LARGE -> "mobile.audio.tooLarge"
                    MediaFailure.Reason.TOO_LONG -> "mobile.audio.tooLong"
                    else -> "mobile.audio.unreadable"
                },
            )
        }
        if (round != voiceRound) return
        voice = sound?.let { SoundReady(it, AttachmentKind.AUDIO_FILE) }
        tell(failed)
    }

    fun togglePlaying() {
        val ready = voice as? SoundReady ?: return
        if (ready.position != null) {
            step(SoundReady(ready.sound, ready.kind))
            quietly { media.stopPlaying() }
            return
        }
        try {
            media.play(ready.sound)
            step(SoundReady(ready.sound, ready.kind, position = 0))
        } catch (_: MediaFailure) {
            step(SoundReady(ready.sound, ready.kind))
        }
    }

    /** The computer turns the sound into text. Nothing is asked yet: AppController.sendSound does that, or the colleague. */
    suspend fun transcribe() {
        val ready = voice as? SoundReady ?: return
        val round = ++voiceRound
        if (ready.position != null) quietly { media.stopPlaying() }
        voice = Transcribing(ready.sound, 0.0)
        tell(null)
        var text: String? = null
        var failed: BridgeFailure? = null
        try {
            text = bridge.transcribe(ready.kind, ready.sound) { if (round == voiceRound) step(Transcribing(ready.sound, it)) }
        } catch (failure: BridgeFailure) {
            failed = failure
        }
        if (round != voiceRound) return
        if (text != null) {
            transcript.text = text
            return step(TranscriptReady)
        }
        // It can be sent again: nothing of it was used.
        voice = SoundReady(ready.sound, ready.kind)
        tell(failed?.takeIf { it.key != BridgeFailure.stopped.key })
    }

    /** The text of [sound], a recording, is on its way as a message. */
    fun transcriptOnItsWay(sound: ByteArray) = step(SendingTranscript(sound))

    /** The message did not go: its text stays, to be sent again. */
    fun transcriptLeft() {
        if (voice is SendingTranscript) step(TranscriptReady)
    }

    /** The bin, the × and «انصراف». A sound at the computer is stopped with «توقف» instead. */
    fun drop() {
        val dropped = voice
        voiceRound++
        voice = null
        if (dropped is TranscriptReady) transcript.text = ""
        tell(null)
        launch {
            quietly {
                when (dropped) {
                    is Recording -> media.stopRecording()
                    is PreparingSound -> media.stopReading()
                    is SoundReady -> if (dropped.position != null) media.stopPlaying()
                    is Transcribing -> bridge.stopTurn()
                    is TranscriptReady, is SendingTranscript -> bridge.discardTranscript()
                    null -> {}
                }
            }
        }
    }

    /** The computer took the text of the sound as a message. */
    fun transcriptTaken() {
        if (voice !is TranscriptReady && voice !is SendingTranscript) return
        transcript.text = ""
        step(null)
    }

    /** Everything goes with the connection (FR-20). */
    fun clear() {
        photoRound++
        voiceRound++
        access = MediaAccess()
        photos.clear()
        readingPhotos = false
        sentPhotos = null
        voice = null
        transcript.text = ""
        tell(null)
        quietly { media.reset() }
    }

    private fun step(value: VoiceStep?) {
        voice = value
        changed()
    }

    private fun onMedia(event: MediaEvent) {
        val voice = voice
        when (event) {
            is Heard -> if (voice is Recording) {
                step(Recording(event.millis, event.level))
                if (event.isFull) finishRecording()
            }
            is RecordingDiscarded -> if (voice is Recording) {
                voiceRound++
                step(null)
            }
            is Played -> if (voice is SoundReady && voice.position != null) {
                step(SoundReady(voice.sound, voice.kind, if (event.isOver) null else event.millis))
            }
        }
    }
}
