package dev.shutterdrop.native_bridge.share

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Fast native JPEG encoder & downscaler for Guest Drop 5G delivery.
 * Turns 6–15 MB rendered PNGs or oversized full-res JPEGs into crisp ~300–500 KB (2K)
 * or 1.5–3.5 MB (4K) JPEGs on a background thread without OOMing on 61–100MP sensors,
 * while preserving safe photographic EXIF (camera/lens/exposure) and stripping GPS coordinates.
 */
object NativeImageCompressor {
    internal data class TargetDimensions(val width: Int, val height: Int)

    internal const val TAG_LENS_MODEL_STR = "LensModel"
    internal const val TAG_PHOTOGRAPHIC_SENSITIVITY_STR = "PhotographicSensitivity"

    @Suppress("DEPRECATION")
    internal val SAFE_PHOTO_EXIF_TAGS: List<String> = listOf(
        ExifInterface.TAG_MAKE,
        ExifInterface.TAG_MODEL,
        TAG_LENS_MODEL_STR,
        ExifInterface.TAG_FOCAL_LENGTH,
        ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM,
        ExifInterface.TAG_F_NUMBER,
        ExifInterface.TAG_APERTURE_VALUE,
        ExifInterface.TAG_EXPOSURE_TIME,
        ExifInterface.TAG_ISO_SPEED_RATINGS,
        TAG_PHOTOGRAPHIC_SENSITIVITY_STR,
        ExifInterface.TAG_DATETIME_ORIGINAL,
        ExifInterface.TAG_DATETIME,
        ExifInterface.TAG_WHITE_BALANCE,
        ExifInterface.TAG_EXPOSURE_BIAS_VALUE,
    )

    internal val GPS_EXIF_TAGS: List<String> = listOf(
        ExifInterface.TAG_GPS_LATITUDE,
        ExifInterface.TAG_GPS_LATITUDE_REF,
        ExifInterface.TAG_GPS_LONGITUDE,
        ExifInterface.TAG_GPS_LONGITUDE_REF,
        ExifInterface.TAG_GPS_ALTITUDE,
        ExifInterface.TAG_GPS_ALTITUDE_REF,
        ExifInterface.TAG_GPS_TIMESTAMP,
        ExifInterface.TAG_GPS_DATESTAMP,
        ExifInterface.TAG_GPS_PROCESSING_METHOD,
        ExifInterface.TAG_GPS_AREA_INFORMATION,
        ExifInterface.TAG_GPS_SPEED,
        ExifInterface.TAG_GPS_SPEED_REF,
        ExifInterface.TAG_GPS_IMG_DIRECTION,
        ExifInterface.TAG_GPS_IMG_DIRECTION_REF,
        ExifInterface.TAG_GPS_DEST_LATITUDE,
        ExifInterface.TAG_GPS_DEST_LATITUDE_REF,
        ExifInterface.TAG_GPS_DEST_LONGITUDE,
        ExifInterface.TAG_GPS_DEST_LONGITUDE_REF,
    )

    internal fun filterSafeExifMap(sourceTags: Map<String, String?>): Map<String, String> {
        val allowed = SAFE_PHOTO_EXIF_TAGS.toSet()
        val result = linkedMapOf<String, String>()
        for ((k, v) in sourceTags) {
            if (k in allowed && !v.isNullOrBlank()) {
                result[k] = v
            }
        }
        return result
    }

