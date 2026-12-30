package ir.dental.mobile.ui

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.media.Image
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.util.Size
import android.view.Surface
import android.view.TextureView
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.nio.ByteBuffer

/** One picture of the camera as Android's old cameras gave it, to be turned clockwise by [degrees]. */
class Frame(val nv21: ByteArray, val width: Int, val height: Int, val degrees: Int)

/**
 * The live picture of the camera on the back. Its frames only ever are in memory: nothing is saved. [covers]: it fills the view
 * and is cut off at its sides; otherwise all of it shows.
 */
@SuppressLint("ViewConstructor", "MissingPermission") // The controller asks for the permission before this is on screen.
class LiveCamera(
    context: Context,
    private val covers: Boolean,
    private val longest: Int,
    /** On a thread of its own. The image is closed after it. */
    private val onFrame: (Image, degrees: Int) -> Unit,
    /** On the main thread. No camera, taken by another app, or refused by Android. */
    private val onFailed: () -> Unit,
    /** On the main thread: the picture runs. */
    private val onOpen: () -> Unit = {},
) : TextureView(context), TextureView.SurfaceTextureListener {
    private val manager = context.getSystemService(CameraManager::class.java)
    private val thread = HandlerThread("camera")
    private lateinit var handler: Handler
    private var camera: CameraDevice? = null
    private var reader: ImageReader? = null
    private var size = Size(1, 1)
    private var sensor = 0
    private var isClosed = false

    init {
        isOpaque = false
        surfaceTextureListener = this
    }

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) {
        try {
            open(texture)
        } catch (_: Exception) {
            fail()
        }
    }

    private fun fail() {
        post {
            if (isClosed) return@post
            close()
            onFailed()
        }
    }

    private fun open(texture: SurfaceTexture) {
        fun look(id: String, key: CameraCharacteristics.Key<Int>) = manager.getCameraCharacteristics(id).get(key)
        val ids = manager.cameraIdList
        val id = ids.firstOrNull { look(it, CameraCharacteristics.LENS_FACING) == CameraMetadata.LENS_FACING_BACK } ?: ids.first()
        val about = manager.getCameraCharacteristics(id)
        sensor = about.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
        val sizes = checkNotNull(about.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)).getOutputSizes(ImageFormat.YUV_420_888)
        size = sizes.filter { it.width <= longest && it.height <= longest * 9 / 16 }.maxByOrNull { it.width * it.height }
            ?: sizes.minBy { it.width * it.height }
        texture.setDefaultBufferSize(size.width, size.height)
        turn()
        thread.start()
        handler = Handler(thread.looper)
        val frames = ImageReader.newInstance(size.width, size.height, ImageFormat.YUV_420_888, 2)
        reader = frames
        frames.setOnImageAvailableListener({ from ->
            try {
                from.acquireLatestImage()?.use { onFrame(it, degrees) }
            } catch (_: IllegalStateException) {
                // Closed meanwhile.
            }
        }, handler)
        val hasFocus = about.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES)
            ?.contains(CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_PICTURE) == true
        val surfaces = listOf(Surface(texture), frames.surface)
        manager.openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(device: CameraDevice) {
                camera = device
                if (isClosed) return device.close()
                try {
                    start(device, surfaces, hasFocus)
                } catch (_: Exception) {
                    fail()
                }
            }

            override fun onDisconnected(device: CameraDevice) {
                device.close()
                fail()
            }

            override fun onError(device: CameraDevice, error: Int) {
                device.close()
                fail()
            }
        }, handler)
    }

    private fun start(device: CameraDevice, surfaces: List<Surface>, hasFocus: Boolean) {
        val request = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
            surfaces.forEach(::addTarget)
            if (hasFocus) set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
        }.build()
        @Suppress("DEPRECATION") // The new way is of Android 9.
        device.createCaptureSession(surfaces, object : CameraCaptureSession.StateCallback() {
            override fun onConfigured(session: CameraCaptureSession) {
                try {
                    session.setRepeatingRequest(request, null, handler)
                    post { if (!isClosed) onOpen() }
                } catch (_: Exception) {
                    fail()
                }
            }

            override fun onConfigureFailed(session: CameraCaptureSession) = fail()
        }, handler)
    }

    /** How far the phone is turned from how it is held usually. */
    @Suppress("DEPRECATION")
    private val turned get() = (display?.rotation ?: 0) * 90

    private val degrees get() = (sensor - turned + 360) % 360

    /** Android stretches the picture over the view: back to its own shape, and upright. */
    private fun turn() {
        val wide = width.toFloat()
        val high = height.toFloat()
        if (wide == 0f || high == 0f) return
        val isAcross = sensor % 180 == 90
        val pictureWide = (if (isAcross) size.height else size.width).toFloat()
        val pictureHigh = (if (isAcross) size.width else size.height).toFloat()
        val isTurned = turned % 180 == 90
        val sides = wide / if (isTurned) pictureHigh else pictureWide
        val ends = high / if (isTurned) pictureWide else pictureHigh
        val scale = if (covers) maxOf(sides, ends) else minOf(sides, ends)
        setTransform(Matrix().apply {
            setScale(pictureWide * scale / wide, pictureHigh * scale / high, wide / 2, high / 2)
            postRotate(-turned.toFloat(), wide / 2, high / 2)
        })
    }

    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) = turn()

    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) {}

    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        close()
        return true
    }

    private fun close() {
        if (isClosed) return
        isClosed = true
        if (!thread.isAlive) return
        // After whatever still works with a frame.
        handler.post {
            camera?.close()
            reader?.close()
            thread.quitSafely()
        }
    }
}

/** The picture as [Frame] has it: the brightness, then both colours in turn. */
fun nv21(image: Image, degrees: Int): Frame {
    val width = image.width
    val height = image.height
    val bytes = ByteArray(width * height * 3 / 2)
    fun copy(plane: Image.Plane, columns: Int, rows: Int, from: Int, step: Int) {
        val source = plane.buffer
        var to = from
        for (row in 0 until rows) {
            val start = row * plane.rowStride
            for (column in 0 until columns) {
                bytes[to] = source.get(start + column * plane.pixelStride)
                to += step
            }
        }
    }
    val (light, blue, red) = image.planes
    copy(light, width, height, 0, 1)
    copy(red, width / 2, height / 2, width * height, 2)
    copy(blue, width / 2, height / 2, width * height + 1, 2)
    return Frame(bytes, width, height, degrees)
}

/** The text of a QR code anywhere in a picture. */
class QrReader {
    private val reader = QRCodeReader()
    private val hints = mapOf(
        DecodeHintType.TRY_HARDER to true,
        DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
    )
    private var light = ByteArray(0)

    fun read(image: Image): String? {
        val plane = image.planes[0]
        return read(plane.buffer, plane.rowStride, image.width, image.height)
    }

    /** [brightness] has a byte for each point, and [wide] of them in a row, of which the first [width] are the picture. */
    fun read(brightness: ByteBuffer, wide: Int, width: Int, height: Int): String? {
        if (light.size != wide * height) light = ByteArray(wide * height)
        // The last row may be shorter than the others.
        brightness.get(light, 0, minOf(brightness.remaining(), light.size))
        val picture = PlanarYUVLuminanceSource(light, wide, height, 0, 0, width, height, false)
        return try {
            reader.decode(BinaryBitmap(HybridBinarizer(picture)), hints).text
        } catch (_: ReaderException) {
            null
        } finally {
            reader.reset()
        }
    }
}
