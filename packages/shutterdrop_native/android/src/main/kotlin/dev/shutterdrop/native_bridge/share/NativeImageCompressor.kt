package dev.shutterdrop.native_bridge.share

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Fast native JPEG encoder & downscaler for Guest Drop 5G delivery.
 * Turns 6–15 MB rendered PNGs or oversized full-res JPEGs into crisp ~300–500 KB
 * JPEGs in ~20–40ms on a background thread without OOMing on 45MP sensors.
 */
object NativeImageCompressor {
    internal data class TargetDimensions(val width: Int, val height: Int)

    internal fun shouldKeepOriginalJpeg(
        mimeType: String?,
        width: Int,
        height: Int,
        byteCount: Int,
        maxEdge: Int,
        skipReencodeMaxBytes: Int,
    ): Boolean {
        if (skipReencodeMaxBytes <= 0) return false
        if (!mimeType.equals("image/jpeg", ignoreCase = true)) return false
        if (width <= 0 || height <= 0) return false
        val longest = max(width, height)
        return longest <= maxEdge && byteCount <= skipReencodeMaxBytes
    }

    internal fun computeInSampleSize(
        width: Int,
        height: Int,
        maxEdge: Int,
    ): Int {
        if (width <= 0 || height <= 0 || maxEdge <= 0) return 1
        var sample = 1
        val longest = max(width, height)
        while ((longest / (sample * 2)) >= maxEdge) {
            sample *= 2
        }
        return sample
    }

    internal fun computeTargetSize(
        width: Int,
        height: Int,
        maxEdge: Int,
    ): TargetDimensions {
        if (width <= 0 || height <= 0 || maxEdge <= 0) {
            return TargetDimensions(width.coerceAtLeast(1), height.coerceAtLeast(1))
        }
        val longest = max(width, height)
        if (longest <= maxEdge) {
            return TargetDimensions(width, height)
        }
        val scale = maxEdge.toDouble() / longest.toDouble()
        val outW = (width * scale).roundToInt().coerceAtLeast(1)
        val outH = (height * scale).roundToInt().coerceAtLeast(1)
        return TargetDimensions(outW, outH)
    }

    internal fun rotationDegreesForExifOrientation(orientation: Int): Float = when (orientation) {
        ExifInterface.ORIENTATION_ROTATE_90,
        ExifInterface.ORIENTATION_TRANSPOSE,
        -> 90f
        ExifInterface.ORIENTATION_ROTATE_180 -> 180f
        ExifInterface.ORIENTATION_ROTATE_270,
        ExifInterface.ORIENTATION_TRANSVERSE,
        -> 270f
        else -> 0f
    }

    internal fun needsHorizontalFlipForExifOrientation(orientation: Int): Boolean = when (orientation) {
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL,
        ExifInterface.ORIENTATION_TRANSPOSE,
        ExifInterface.ORIENTATION_TRANSVERSE,
        -> true
        else -> false
    }

    internal fun needsVerticalFlipForExifOrientation(orientation: Int): Boolean =
        orientation == ExifInterface.ORIENTATION_FLIP_VERTICAL

    fun encodeJpeg(
        sourceBytes: ByteArray,
        maxEdge: Int = 2048,
        quality: Int = 88,
        skipReencodeMaxBytes: Int = 550 * 1024,
    ): ByteArray? {
        if (sourceBytes.isEmpty()) return null
        val clampedMaxEdge = maxEdge.coerceIn(320, 8192)
        val clampedQuality = quality.coerceIn(50, 96)

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(sourceBytes, 0, sourceBytes.size, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0) return null

        if (shouldKeepOriginalJpeg(
                mimeType = bounds.outMimeType,
                width = rawW,
                height = rawH,
                byteCount = sourceBytes.size,
                maxEdge = clampedMaxEdge,
                skipReencodeMaxBytes = skipReencodeMaxBytes,
            )
        ) {
            return sourceBytes
        }

        val orientation = if (bounds.outMimeType.equals("image/jpeg", ignoreCase = true)) {
            try {
                ExifInterface(ByteArrayInputStream(sourceBytes)).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            } catch (_: Exception) {
                ExifInterface.ORIENTATION_NORMAL
            }
        } else {
            ExifInterface.ORIENTATION_NORMAL
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = computeInSampleSize(rawW, rawH, clampedMaxEdge)
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeByteArray(sourceBytes, 0, sourceBytes.size, decodeOpts)
            ?: return null

        var scaled: Bitmap? = null
        var oriented: Bitmap? = null
        try {
            val target = computeTargetSize(decoded.width, decoded.height, clampedMaxEdge)
            val working = if (target.width != decoded.width || target.height != decoded.height) {
                Bitmap.createScaledBitmap(decoded, target.width, target.height, true).also {
                    scaled = it
                }
            } else {
                decoded
            }

            val degrees = rotationDegreesForExifOrientation(orientation)
            val flipH = needsHorizontalFlipForExifOrientation(orientation)
            val flipV = needsVerticalFlipForExifOrientation(orientation)
            val finalBitmap = if (degrees != 0f || flipH || flipV) {
                val matrix = Matrix()
                if (flipH || flipV) {
                    matrix.postScale(if (flipH) -1f else 1f, if (flipV) -1f else 1f)
                }
                if (degrees != 0f) {
                    matrix.postRotate(degrees)
                }
                Bitmap.createBitmap(
                    working,
                    0,
                    0,
                    working.width,
                    working.height,
                    matrix,
                    true,
                ).also { oriented = it }
            } else {
                working
            }

            val out = ByteArrayOutputStream(minOf(sourceBytes.size, 512 * 1024).coerceAtLeast(32 * 1024))
            val ok = finalBitmap.compress(Bitmap.CompressFormat.JPEG, clampedQuality, out)
            if (!ok) return null
            return out.toByteArray()
        } catch (_: OutOfMemoryError) {
            return null
        } finally {
            val orientedRef = oriented
            val scaledRef = scaled
            if (orientedRef != null && orientedRef !== scaledRef && orientedRef !== decoded) {
                orientedRef.recycle()
            }
            if (scaledRef != null && scaledRef !== decoded) {
                scaledRef.recycle()
            }
            decoded.recycle()
        }
    }
}