    internal fun hasAnyGpsTag(sourceTags: Map<String, String?>): Boolean {
        val gpsSet = GPS_EXIF_TAGS.toSet()
        return sourceTags.any { (k, v) -> k in gpsSet && !v.isNullOrBlank() }
    }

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
        stripGps: Boolean = true,
        preserveSafeExif: Boolean = true,
        scratchDir: File? = null,
    ): ByteArray? {
        if (sourceBytes.isEmpty()) return null
        val clampedMaxEdge = maxEdge.coerceIn(320, 8192)
        val clampedQuality = quality.coerceIn(50, 96)

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(sourceBytes, 0, sourceBytes.size, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0) return null

        val isSourceJpeg = bounds.outMimeType.equals("image/jpeg", ignoreCase = true)
        var orientation = ExifInterface.ORIENTATION_NORMAL
        var sourceSafeExif: Map<String, String> = emptyMap()
        var sourceHasGps = false

        if (isSourceJpeg) {
            try {
                val srcExif = ExifInterface(ByteArrayInputStream(sourceBytes))
                orientation = srcExif.getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
                if (preserveSafeExif) {
                    val extracted = linkedMapOf<String, String?>()
                    for (tag in SAFE_PHOTO_EXIF_TAGS) {
                        extracted[tag] = srcExif.getAttribute(tag)
                    }
                    sourceSafeExif = filterSafeExifMap(extracted)
                }
                if (stripGps) {
                    sourceHasGps = GPS_EXIF_TAGS.any { tag ->
                        !srcExif.getAttribute(tag).isNullOrBlank()
                    }
                }
            } catch (_: Exception) {
                orientation = ExifInterface.ORIENTATION_NORMAL
            }
        }

        if (shouldKeepOriginalJpeg(
                mimeType = bounds.outMimeType,
                width = rawW,
                height = rawH,
                byteCount = sourceBytes.size,
                maxEdge = clampedMaxEdge,
                skipReencodeMaxBytes = skipReencodeMaxBytes,
            )
        ) {
            if (stripGps && sourceHasGps && scratchDir != null) {
                val stripped = stripGpsFromJpegBytesLossless(sourceBytes, scratchDir)
                if (stripped != null) return stripped
            }
            return sourceBytes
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
            val jpegBytes = out.toByteArray()
            if (preserveSafeExif && sourceSafeExif.isNotEmpty() && scratchDir != null) {
                val withExif = writeSafeExifToJpegBytes(jpegBytes, sourceSafeExif, scratchDir)
                if (withExif != null) return withExif
            }
            return jpegBytes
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

    fun encodeJpegFile(
        inputPath: String,
        outputPath: String,
        maxEdge: Int = 2048,
        quality: Int = 88,
        skipReencodeMaxBytes: Int = 550 * 1024,
        stripGps: Boolean = true,
        preserveSafeExif: Boolean = true,
    ): Boolean {
        val inFile = File(inputPath)
        if (!inFile.exists() || !inFile.isFile) return false
        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()

        val clampedMaxEdge = maxEdge.coerceIn(320, 8192)
        val clampedQuality = quality.coerceIn(50, 96)

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(inputPath, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0) return false

        val isSourceJpeg = bounds.outMimeType.equals("image/jpeg", ignoreCase = true)
        var orientation = ExifInterface.ORIENTATION_NORMAL
        var sourceSafeExif: Map<String, String> = emptyMap()
        var sourceHasGps = false

        if (isSourceJpeg) {
            try {
                val srcExif = ExifInterface(inputPath)
                orientation = srcExif.getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
                if (preserveSafeExif) {
                    val extracted = linkedMapOf<String, String?>()
                    for (tag in SAFE_PHOTO_EXIF_TAGS) {
                        extracted[tag] = srcExif.getAttribute(tag)
                    }
                    sourceSafeExif = filterSafeExifMap(extracted)
                }
                if (stripGps) {
                    sourceHasGps = GPS_EXIF_TAGS.any { tag ->
                        !srcExif.getAttribute(tag).isNullOrBlank()
                    }
                }
            } catch (_: Exception) {
                orientation = ExifInterface.ORIENTATION_NORMAL
            }
        }

        if (shouldKeepOriginalJpeg(
                mimeType = bounds.outMimeType,
                width = rawW,
                height = rawH,
                byteCount = inFile.length().coerceAtMost(Int.MAX_VALUE.toLong()).toInt(),
                maxEdge = clampedMaxEdge,
                skipReencodeMaxBytes = skipReencodeMaxBytes,
            )
        ) {
            try {
                if (inFile.canonicalPath != outFile.canonicalPath) {
                    inFile.copyTo(outFile, overwrite = true)
                }
                if (stripGps && sourceHasGps) {
                    stripGpsAttributesInPlace(outFile)
                }
                return true
            } catch (_: Exception) {
                return false
            }
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = computeInSampleSize(rawW, rawH, clampedMaxEdge)
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeFile(inputPath, decodeOpts) ?: return false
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

            FileOutputStream(outFile).use { fos ->
                if (!finalBitmap.compress(Bitmap.CompressFormat.JPEG, clampedQuality, fos)) {
                    return false
                }
                fos.flush()
            }
            if (preserveSafeExif && sourceSafeExif.isNotEmpty()) {
                writeSafeExifInPlace(outFile, sourceSafeExif)
            }
            return true
        } catch (_: OutOfMemoryError) {
            return false
        } catch (_: Exception) {
            return false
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

    private fun stripGpsAttributesInPlace(file: File) {
        try {
            val exif = ExifInterface(file.absolutePath)
            for (tag in GPS_EXIF_TAGS) {
                exif.setAttribute(tag, null)
            }
            exif.saveAttributes()
        } catch (_: Exception) {
        }
    }

    private fun writeSafeExifInPlace(file: File, safeTags: Map<String, String>) {
        try {
            val exif = ExifInterface(file.absolutePath)
            for ((k, v) in safeTags) {
                exif.setAttribute(k, v)
            }
            exif.setAttribute(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL.toString(),
            )
            exif.saveAttributes()
        } catch (_: Exception) {
        }
    }

    private fun stripGpsFromJpegBytesLossless(sourceBytes: ByteArray, scratchDir: File): ByteArray? {
        var tmp: File? = null
        return try {
            scratchDir.mkdirs()
            tmp = File.createTempFile("sd_strip_gps_", ".jpg", scratchDir)
            tmp.writeBytes(sourceBytes)
            stripGpsAttributesInPlace(tmp)
            tmp.readBytes()
        } catch (_: Exception) {
            null
        } finally {
            tmp?.delete()
        }
    }

    /**
     * Stamps basic photographic APP1 EXIF (`DateTimeOriginal`, `DateTime`, `Make`,
     * `Model`) in-place onto a saved JPEG file (e.g., Nikon `0x90C4` 2K preview
     * streams which omit APP1) so gallery apps & social platforms sort chronologically.
     */
    fun stampBasicExif(
        filePath: String,
        dateTimeOriginal: String? = null,
        make: String? = null,
        model: String? = null,
    ): Boolean {
        val file = File(filePath)
        if (!file.exists() || !file.isFile) return false
        return try {
            val exif = ExifInterface(file.absolutePath)
            val dt = dateTimeOriginal?.trim().orEmpty()
            if (dt.isNotEmpty()) {
                if (exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL).isNullOrBlank()) {
                    exif.setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, dt)
                }
                if (exif.getAttribute(ExifInterface.TAG_DATETIME).isNullOrBlank()) {
                    exif.setAttribute(ExifInterface.TAG_DATETIME, dt)
                }
            }
            val cleanMake = make?.trim().orEmpty()
            if (cleanMake.isNotEmpty() && exif.getAttribute(ExifInterface.TAG_MAKE).isNullOrBlank()) {
                exif.setAttribute(ExifInterface.TAG_MAKE, cleanMake)
            }
            val cleanModel = model?.trim().orEmpty()
            if (cleanModel.isNotEmpty() && exif.getAttribute(ExifInterface.TAG_MODEL).isNullOrBlank()) {
                exif.setAttribute(ExifInterface.TAG_MODEL, cleanModel)
            }
            exif.saveAttributes()
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun writeSafeExifToJpegBytes(
        jpegBytes: ByteArray,
        safeTags: Map<String, String>,
        scratchDir: File,
    ): ByteArray? {
        var tmp: File? = null
        return try {
            scratchDir.mkdirs()
            tmp = File.createTempFile("sd_exif_", ".jpg", scratchDir)
            tmp.writeBytes(jpegBytes)
            writeSafeExifInPlace(tmp, safeTags)
            tmp.readBytes()
        } catch (_: Exception) {
            null
        } finally {
            tmp?.delete()
        }
    }
}
