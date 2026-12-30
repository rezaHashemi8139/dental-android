package ir.dental.mobile.ui

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.nio.ByteBuffer
import java.util.Random
import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.*
import org.junit.Test

/** What the scanner gets from Android's cameras: only the brightness, in rows with something behind them. */
class QrReaderTest {
    private val code = "DQR1.${"0123456789abcdef".repeat(2)}.${"fedcba9876543210".repeat(2)}"

    /** [code] on a grey screen, turned by [degrees], with the noise of a camera. The last row ends with the picture. */
    private fun picture(degrees: Double, side: Int = 460, width: Int = 1280, height: Int = 720, wide: Int = 1344): ByteBuffer {
        val matrix = QRCodeWriter().encode(code, BarcodeFormat.QR_CODE, 0, 0)
        val random = Random(1)
        val bytes = ByteArray(wide * (height - 1) + width) { 0x55 }
        val angle = Math.toRadians(degrees)
        for (y in 0 until height) for (x in 0 until width) {
            val right = x - width / 2.0
            val down = y - height / 2.0
            val column = ((right * cos(angle) + down * sin(angle)) / side + 0.5) * matrix.width
            val row = ((down * cos(angle) - right * sin(angle)) / side + 0.5) * matrix.height
            val isInside = column >= 0 && row >= 0 && column < matrix.width && row < matrix.height
            val light = if (!isInside) 120 else if (matrix[column.toInt(), row.toInt()]) 50 else 200
            bytes[y * wide + x] = (light + random.nextInt(41) - 20).toByte()
        }
        return ByteBuffer.wrap(bytes)
    }

    @Test
    fun `it reads a code however the phone is held`() {
        val reader = QrReader()
        for (degrees in listOf(0.0, 90.0, 180.0, 270.0, 12.0, 45.0)) {
            assertEquals("$degrees", code, reader.read(picture(degrees), 1344, 1280, 720))
        }
        assertEquals(code, reader.read(picture(90.0, side = 230), 1344, 1280, 720))
    }

    @Test
    fun `it finds nothing where no code is`() {
        val random = Random(2)
        val noise = ByteArray(1280 * 720) { random.nextInt(256).toByte() }
        assertNull(QrReader().read(ByteBuffer.wrap(noise), 1280, 1280, 720))
        assertNull(QrReader().read(ByteBuffer.wrap(ByteArray(1280 * 720)), 1280, 1280, 720))
    }
}
