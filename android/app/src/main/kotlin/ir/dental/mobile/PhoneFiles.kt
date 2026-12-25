package ir.dental.mobile

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/**
 * Files to and from the computer for lib/platform/phone_files.dart. Android's own screens pick a file and choose where to save
 * one, so the app needs no permission and reaches nothing else. A file goes through in pieces, never as a whole in memory and
 * never as a copy in the app's folders. The maps below belong to the main thread; reading and writing happen beside it, each
 * in the order it was asked for.
 */
class PhoneFiles(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "ir.dental.mobile/files").apply { setMethodCallHandler(::handle) }
    private val main = Handler(Looper.getMainLooper())
    private val reading = Executors.newSingleThreadExecutor()
    private val writing = Executors.newSingleThreadExecutor()

    private val sources = mutableMapOf<Int, InputStream>()
    private val targets = mutableMapOf<Int, Target>()
    private var lastId = 0

    private var picking: MethodChannel.Result? = null
    private var creating: MethodChannel.Result? = null

    private class Target(val uri: Uri, val stream: FileOutputStream, val file: Closeable)

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> {
                picking?.success(null)
                picking = null
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                if (open(intent, PICK_REQUEST, result)) picking = result
            }
            "create" -> {
                creating?.success(null)
                creating = null
                if (open(createIntent(call.arguments()!!), CREATE_REQUEST, result)) creating = result
            }
            "read" -> {
                val (id, length) = call.arguments<List<Int>>()!!
                val source = sources[id] ?: return result.error(FAILED, null, null)
                work(reading, result) { source.readUpTo(length) }
            }
            "close" -> {
                val source = sources.remove(call.arguments<Int>())
                work(reading, result) { source?.close() }
            }
            "write" -> {
                val (id, bytes) = call.arguments<List<Any>>()!!
                val target = targets[id] ?: return result.error(FAILED, null, null)
                work(writing, result) { target.stream.write(bytes as ByteArray) }
            }
            "finish" -> {
                val id = call.arguments<Int>()!!
                val target = targets[id] ?: return result.error(FAILED, null, null)
                // It stays in the map until then, so that a failure still deletes it.
                work(writing, result, {
                    targets.remove(id)
                    null
                }) {
                    // Some places, such as a cloud's, cannot be told to write it out now.
                    runCatching { target.stream.fd.sync() }
                    target.stream.close()
                    target.file.close()
                }
            }
            "discard" -> {
                val target = targets.remove(call.arguments<Int>())
                work(writing, result) { target?.let(::delete) }
            }
            "keepAwake" -> {
                // Not the window's flag, which belongs to the recorder.
                activity.window.decorView.keepScreenOn = call.arguments<Boolean>()!!
                result.success(null)
            }
            "reset" -> {
                closeAll()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun open(intent: Intent, request: Int, result: MethodChannel.Result): Boolean = try {
        @Suppress("DEPRECATION") // The new way needs an activity of another kind than Flutter's.
        activity.startActivityForResult(intent, request)
        true
    } catch (_: ActivityNotFoundException) {
        result.error(FAILED, null, null)
        false
    }

    private fun createIntent(name: String): Intent {
        // By the name only: Android then does not add another extension.
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
        return Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType(type ?: "application/octet-stream").putExtra(Intent.EXTRA_TITLE, name)
    }

    /** True when it was the answer to one of the two screens. */
    fun onActivityResult(request: Int, code: Int, data: Intent?): Boolean {
        val uri = data?.data?.takeIf { code == Activity.RESULT_OK }
        when (request) {
            PICK_REQUEST -> {
                val result = picking ?: return true
                picking = null
                if (uri == null) result.success(null) else openSource(uri, result)
            }
            CREATE_REQUEST -> {
                val result = creating
                creating = null
                when {
                    uri == null -> result?.success(null)
                    // Android ended the app meanwhile: nobody fills the new file.
                    result == null -> writing.execute { delete(uri) }
                    else -> openTarget(uri, result)
                }
            }
            else -> return false
        }
        return true
    }

    private fun openSource(uri: Uri, result: MethodChannel.Result) = work(reading, result, { (source, name, size) ->
        sources[++lastId] = source
        mapOf("id" to lastId, "name" to name, "size" to size)
    }) {
        // Another app could name one of this app's own files.
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw FileNotFoundException()
        val resolver = activity.contentResolver
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
        val size = resolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1
        // Some places, such as a cloud, do not say it, and what they say in a list may be old: it is counted once.
        Triple(resolver.open(uri), name ?: "", if (size >= 0) size else resolver.open(uri).use(InputStream::count))
    }

    private fun openTarget(uri: Uri, result: MethodChannel.Result) = work(writing, result, { target ->
        targets[++lastId] = target
        lastId
    }) {
        try {
            val file = activity.contentResolver.openFileDescriptor(uri, "w") ?: throw FileNotFoundException()
            Target(uri, FileOutputStream(file.fileDescriptor), file)
        } catch (failure: Exception) {
            delete(uri)
            throw failure
        }
    }

    /**
     * Deleted before it is closed: Android's downloads look at a file once it was closed, crash when it goes meanwhile, and take
     * this app with them.
     */
    private fun delete(target: Target) {
        delete(target.uri)
        runCatching { target.stream.close() }
        runCatching { target.file.close() }
    }

    private fun delete(uri: Uri) {
        runCatching { DocumentsContract.deleteDocument(activity.contentResolver, uri) }
    }

    /** Closes every file; the unfinished ones are deleted. */
    fun closeAll() {
        val open = sources.values.toList()
        val unfinished = targets.values.toList()
        sources.clear()
        targets.clear()
        reading.execute { open.forEach { runCatching(it::close) } }
        writing.execute { unfinished.forEach(::delete) }
        activity.window.decorView.keepScreenOn = false
    }

    /** [Unit], what a job without an answer gives, cannot be sent: Flutter throws. */
    private fun work(on: Executor, result: MethodChannel.Result, job: () -> Any?) =
        work(on, result, { it.takeIf { answer -> answer != Unit } }, job)

    /** [job] beside the main thread, then [answer] on it. */
    private fun <T> work(on: Executor, result: MethodChannel.Result, answer: (T) -> Any?, job: () -> T) {
        on.execute {
            val done = runCatching(job)
            // The error's text could hold the file's name.
            main.post { done.fold({ result.success(answer(it)) }) { result.error(FAILED, null, null) } }
        }
    }

    private companion object {
        const val PICK_REQUEST = 0x4d46
        const val CREATE_REQUEST = 0x4d47
        const val FAILED = "FAILED"
    }
}

private fun ContentResolver.open(uri: Uri): InputStream = openInputStream(uri) ?: throw FileNotFoundException()

/** The next [length] bytes, fewer only at the end. */
fun InputStream.readUpTo(length: Int): ByteArray {
    val bytes = ByteArray(length)
    var filled = 0
    while (filled < length) {
        val read = read(bytes, filled, length - filled)
        if (read < 0) return bytes.copyOf(filled)
        filled += read
    }
    return bytes
}

/** How many bytes are left in it; reads them all. */
fun InputStream.count(): Long {
    val piece = ByteArray(64 * 1024)
    var all = 0L
    while (true) {
        val read = read(piece)
        if (read < 0) return all
        all += read
    }
}
