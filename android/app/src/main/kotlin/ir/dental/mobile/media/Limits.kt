package ir.dental.mobile.media

import java.io.File
import java.io.InputStream
import java.nio.file.Files
import kotlin.math.roundToInt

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

/** [width] and [height] so that the longer side is at most [max]; never larger than before. */
fun fit(width: Int, height: Int, max: Int): Pair<Int, Int> {
    val scale = minOf(1.0, max.toDouble() / maxOf(width, height))
    return maxOf(1, (width * scale).roundToInt()) to maxOf(1, (height * scale).roundToInt())
}

/** By how much a photo can be shrunk while it is read, and still be at least [max] long. */
fun sampleSize(width: Int, height: Int, max: Int): Int {
    var size = 1
    while (maxOf(width, height) / (size * 2) >= max) size *= 2
    return size
}

/** How a photo has to be turned: first mirrored left to right, then turned clockwise. */
data class Turn(val degrees: Int, val mirrored: Boolean)

/** [orientation] as EXIF numbers it, 1 to 8. */
fun turnFor(orientation: Int) = when (orientation) {
    2 -> Turn(0, true)
    3 -> Turn(180, false)
    4 -> Turn(180, true)
    5 -> Turn(270, true)
    6 -> Turn(90, false)
    7 -> Turn(90, true)
    8 -> Turn(270, false)
    else -> Turn(0, false)
}
