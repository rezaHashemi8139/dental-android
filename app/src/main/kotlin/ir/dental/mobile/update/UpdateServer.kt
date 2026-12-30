package ir.dental.mobile.update

import ir.dental.mobile.link.Json
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/** A newer app on the server. [required]: this one may not be used any more. */
class NewVersion(val name: String, val required: Boolean, val notes: String, val file: URL, val sha256: String)

/**
 * Where new versions of this app come from: `phone.json` on the dental server (dental-server/internal/releases/phone.go). It is
 * told the platform and the version of the app, and nothing else. Every call blocks, and throws when there is no answer.
 */
class UpdateServer(address: String) {
    private val address = URL(address)

    /** Null: there is nothing newer, or it was withdrawn. */
    fun newest(): NewVersion? = open(address) { connection ->
        when (connection.responseCode) {
            HttpURLConnection.HTTP_NO_CONTENT -> null
            HttpURLConnection.HTTP_OK -> read(Json.parse(connection.inputStream.use { it.upTo(MAX_ANSWER) }))
            else -> throw IOException("no answer")
        }
    }

    private fun read(json: Json): NewVersion {
        val file = URL(address, json.text("url"))
        val sha256 = json.text("sha256")
        // The app is taken from nobody but the server that was asked.
        if (file.protocol != address.protocol || file.authority != address.authority || !SHA256.matches(sha256)) {
            throw IOException("bad answer")
        }
        return NewVersion(json.text("version"), json.flag("required"), json.textOrNull("notes").orEmpty().trim(), file, sha256)
    }

    /**
     * Writes the app into what [target] opens for its size in bytes. Throws when it is not the file the server described: what
     * was written must not be used then. [onProgress]: 0 to 1.
     */
    fun download(version: NewVersion, target: (Long) -> OutputStream, onProgress: (Double) -> Unit) = open(version.file) { connection ->
        val size = connection.contentLengthLong
        if (connection.responseCode != HttpURLConnection.HTTP_OK || size !in 1..MAX_APP) throw IOException("no file")
        val hash = MessageDigest.getInstance("SHA-256")
        connection.inputStream.use { from ->
            target(size).use { to ->
                val part = ByteArray(PART)
                var done = 0L
                while (true) {
                    val length = from.read(part)
                    if (length < 0) break
                    done += length
                    if (done > size) throw IOException("too long")
                    hash.update(part, 0, length)
                    to.write(part, 0, length)
                    onProgress(done.toDouble() / size)
                }
            }
        }
        val found = hash.digest().joinToString("") { "%02x".format(java.util.Locale.ROOT, it) }
        if (found != version.sha256) throw IOException("another file")
    }

    private fun <T> open(from: URL, work: (HttpURLConnection) -> T): T {
        val connection = from.openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = TIMEOUT
            connection.readTimeout = TIMEOUT
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            // Android would tell the model of the phone, and would ask for a packed file, whose size is not known.
            connection.setRequestProperty("User-Agent", "dental-android")
            connection.setRequestProperty("Accept-Encoding", "identity")
            return work(connection)
        } finally {
            connection.disconnect()
        }
    }

    private companion object {
        const val TIMEOUT = 20_000
        const val MAX_ANSWER = 64 * 1024
        const val MAX_APP = 64L * 1024 * 1024
        const val PART = 16 * 1024
        val SHA256 = Regex("[0-9a-f]{64}")
    }
}

private fun InputStream.upTo(limit: Int): ByteArray {
    val out = java.io.ByteArrayOutputStream()
    val part = ByteArray(4096)
    while (true) {
        val length = read(part)
        if (length < 0) return out.toByteArray()
        out.write(part, 0, length)
        if (out.size() > limit) throw IOException("too long")
    }
}
