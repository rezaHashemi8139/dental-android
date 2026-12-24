package ir.dental.mobile.media

import java.io.File
import java.io.InputStream
import java.nio.file.Files

/** Why a picked file or a recording is not used. */
class Refused(val reason: Reason) : Exception() {
    enum class Reason { TOO_LARGE, TOO_LONG, UNREADABLE, STOPPED }
}

/** All of [input] in memory, at most [max] bytes: whoever offers the file says nothing reliable about its size. */
fun readAll(input: InputStream, max: Int): ByteArray {
    val pieces = mutableListOf<ByteArray>()
    var size = 0
    try {
        while (true) {
            val piece = ByteArray(PIECE_BYTES)
            pieces += piece
            var filled = 0
            while (filled < piece.size) {
                val read = input.read(piece, filled, piece.size - filled)
                if (read < 0) break
                filled += read
                size += read
                if (size > max) throw Refused(Refused.Reason.TOO_LARGE)
            }
            if (filled < piece.size) break
        }
        val all = ByteArray(size)
        pieces.forEachIndexed { i, piece -> piece.copyInto(all, i * PIECE_BYTES, 0, minOf(PIECE_BYTES, size - i * PIECE_BYTES)) }
        return all
    } finally {
        pieces.forEach { it.fill(0) }
    }
}

private const val PIECE_BYTES = 256 * 1024

/** Deletes everything in [folder], which stays. A link in it is deleted itself, never what it points to. */
fun empty(folder: File) {
    folder.listFiles()?.forEach { entry ->
        if (entry.isDirectory && !Files.isSymbolicLink(entry.toPath())) empty(entry)
        entry.delete()
    }
}
