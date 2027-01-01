package ir.dental.mobile.ui

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SoundViewsTest {
    @Test
    fun `a voice is seen, a silent room is not`() {
        for (silent in listOf(0.0, 0.001, 0.005)) assertEquals(0f, loudness(silent), 0f)
        assertTrue(loudness(0.05) in 0.4f..0.6f)
        assertTrue(loudness(0.2) in 0.7f..0.9f)
        for (loud in listOf(0.6, 1.0)) assertEquals(1f, loudness(loud), 0f)
    }

    private fun wav(vararg samples: Int) =
        ByteArray(44) + samples.flatMap { listOf(it.toByte(), (it shr 8).toByte()) }.toByteArray()

    @Test
    fun `a whole sound is as high as its loudest part`() {
        assertArrayEquals(floatArrayOf(0f, 1f, 0.616f), waveform(wav(0, 0, 8000, -8000, 4000, -4000), 3), 0.001f)
        // Noise is not drawn as if it were a voice.
        assertTrue(waveform(wav(30, -30, 30, -30), 2).all { it < 0.3f })
        // More parts than samples, and no sound at all.
        assertEquals(5, waveform(wav(1000, 1000), 5).size)
        assertArrayEquals(FloatArray(3), waveform(wav(), 3), 0f)
        assertEquals(0, waveform(wav(1000), 0).size)
    }
}
