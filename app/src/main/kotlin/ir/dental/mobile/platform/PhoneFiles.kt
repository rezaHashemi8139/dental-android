package ir.dental.mobile.platform

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.loop
import ir.dental.mobile.bridge.FileWriter
import java.io.Closeable
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/**
 * Files to and from the computer. A file goes through in pieces, never as a whole in memory and never as a copy in the app's
 * folders. The sets below belong to the main thread; reading and writing happen beside it, each in the order it was asked for.
 */
class PhoneFiles(private val activity: Activity, private val screens: Screens) : Files {
    private val reading = Executors.newSingleThreadExecutor()
    private val writing = Executors.newSingleThreadExecutor()
    private val sources = HashSet<Source>()
    private val targets = HashSet<Target>()

    private inner class Source(val stream: InputStream, override val name: String, override val size: Long) : PickedFile {
        override suspend fun read(length: Int): ByteArray {
            if (this !in sources) throw FileNotFoundException()
            return work(reading) { stream.readUpTo(length) }
        }

        override fun close() {
            if (sources.remove(this)) reading.execute { runCatching(stream::close) }
        }
    }

    private inner class Target(val uri: Uri, val stream: FileOutputStream, val file: Closeable) : FileWriter {
        override suspend fun write(bytes: ByteArray) {
            if (this !in targets) throw FileNotFoundException()
            work(writing) { stream.write(bytes) }
        }

        override suspend fun finish() {
            if (this !in targets) throw FileNotFoundException()
            work(writing) {
                // Some places, such as a cloud's, cannot be told to write it out now.
                runCatching { stream.fd.sync() }
                stream.close()
                file.close()
            }
            // It stays in the set until then, so that a failure still deletes it.
            targets -= this
        }

        override suspend fun discard() {
            if (targets.remove(this)) work(writing) { delete(this) }
        }
    }

    init {
        // Android ended the app while the colleague chose the place: nobody fills the new file.
        screens.orphan = { kind, data -> if (kind == CREATE) data.data?.let { uri -> writing.execute { delete(uri) } } }
    }

    override suspend fun pick(): PickedFile? {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
        val uri = screens.open(PICK, intent)?.data ?: return null
        return work(reading) {
            // Another app could name one of this app's own files.
            if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw FileNotFoundException()
            val resolver = activity.contentResolver
            val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
            val size = resolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1
            // Some places, such as a cloud, do not say it, and what they say in a list may be old: it is counted once.
            Source(resolver.open(uri), name.orEmpty(), if (size >= 0) size else resolver.open(uri).use(InputStream::count))
        }.also(sources::add)
    }

    override suspend fun create(name: String): FileWriter? {
        // By the name only: Android then does not add another extension.
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType(type ?: "application/octet-stream").putExtra(Intent.EXTRA_TITLE, name)
        val uri = screens.open(CREATE, intent)?.data ?: return null
        return work(writing) {
            try {
                val file = activity.contentResolver.openFileDescriptor(uri, "w") ?: throw FileNotFoundException()
                Target(uri, FileOutputStream(file.fileDescriptor), file)
            } catch (failure: Exception) {
                delete(uri)
                throw failure
            }
        }.also(targets::add)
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

    /** Not the window's flag, which belongs to the recorder. */
    override fun keepAwake(on: Boolean) {
        activity.window.decorView.keepScreenOn = on
    }

    override fun reset() {
        sources.toList().forEach { it.close() }
        val unfinished = targets.toList()
        targets.clear()
        writing.execute { unfinished.forEach(::delete) }
        keepAwake(false)
    }

    private suspend fun <T> work(on: Executor, job: () -> T): T {
        val done = Promise<T>()
        on.execute {
            val result = runCatching(job)
            loop.post { done.settle(result) }
        }
        return done.await()
    }

    private companion object {
        const val PICK = 0x4d46
        const val CREATE = 0x4d47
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
