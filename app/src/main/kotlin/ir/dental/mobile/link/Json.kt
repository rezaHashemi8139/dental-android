// The JSON of the bridge. Strict: a value of another type than asked for is refused, so a frame of another shape never gets
// further than its reader.
package ir.dental.mobile.link

private val badShape get() = LinkRefused("invalid frame")

class Json(private val values: Map<String, Any?>) {
    constructor(vararg values: Pair<String, Any?>) : this(linkedMapOf(*values))

    val keys get() = values.keys

    /** The value as it is: a [String], [Long], [Double], [Boolean], [List], [Json] or null. */
    operator fun get(key: String): Any? = values[key]

    fun textOrNull(key: String): String? = values[key]?.let { it as? String ?: throw badShape }

    fun text(key: String): String = textOrNull(key) ?: throw badShape

    fun longOrNull(key: String): Long? = values[key]?.let { it as? Long ?: throw badShape }

    fun long(key: String): Long = longOrNull(key) ?: throw badShape

    fun intOrNull(key: String): Int? = longOrNull(key)?.let { if (it.toInt().toLong() == it) it.toInt() else throw badShape }

    fun int(key: String): Int = intOrNull(key) ?: throw badShape

    fun flag(key: String): Boolean = values[key] as? Boolean ?: throw badShape

    fun jsonOrNull(key: String): Json? = values[key]?.let { it as? Json ?: throw badShape }

    fun json(key: String): Json = jsonOrNull(key) ?: throw badShape

    fun list(key: String): List<Any?> = values[key] as? List<Any?> ?: throw badShape

    fun texts(key: String): List<String> = list(key).map { it as? String ?: throw badShape }

    fun longs(key: String): List<Long> = list(key).map { it as? Long ?: throw badShape }

    fun jsons(key: String): List<Json> = list(key).map { it as? Json ?: throw badShape }

    /** This with [more] in front. */
    fun after(vararg more: Pair<String, Any?>) = Json(linkedMapOf(*more).also { it.putAll(values) })

    fun encode(): ByteArray = StringBuilder().also { write(this, it) }.toString().toByteArray()

    companion object {
        fun parse(utf8: ByteArray): Json {
            val text = try {
                utf8.decodeToString(throwOnInvalidSequence = true)
            } catch (_: Exception) {
                throw badShape
            }
            return Parser(text).whole() as? Json ?: throw badShape
        }
    }
}

private fun write(value: Any?, to: StringBuilder) {
    when (value) {
        is String -> writeText(value, to)
        is Json -> {
            var before = '{'
            for (key in value.keys) {
                to.append(before)
                before = ','
                writeText(key, to)
                to.append(':')
                write(value[key], to)
            }
            if (before == '{') to.append(before)
            to.append('}')
        }
        is List<*> -> {
            to.append('[')
            value.forEachIndexed { index, item ->
                if (index > 0) to.append(',')
                write(item, to)
            }
            to.append(']')
        }
        else -> to.append(value)
    }
}

private const val HEX = "0123456789abcdef"

private fun writeText(text: String, to: StringBuilder) {
    to.append('"')
    for (char in text) {
        when {
            char == '"' || char == '\\' -> to.append('\\').append(char)
            char < ' ' -> to.append("\\u00").append(HEX[char.code shr 4]).append(HEX[char.code and 15])
            else -> to.append(char)
        }
    }
    to.append('"')
}

private const val MAX_DEPTH = 64

private class Parser(private val text: String) {
    private var at = 0

    fun whole(): Any? = value(0).also { if (peek() != END) throw badShape }

    /** The next character that is not white space. */
    private fun peek(): Char {
        while (at < text.length && text[at] in " \t\r\n") at++
        return if (at < text.length) text[at] else END
    }

    private fun take(char: Char): Boolean = (peek() == char).also { if (it) at++ }

    private fun need(char: Char) {
        if (!take(char)) throw badShape
    }

    private fun value(depth: Int): Any? {
        if (depth > MAX_DEPTH) throw badShape
        return when (peek()) {
            '{' -> {
                at++
                val values = LinkedHashMap<String, Any?>()
                if (!take('}')) {
                    do {
                        if (peek() != '"') throw badShape
                        val key = string()
                        need(':')
                        values[key] = value(depth + 1)
                    } while (take(','))
                    need('}')
                }
                Json(values)
            }
            '[' -> {
                at++
                val items = ArrayList<Any?>()
                if (!take(']')) {
                    do items += value(depth + 1) while (take(','))
                    need(']')
                }
                items
            }
            '"' -> string()
            't' -> word("true", true)
            'f' -> word("false", false)
            'n' -> word("null", null)
            else -> number()
        }
    }

    private fun word(word: String, value: Any?): Any? {
        if (!text.startsWith(word, at)) throw badShape
        at += word.length
        return value
    }

    private fun number(): Any {
        val match = NUMBER.matchAt(text, at) ?: throw badShape
        at = match.range.last + 1
        val whole = match.groupValues[1].isEmpty()
        return (if (whole) match.value.toLongOrNull() else match.value.toDoubleOrNull()) ?: throw badShape
    }

    private fun string(): String {
        val start = ++at
        while (at < text.length && text[at] != '"' && text[at] != '\\' && text[at] >= ' ') at++
        if (at < text.length && text[at] == '"') return text.substring(start, at++)
        val out = StringBuilder().append(text, start, at)
        while (at < text.length) {
            when (val char = text[at++]) {
                '"' -> return out.toString()
                '\\' -> out.append(escaped())
                else -> if (char < ' ') throw badShape else out.append(char)
            }
        }
        throw badShape
    }

    private fun escaped(): Char {
        if (at >= text.length) throw badShape
        return when (val char = text[at++]) {
            '"', '\\', '/' -> char
            'b' -> '\b'
            'f' -> '\u000c'
            'n' -> '\n'
            'r' -> '\r'
            't' -> '\t'
            'u' -> {
                var code = 0
                repeat(4) {
                    val digit = if (at < text.length) HEX.indexOf(text[at++].lowercaseChar()) else -1
                    if (digit < 0) throw badShape
                    code = code * 16 + digit
                }
                code.toChar()
            }
            else -> throw badShape
        }
    }

    private companion object {
        const val END = '\u0000'
        val NUMBER = Regex("-?(?:0|[1-9]\\d*)((?:\\.\\d+)?(?:[eE][+-]?\\d+)?)")
    }
}
