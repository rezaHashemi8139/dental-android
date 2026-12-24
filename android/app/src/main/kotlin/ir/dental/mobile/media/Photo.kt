package ir.dental.mobile.media

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.PorterDuff
import android.graphics.Rect
import android.graphics.YuvImage
import android.media.ExifInterface
import android.os.Build
import androidx.annotation.RequiresApi
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import kotlin.math.roundToInt

/**
 * A picked photo as it goes to the computer (FR-25): upright, at most 1,600 pixels long, a JPEG written anew, so nothing
 * of the original's EXIF or location is in it.
 */
fun photoFrom(original: ByteArray) = jpegOf {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) decode(original) else decodeOld(original, turnOf(original))
}

/**
 * One frame of the camera's live picture ([nv21]), turned clockwise by [degrees]: so no picture is ever written to the
 * phone's storage, as the camera's own way would (FR-25).
 */
fun photoFromFrame(nv21: ByteArray, width: Int, height: Int, degrees: Int) = jpegOf {
    val frame = WipedStream().use {
        if (!YuvImage(nv21, ImageFormat.NV21, width, height, null).compressToJpeg(Rect(0, 0, width, height), FRAME_QUALITY, it)) {
            throw Refused(Refused.Reason.UNREADABLE)
        }
        it.toByteArray()
    }
    try { decodeOld(frame, Turn(degrees, false)) } finally { frame.fill(0) }
}

private fun jpegOf(decode: () -> Bitmap): ByteArray {
    var bitmap: Bitmap? = null
    try {
        bitmap = decode()
        // An Ultra HDR photo would be written with XMP and a second picture, which the computer refuses.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) bitmap.gainmap = null
        for (quality in QUALITIES) {
            val jpeg = WipedStream().use {
                bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it)
                it.toByteArray()
            }
            if (jpeg.size in 1..MAX_PHOTO_BYTES) return jpeg
            jpeg.fill(0)
        }
        throw Refused(Refused.Reason.TOO_LARGE)
    } catch (refused: Refused) {
        throw refused
    } catch (_: Exception) {
        throw Refused(Refused.Reason.UNREADABLE)
    } catch (_: OutOfMemoryError) {
        throw Refused(Refused.Reason.TOO_LARGE)
    } finally {
        bitmap?.wipe()
    }
}

/** Android turns the photo upright by itself, HEIC included. */
@RequiresApi(Build.VERSION_CODES.P)
private fun decode(original: ByteArray): Bitmap =
    ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(original))) { decoder, info, _ ->
        val (width, height) = fit(info.size.width, info.size.height, MAX_SIDE)
        decoder.setTargetSize(width, height)
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        decoder.isMutableRequired = true
        decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
        // A JPEG has no transparency: white below it, as on paper.
        decoder.setPostProcessor { canvas ->
            canvas.drawColor(Color.WHITE, PorterDuff.Mode.DST_OVER)
            PixelFormat.OPAQUE
        }
    }

/** For Android 8, which has no ImageDecoder, and where the turn is known. */
private fun decodeOld(original: ByteArray, turn: Turn): Bitmap {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(original, 0, original.size, options)
    if (options.outWidth <= 0 || options.outHeight <= 0) throw Refused(Refused.Reason.UNREADABLE)
    options.inJustDecodeBounds = false
    options.inSampleSize = sampleSize(options.outWidth, options.outHeight, MAX_SIDE)
    options.inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
    options.inMutable = true
    val decoded = BitmapFactory.decodeByteArray(original, 0, original.size, options) ?: throw Refused(Refused.Reason.UNREADABLE)
    try {
        val (width, height) = fit(decoded.width, decoded.height, MAX_SIDE)
        val matrix = Matrix().apply {
            postTranslate(-decoded.width / 2f, -decoded.height / 2f)
            postScale(width.toFloat() / decoded.width * if (turn.mirrored) -1 else 1, height.toFloat() / decoded.height)
            postRotate(turn.degrees.toFloat())
        }
        val lies = turn.degrees % 180 != 0
        val upright = if (lies) Bitmap.createBitmap(height, width, Bitmap.Config.ARGB_8888) else Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        matrix.postTranslate(upright.width / 2f, upright.height / 2f)
        Canvas(upright).apply {
            drawColor(Color.WHITE)
            drawBitmap(decoded, matrix, Paint(Paint.FILTER_BITMAP_FLAG))
        }
        return upright
    } finally {
        decoded.wipe()
    }
}

private fun turnOf(original: ByteArray): Turn {
    // A photo without readable EXIF lies as it is.
    val orientation = runCatching { ExifInterface(ByteArrayInputStream(original)).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) }
    return turnFor(orientation.getOrDefault(1))
}

private fun Bitmap.wipe() {
    if (isMutable) eraseColor(Color.TRANSPARENT)
    recycle()
}

private class WipedStream : ByteArrayOutputStream(512 * 1024) {
    override fun close() = buf.fill(0)
}

/** As picked: larger ones do not fit beside their pixels in the memory of a small phone. */
const val MAX_PICKED_PHOTO_BYTES = 32 * 1024 * 1024
private const val MAX_PHOTO_BYTES = 2 * 1024 * 1024
private const val MAX_SIDE = 1600

/** High, as the photo is compressed again. */
private const val FRAME_QUALITY = 95
private val QUALITIES = listOf(85, 70, 50)
