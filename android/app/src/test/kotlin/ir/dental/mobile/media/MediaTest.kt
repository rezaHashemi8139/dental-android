package ir.dental.mobile.media

import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.ShortBuffer
import java.nio.file.Files
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt

// Run by `gradlew :app:checkMedia`: plain checks, so that the app needs no test library.

fun main() {
    val tests = listOf(
        "the file has the server's form" to ::fileForm,
        "16 kHz, one channel, stays as it is" to ::sameSamples,
        "other rates and channels keep the tone, its strength and its length" to ::tones,
        "what 16 kHz cannot hold is left out" to ::aliases,
        "the form may change on the way" to ::changingForm,
        "nothing longer than the limit" to ::limit,
        "a loud sound is not turned around" to ::loud,
        "a file is read whole or refused" to ::reading,
        "a photo's size, and which way is up" to ::photoSizes,
        "a folder is emptied, and what a link points to stays" to ::emptying,
    )
    for ((name, test) in tests) {
        test()
        println("ok  $name")
    }
    println("${tests.size} media tests passed")
}

private fun same(actual: Any?, expected: Any?) = check(actual == expected) { "$actual instead of $expected" }

private fun tone(hertz: Double, rate: Int, seconds: Double, channels: Int = 1, level: Double = 10_000.0): ShortBuffer {
    val samples = ShortArray((rate * seconds).toInt() * channels) { (level * sin(2 * PI * hertz * (it / channels) / rate)).toInt().toShort() }
    return ShortBuffer.wrap(samples)
}

private fun convert(samples: ShortBuffer, rate: Int, channels: Int = 1, maxSeconds: Int = 10): ShortArray {
    val wav = SpeechWav(maxSeconds)
    wav.format(rate, channels)
    // In uneven parts, as a decoder gives them.
    while (samples.hasRemaining()) {
        val part = samples.duplicate().apply { limit(minOf(limit(), position() + 1001 * channels)) }
        wav.add(part)
        samples.position(part.position())
    }
    return samplesOf(wav.finish())
}

private fun samplesOf(file: ByteArray): ShortArray {
    val data = ByteBuffer.wrap(file, 44, file.size - 44).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
    return ShortArray(data.remaining()).also(data::get)
}

/** The strength of [hertz] in the middle of [samples]. */
private fun strength(samples: ShortArray, hertz: Double): Double {
    val middle = samples.copyOfRange(samples.size / 4, samples.size * 3 / 4)
    var (a, b) = 0.0 to 0.0
    middle.forEachIndexed { i, sample ->
        a += sample * sin(2 * PI * hertz * i / 16_000)
        b += sample * sin(2 * PI * hertz * i / 16_000 + PI / 2)
    }
    return 2 * sqrt(a * a + b * b) / middle.size
}

private fun fileForm() {
    val wav = SpeechWav(180)
    wav.add(ShortBuffer.wrap(ShortArray(180 * 16_000) { 1 }))
    // The last samples still wait for those around them.
    same(wav.millis, 179_999L)
    val file = wav.finish()
    same(file.size, 5_760_044)
    // The same bytes as `WAV_FORMAT` in the desktop's assistant_voice.rs.
    val header = "RIFF".toByteArray() + byteArrayOf(0x24, 0xe4.toByte(), 0x57, 0) + "WAVEfmt ".toByteArray() +
        byteArrayOf(0x10, 0, 0, 0, 1, 0, 1, 0, 0x80.toByte(), 0x3e, 0, 0, 0, 0x7d, 0, 0, 2, 0, 0x10, 0) +
        "data".toByteArray() + byteArrayOf(0, 0xe4.toByte(), 0x57, 0)
    check(file.copyOf(44).contentEquals(header)) { "header" }
    wav.wipe()
    same(file[50].toInt(), 1)
}

private fun sameSamples() {
    val samples = ShortArray(5000) { (it * 7919 % 30_000 - 15_000).toShort() }
    val converted = convert(ShortBuffer.wrap(samples), 16_000)
    same(converted.size, samples.size)
    check(converted.indices.all { abs(converted[it] - samples[it]) <= 1 }) { "changed" }
}

private fun tones() {
    for ((rate, channels) in listOf(8_000 to 1, 11_025 to 1, 22_050 to 2, 44_100 to 2, 48_000 to 1, 48_000 to 6, 96_000 to 2, 44_099 to 1)) {
        val converted = convert(tone(1000.0, rate, 2.0, channels), rate, channels)
        check(abs(converted.size - 32_000) <= 2) { "$rate: ${converted.size} samples" }
        val strength = strength(converted, 1000.0)
        check(strength in 9_800.0..10_200.0) { "$rate, $channels: $strength" }
        // Nothing but the tone.
        val error = converted.copyOfRange(100, 31_900).indices.maxOf { i ->
            abs(converted[i + 100] - 10_000 * sin(2 * PI * 1000 * (i + 100) / 16_000))
        }
        check(error < 200) { "$rate, $channels: off by $error" }
    }
}

