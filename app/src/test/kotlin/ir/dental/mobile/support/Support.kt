package ir.dental.mobile.support

import ir.dental.mobile.bridge.BridgeFailure
import ir.dental.mobile.bridge.FileReader
import ir.dental.mobile.bridge.FileWriter
import ir.dental.mobile.link.Json
import java.io.ByteArrayOutputStream
import kotlin.math.min
import org.junit.Assert.assertEquals

fun unhex(text: String) = ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }

fun all(byte: Int, length: Int = 32) = ByteArray(length) { byte.toByte() }

fun someBytes(length: Int) = ByteArray(length) { (it * 7).toByte() }

/** Json as maps and lists, which compare by content. */
fun plain(value: Any?): Any? = when (value) {
    is Json -> value.keys.associateWith { plain(value[it]) }
    is List<*> -> value.map(::plain)
    is Int -> value.toLong()
    else -> value
}

fun assertJson(expected: Json, actual: Json) = assertEquals(plain(expected), plain(actual))

/** The key [work] failed with; null when it is done. */
suspend fun failure(work: suspend () -> Any?): String? = try {
    work()
    null
} catch (failure: BridgeFailure) {
    failure.key
}

suspend inline fun <reified T : Throwable> assertFails(why: String = "", work: () -> Any?): T {
    val error = try {
        work()
        null
    } catch (error: Throwable) {
        error
    }
    return error as? T ?: throw AssertionError("$why: expected ${T::class.simpleName}, got $error", error)
}

/** A file in memory. */
class MemoryFile(private val content: ByteArray) : FileReader {
    private var at = 0

    override suspend fun read(length: Int): ByteArray {
        val start = at
        at = min(start + length, content.size)
        return content.copyOfRange(start, at)
    }
}

/** A new file in memory. */
class MemoryTarget : FileWriter {
    private val written = ByteArrayOutputStream()

    /** Nothing more can be written, as on a full phone. */
    var full = false
    var finished = false
    var discarded = false

    val content: ByteArray get() = written.toByteArray()

    override suspend fun write(bytes: ByteArray) {
        check(!full)
        written.write(bytes)
    }

    override suspend fun finish() {
        finished = true
    }

    override suspend fun discard() {
        discarded = true
    }
}
