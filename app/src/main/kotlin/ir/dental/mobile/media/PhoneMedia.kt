package ir.dental.mobile.media

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.view.WindowManager
import ir.dental.mobile.async.Events
import ir.dental.mobile.async.inBackground
import ir.dental.mobile.async.loop
import ir.dental.mobile.platform.Access
import ir.dental.mobile.platform.Heard
import ir.dental.mobile.platform.Media
import ir.dental.mobile.platform.MediaEvent
import ir.dental.mobile.platform.MediaFailure
import ir.dental.mobile.platform.PickedPhotos
import ir.dental.mobile.platform.Played
import ir.dental.mobile.platform.RecordingDiscarded
import ir.dental.mobile.platform.Screens

/**
 * Picked files are read straight into memory: no copy, no permission, and the original is never touched (FR-25, FR-26, FR-36).
 * Everything here runs on the main thread except [work].
 */
class PhoneMedia(private val activity: Activity, private val screens: Screens) : Media {
    override val events = Events<MediaEvent>()
    private val audio = activity.getSystemService(AudioManager::class.java)
    private var focus: AudioFocusRequest? = null
    private var recorder: Recorder? = null
    private var player: Player? = null

    /** Counts up when what runs is no longer wanted. */
    @Volatile
    private var generation = 0

    // Picking.

    private suspend fun pick(intent: Intent): List<Uri> {
        val data = try {
            screens.open(PICK, intent)
        } catch (_: RuntimeException) {
            throw MediaFailure(MediaFailure.Reason.UNAVAILABLE)
        }
        val many = data?.clipData
        return if (many != null) (0 until many.itemCount).map { many.getItemAt(it).uri } else listOfNotNull(data?.data)
    }

    private fun photoIntent(max: Int): Intent {
        val hasPhotoPicker = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ||
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 2
        if (!hasPhotoPicker) return fileIntent("image/*").putExtra(Intent.EXTRA_ALLOW_MULTIPLE, max > 1)
        return Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*").apply {
            // Android refuses a maximum of one: that is what it does without it.
            if (max > 1) putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, max)
        }
    }

    private fun fileIntent(type: String) = Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).setType(type)

    override suspend fun pickAudio(): ByteArray? {
        val uri = pick(fileIntent("audio/*")).firstOrNull() ?: return null
        return work { isStopped ->
            val file = read(uri, MAX_AUDIO_FILE_BYTES)
            try {
                speechFrom(file, isStopped)
            } finally {
                file.fill(0)
            }
        }
    }

    override suspend fun pickPhotos(max: Int): PickedPhotos? {
        val uris = pick(photoIntent(max))
        if (uris.isEmpty()) return null
        return work { isStopped ->
            val photos = mutableListOf<ByteArray>()
            var unreadable = 0
            for (uri in uris.take(max)) {
                if (isStopped()) throw Refused(Refused.Reason.STOPPED)
                try {
                    val original = read(uri, MAX_PICKED_PHOTO_BYTES)
                    photos += try { photoFrom(original) } finally { original.fill(0) }
                } catch (_: Refused) {
                    unreadable++
                }
            }
            PickedPhotos(photos, tooMany = maxOf(0, uris.size - max), unreadable = unreadable)
        }
    }

    override suspend fun photoFromFrame(nv21: ByteArray, width: Int, height: Int, degrees: Int): ByteArray? = work {
        try { photoOf(nv21, width, height, degrees) } finally { nv21.fill(0) }
    }

    private fun read(uri: Uri, max: Int): ByteArray {
        // Another app answers the pick; only what it offers itself is read, never a path into this app.
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw Refused(Refused.Reason.UNREADABLE)
        try {
            val input = activity.contentResolver.openInputStream(uri) ?: throw Refused(Refused.Reason.UNREADABLE)
            return input.use { readAll(it, max) }
        } catch (refused: Refused) {
            throw refused
        } catch (_: Exception) {
            throw Refused(Refused.Reason.UNREADABLE)
        } catch (_: OutOfMemoryError) {
            throw Refused(Refused.Reason.TOO_LARGE)
        }
    }

    override fun stopReading() {
        generation++
        screens.cancel(PICK)
    }

    /** [job] beside the main thread. Null when it was stopped. */
    private suspend fun <T> work(job: (isStopped: () -> Boolean) -> T): T? {
        val started = generation
        val answer = inBackground { runCatching { job { generation != started } } }
        answer.onSuccess { return it }
        throw MediaFailure(
            when ((answer.exceptionOrNull() as? Refused)?.reason) {
                Refused.Reason.STOPPED -> return null
                Refused.Reason.TOO_LARGE -> MediaFailure.Reason.TOO_LARGE
                Refused.Reason.TOO_LONG -> MediaFailure.Reason.TOO_LONG
                else -> MediaFailure.Reason.UNREADABLE
            },
        )
    }

    // Sound.

    override suspend fun startRecording(): Access {
        val access = screens.ask(android.Manifest.permission.RECORD_AUDIO)
        if (access == Access.GRANTED) {
            sound {
                stopSound()
                takeFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
                recorder = Recorder { millis, level, isFull -> tell(Heard(millis, level, isFull)) }
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
        return access
    }

    /** Null also when the recording was discarded in the background (AC-31). */
    override fun stopRecording(): ByteArray? {
        val file = recorder?.stop()
        recorder = null
        endSound()
        return file
    }

    override fun play(sound: ByteArray) = sound {
        stopSound()
        takeFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        var mine: Player? = null
        // The player overwrites what it played.
        mine = Player(sound.copyOf()) { millis, isOver ->
            tell(Played(millis, isOver))
            if (isOver) loop.post { if (player === mine) stopPlaying() }
        }
        player = mine
    }

    /** The microphone or the loudspeaker may be taken, or the phone has none. */
    private inline fun sound(work: () -> Unit) = try {
        work()
    } catch (_: RuntimeException) {
        stopSound()
        throw MediaFailure(MediaFailure.Reason.UNAVAILABLE)
    }

    override fun stopPlaying() {
        player?.stop()
        player = null
        endSound()
    }

    private fun stopSound() {
        recorder?.discard()
        recorder = null
        stopPlaying()
    }

    /** A recording is discarded and nothing plays on when the app leaves the screen (AC-31). */
    fun onStop() {
        if (recorder != null) events.add(RecordingDiscarded)
        if (player != null) events.add(Played(0, isOver = true))
        stopSound()
    }

    override fun reset() {
        stopReading()
        stopSound()
        val cache = activity.cacheDir
        Thread { empty(cache) }.start()
    }

    /** From the threads of the recorder and the player. */
    private fun tell(event: MediaEvent) = loop.post { events.add(event) }

    /** Other apps' music waits. */
    private fun takeFocus(kind: Int) {
        focus = AudioFocusRequest.Builder(kind).setAudioAttributes(Player.SPEECH).build().also(audio::requestAudioFocus)
    }

    private fun endSound() {
        focus?.let(audio::abandonAudioFocusRequest)
        focus = null
        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    private companion object {
        const val PICK = 0x4d45
    }
}
