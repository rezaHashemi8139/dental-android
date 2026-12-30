// What the app needs of the phone itself. The screens and their state know these interfaces only; the tests have their own.
package ir.dental.mobile.platform

import ir.dental.mobile.async.Events
import ir.dental.mobile.bridge.FileReader
import ir.dental.mobile.bridge.FileWriter

/** Whether Android lets the app use the camera or the microphone. After [REFUSED_FOR_GOOD] only the phone's settings help. */
enum class Access { GRANTED, REFUSED, REFUSED_FOR_GOOD }

/** A file the colleague picked, open for reading until [close]. */
interface PickedFile : FileReader {
    val name: String
    val size: Long

    fun close()
}

/**
 * Files of this phone, picked and saved with Android's own screens: the app needs no permission and reaches only what the
 * colleague chose. Any exception: the phone has no app for it, or the file cannot be opened.
 */
interface Files {
    /** Null: nothing was picked. */
    suspend fun pick(): PickedFile?

    /** Asks where to save a file, with [name] proposed. Null: the colleague did not choose. */
    suspend fun create(name: String): FileWriter?

    /** The screen stays on while a file is on its way: a sleeping phone cuts the network. */
    fun keepAwake(on: Boolean)

    /** Closes every file and deletes the unfinished ones. */
    fun reset()
}

/** Why no photo, sound or recording came. */
class MediaFailure(val reason: Reason) : Exception(reason.name) {
    enum class Reason { TOO_LARGE, TOO_LONG, UNREADABLE, UNAVAILABLE }
}

/**
 * [photos]: JPEGs, ready to send: at most 1,600 pixels long and 2 MiB, without EXIF. [tooMany]: picked beyond the maximum, and
 * left out.
 */
class PickedPhotos(val photos: List<ByteArray>, val tooMany: Int = 0, val unreadable: Int = 0)

sealed class MediaEvent

/**
 * The recording goes on; at [isFull] it ended by itself after two minutes and waits for [Media.stopRecording]. [level] is 0 to 1.
 */
class Heard(val millis: Long, val level: Double, val isFull: Boolean) : MediaEvent()

/** The app left the screen while it recorded (AC-31). */
object RecordingDiscarded : MediaEvent()

class Played(val millis: Long, val isOver: Boolean) : MediaEvent()

/**
 * Photos and sound of this phone, in memory only (FR-25 to FR-27, FR-36). Sound is always the server's one WAV form, whatever
 * was picked. Every call throws [MediaFailure].
 */
interface Media {
    val events: Events<MediaEvent>

    /** Android's own picker for at most [max] photos. Null: nothing was picked, or [reset] came first. */
    suspend fun pickPhotos(max: Int): PickedPhotos?

    /** A photo as in [pickPhotos] from one [nv21] frame of the live picture, turned clockwise by [degrees]. Null as there. */
    suspend fun photoFromFrame(nv21: ByteArray, width: Int, height: Int, degrees: Int): ByteArray?

    /**
     * Android's own picker for one sound file of at most 10 MiB and three minutes. Null as in [pickPhotos], or after
     * [stopReading].
     */
    suspend fun pickAudio(): ByteArray?

    /** The colleague no longer waits for a picked file. */
    fun stopReading()

    /** Asks for the microphone if Android has not asked yet; records only when it may be used. */
    suspend fun startRecording(): Access

    /** Null when nothing was recorded. */
    fun stopRecording(): ByteArray?

    fun play(sound: ByteArray)

    fun stopPlaying()

    /** Ends and forgets everything above and empties the app's own cache folder (AC-39). */
    fun reset()
}

/** The camera permission, for the QR scanner and the photo of a paper (FR-11, FR-25). */
interface CameraAccess {
    /** Asks if Android has not asked yet; true when the camera may be used. */
    suspend fun ensure(): Boolean

    fun openPhoneSettings()
}