private fun aliases() {
    // 12 kHz would come back as 4 kHz.
    val strength = strength(convert(tone(12_000.0, 48_000, 2.0), 48_000), 4000.0)
    check(strength < 30) { "$strength left" }
}

private fun changingForm() {
    val wav = SpeechWav(10)
    wav.format(44_100, 2)
    wav.add(tone(500.0, 44_100, 1.0, 2))
    wav.format(48_000, 1)
    wav.add(tone(500.0, 48_000, 1.0))
    check(abs(samplesOf(wav.finish()).size - 32_000) <= 2) { "length" }
    val empty = SpeechWav(10)
    empty.format(44_100, 2)
    empty.format(48_000, 1)
    same(empty.finish().size, 44)
}

private fun limit() {
    val wav = SpeechWav(3)
    wav.format(48_000, 1)
    wav.add(tone(500.0, 48_000, 4.0))
    check(wav.isFull)
    same(wav.finish().size, 44 + 3 * 32_000)
    check(abs(wav.dropped - 16_000) <= 2) { "${wav.dropped} dropped" }
}

private fun loud() {
    val edges = ShortArray(9000) { if (it / 60 % 2 == 0) Short.MAX_VALUE else Short.MIN_VALUE }
    val converted = convert(ShortBuffer.wrap(edges), 48_000)
    check((0 until 150).all { converted[it * 20 + 10] > 25_000 == (it % 2 == 0) }) { "turned around" }
}

private fun reading() {
    val bytes = ByteArray(700_000) { it.toByte() }
    // Little at a time, as a network file comes.
    val slow = object : InputStream() {
        val from = ByteArrayInputStream(bytes)
        override fun read() = from.read()
        override fun read(to: ByteArray, off: Int, len: Int) = from.read(to, off, minOf(len, 1234))
    }
    check(readAll(slow, 700_000).contentEquals(bytes)) { "changed" }
    same(readAll(ByteArrayInputStream(ByteArray(0)), 5).size, 0)
    for (size in listOf(0, 262_144, 262_145)) same(readAll(ByteArrayInputStream(bytes, 0, size), 700_000).size, size)
    val refused = runCatching { readAll(ByteArrayInputStream(bytes), 699_999) }.exceptionOrNull()
    same((refused as Refused).reason, Refused.Reason.TOO_LARGE)
}

private fun photoSizes() {
    same(fit(4000, 3000, 1600), 1600 to 1200)
    same(fit(3000, 4000, 1600), 1200 to 1600)
    same(fit(800, 600, 1600), 800 to 600)
    same(fit(100_000, 3, 1600), 1600 to 1)
    same(listOf(1600, 3199, 3200, 6400, 12_000).map { sampleSize(it, 10, 1600) }, listOf(1, 1, 2, 4, 4))
    // Where the picture's top left corner (-1, -1; y goes down) comes to lie; EXIF's own table read the other way round.
    val corners = (1..8).map { orientation ->
        val turn = turnFor(orientation)
        var (x, y) = (if (turn.mirrored) 1 else -1) to -1
        repeat(turn.degrees / 90) { x = -y.also { y = x } }
        x to y
    }
    same(corners, listOf(-1 to -1, 1 to -1, 1 to 1, -1 to 1, -1 to -1, 1 to -1, 1 to 1, -1 to 1))
}

private fun emptying() {
    val place = Files.createTempDirectory("media-test").toFile()
    val outside = File(place, "gallery").apply { mkdirs() }
    val original = File(outside, "photo.jpg").apply { writeText("original") }
    val cache = File(place, "cache").apply { mkdirs() }
    File(cache, "a/b").mkdirs()
    File(cache, "a/b/CAP1.jpg").writeText("x")
    File(cache, "c.tmp").writeText("x")
    // Needs a right that not every computer gives.
    val linked = runCatching { Files.createSymbolicLink(File(cache, "link").toPath(), outside.toPath()) }.isSuccess
    empty(cache)
    check(cache.isDirectory && cache.list()!!.isEmpty()) { "not empty" }
    same(original.readText(), "original")
    println("    with a link: $linked")
    original.delete()
    outside.delete()
    cache.delete()
    place.delete()
}
