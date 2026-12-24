package ir.dental.mobile.media

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Intent
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/**
 * Photos and sound for lib/platform/phone_media.dart. Picked files are read straight into memory: no copy, no permission,
 * and the original is never touched (FR-25, FR-26, FR-36). Everything here runs on the main thread except [work].
 */
class PhoneMedia(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "ir.dental.mobile/media").apply { setMethodCallHandler(::handle) }
    private val main = Handler(Looper.getMainLooper())
    private val audio = activity.getSystemService(AudioManager::class.java)
    private var focus: AudioFocusRequest? = null

    private var picking: Picking? = null
    private var recorder: Recorder? = null
    private var player: Player? = null

    /** Counts up when what runs is no longer wanted. */
    @Volatile
    private var generation = 0

    private class Picking(val result: MethodChannel.Result, val maxPhotos: Int?)

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "pickPhotos" -> pick(result, call.arguments<Int>()!!)
                "pickAudio" -> pick(result, null)
                "photoFromFrame" -> readFrame(call, result)
                "startRecording" -> result.answer(startRecording())
                "stopRecording" -> result.answer(stopRecording())
                "play" -> result.answer(play(call.arguments<ByteArray>()!!))
                "stopPlaying" -> result.answer(stopPlaying())
                "stopReading" -> result.answer(stopReading())
                "reset" -> {
                    stopReading()
                    stopSound()
                    work(result) { empty(activity.cacheDir) }
                }
                else -> result.notImplemented()
            }
        } catch (_: ActivityNotFoundException) {
            result.error(UNAVAILABLE, null, null)
        } catch (_: RuntimeException) {
            // The microphone or the loudspeaker is taken, or the phone has none.
            stopSound()
            result.error(UNAVAILABLE, null, null)
        }
    }

    /** Flutter cannot send [Unit], what a function without an answer gives: it throws, as if the work had failed. */
    private fun MethodChannel.Result.answer(value: Any?) = success(value.takeIf { it != Unit })

    // Picking.

    private fun pick(result: MethodChannel.Result, maxPhotos: Int?) {
        val intent = if (maxPhotos == null) fileIntent("audio/*") else photoIntent(maxPhotos)
        @Suppress("DEPRECATION") // The new way needs an activity of another kind than Flutter's.
        activity.startActivityForResult(intent, PICK_REQUEST)
        picking?.result?.success(null)
        picking = Picking(result, maxPhotos)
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

    /** True when it was the answer to [pick]. */
    fun onActivityResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != PICK_REQUEST) return false
        // Android ended the app during the pick: nobody waits any more.
        val picked = picking ?: return true
        picking = null
        val many = data?.clipData
        val uris = if (many != null) (0 until many.itemCount).map { many.getItemAt(it).uri } else listOfNotNull(data?.data)
        if (code != Activity.RESULT_OK || uris.isEmpty()) {
            picked.result.success(null)
        } else if (picked.maxPhotos == null) {
            readAudio(uris.first(), picked.result)
        } else {
            readPhotos(uris, picked.maxPhotos, picked.result)
        }
        return true
    }

    private fun readAudio(uri: Uri, result: MethodChannel.Result) = work(result) { isStopped ->
        val file = read(uri, MAX_AUDIO_FILE_BYTES)
        try {
            speechFrom(file, isStopped)
        } finally {
            file.fill(0)
        }
    }

    private fun readPhotos(uris: List<Uri>, max: Int, result: MethodChannel.Result) = work(result) { isStopped ->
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
        mapOf("photos" to photos, "tooMany" to maxOf(0, uris.size - max), "unreadable" to unreadable)
    }

    private fun readFrame(call: MethodCall, result: MethodChannel.Result) {
        val nv21 = call.argument<ByteArray>("nv21")!!
        val width = call.argument<Int>("width")!!
        val height = call.argument<Int>("height")!!
        val degrees = call.argument<Int>("degrees")!!
        work(result) {
            try { photoFromFrame(nv21, width, height, degrees) } finally { nv21.fill(0) }
        }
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

    private fun stopReading() {
        generation++
        picking?.result?.success(null)
        picking = null
    }

    /** [job] beside the main thread; its answer, or why it refused, goes to [result]. */
    private fun work(result: MethodChannel.Result, job: (isStopped: () -> Boolean) -> Any) {
        val started = generation
        thread(name = "media") {
            val answer = runCatching { job { generation != started } }
            main.post {
                answer.fold({ result.answer(it) }) {
                    result.error((it as? Refused)?.reason?.name ?: Refused.Reason.UNREADABLE.name, null, null)
                }
            }
        }
    }

    // Sound.

    private fun startRecording() {
        stopSound()
        takeFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
        recorder = Recorder { millis, level, isFull -> tell("heard", mapOf("millis" to millis, "level" to level, "isFull" to isFull)) }
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    /** Null when nothing was recorded, or when the recording was discarded in the background (AC-31). */
    private fun stopRecording(): ByteArray? {
        val file = recorder?.stop()
        recorder = null
        endSound()
        return file
    }

    private fun play(file: ByteArray) {
        stopSound()
        takeFocus(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        var mine: Player? = null
        mine = Player(file) { millis, isOver ->
            tell("played", mapOf("millis" to millis, "isOver" to isOver))
            if (isOver) main.post { if (player === mine) stopPlaying() }
        }
        player = mine
    }

    private fun stopPlaying() {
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
        if (recorder != null) channel.invokeMethod("recordingDiscarded", null)
        if (player != null) channel.invokeMethod("played", mapOf("millis" to 0L, "isOver" to true))
        stopSound()
    }

    private fun tell(event: String, values: Map<String, Any>) {
        main.post { channel.invokeMethod(event, values) }
    }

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
        const val PICK_REQUEST = 0x4d45
        const val UNAVAILABLE = "UNAVAILABLE"
    }
}
