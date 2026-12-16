package dev.shutterdrop.native_bridge.share

import android.media.ExifInterface
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeImageCompressorTest {
    @Test
    fun keepOriginalJpegOnlyWhenSmallEnoughAndWithinEdgeLimit() {
        assertTrue(
            NativeImageCompressor.shouldKeepOriginalJpeg(
                mimeType = "image/jpeg",
                width = 1620,
                height = 1080,
                byteCount = 320 * 1024,
                maxEdge = 2048,
                skipReencodeMaxBytes = 550 * 1024,
            ),
        )
        assertFalse(
            NativeImageCompressor.shouldKeepOriginalJpeg(
                mimeType = "image/png",
                width = 1620,
                height = 1080,
                byteCount = 200 * 1024,
                maxEdge = 2048,
                skipReencodeMaxBytes = 550 * 1024,
            ),
        )
        assertFalse(
            NativeImageCompressor.shouldKeepOriginalJpeg(
                mimeType = "image/jpeg",
                width = 1920,
                height = 1280,
                byteCount = 2 * 1024 * 1024,
                maxEdge = 2048,
                skipReencodeMaxBytes = 550 * 1024,
            ),
        )
        assertFalse(
            NativeImageCompressor.shouldKeepOriginalJpeg(
                mimeType = "image/jpeg",
                width = 6048,
                height = 4024,
                byteCount = 400 * 1024,
                maxEdge = 2048,
                skipReencodeMaxBytes = 550 * 1024,
            ),
        )
    }

    @Test
    fun computeInSampleSizeSelectsSafePowerOfTwo() {
        assertEquals(1, NativeImageCompressor.computeInSampleSize(1620, 1080, 2048))
        assertEquals(2, NativeImageCompressor.computeInSampleSize(6048, 4024, 2048))
        assertEquals(4, NativeImageCompressor.computeInSampleSize(8256, 5504, 2048))
    }

    @Test
    fun computeTargetSizePreservesAspectRatio() {
        val landscape = NativeImageCompressor.computeTargetSize(6000, 4000, 2048)
        assertEquals(2048, landscape.width)
        assertEquals(1365, landscape.height)

        val portrait = NativeImageCompressor.computeTargetSize(4000, 6000, 2048)
        assertEquals(1365, portrait.width)
        assertEquals(2048, portrait.height)

        val small = NativeImageCompressor.computeTargetSize(1620, 1080, 2048)
        assertEquals(1620, small.width)
        assertEquals(1080, small.height)
    }

    @Test
    fun exifOrientationMapsRotationAndFlips() {
        assertEquals(0f, NativeImageCompressor.rotationDegreesForExifOrientation(ExifInterface.ORIENTATION_NORMAL), 0.01f)
        assertEquals(90f, NativeImageCompressor.rotationDegreesForExifOrientation(ExifInterface.ORIENTATION_ROTATE_90), 0.01f)
        assertEquals(180f, NativeImageCompressor.rotationDegreesForExifOrientation(ExifInterface.ORIENTATION_ROTATE_180), 0.01f)
        assertEquals(270f, NativeImageCompressor.rotationDegreesForExifOrientation(ExifInterface.ORIENTATION_ROTATE_270), 0.01f)
        assertTrue(NativeImageCompressor.needsHorizontalFlipForExifOrientation(ExifInterface.ORIENTATION_FLIP_HORIZONTAL))
        assertFalse(NativeImageCompressor.needsHorizontalFlipForExifOrientation(ExifInterface.ORIENTATION_ROTATE_90))
        assertTrue(NativeImageCompressor.needsVerticalFlipForExifOrientation(ExifInterface.ORIENTATION_FLIP_VERTICAL))
    }

    @Test
    fun safeExifFilterPreservesCameraMetadataAndExcludesGpsTags() {
        val raw = mapOf(
            ExifInterface.TAG_MAKE to "NIKON CORPORATION",
            ExifInterface.TAG_MODEL to "NIKON Z 5",
            NativeImageCompressor.TAG_LENS_MODEL_STR to "NIKKOR Z 50mm f/1.8 S",
            ExifInterface.TAG_F_NUMBER to "1.8",
            ExifInterface.TAG_GPS_LATITUDE to "39/1,54/1,15/1",
            ExifInterface.TAG_GPS_LONGITUDE to "116/1,24/1,27/1",
            ExifInterface.TAG_DATETIME_ORIGINAL to "2026:12:09 10:15:00",
        )
        assertTrue(NativeImageCompressor.hasAnyGpsTag(raw))
        val safe = NativeImageCompressor.filterSafeExifMap(raw)
        assertEquals("NIKON Z 5", safe[ExifInterface.TAG_MODEL])
        assertEquals("NIKKOR Z 50mm f/1.8 S", safe[NativeImageCompressor.TAG_LENS_MODEL_STR])
        assertFalse(safe.containsKey(ExifInterface.TAG_GPS_LATITUDE))
        assertFalse(safe.containsKey(ExifInterface.TAG_GPS_LONGITUDE))
        assertFalse(NativeImageCompressor.hasAnyGpsTag(safe))
    }

    @Test
    fun parseExifHelpersFormatFocalLengthRationalAndAndroidCompatDecimals() {
        assertEquals("50/1", NativeImageCompressor.parseFocalLengthRational("50mm"))
        assertEquals("245/10", NativeImageCompressor.parseFocalLengthRational("24.5 mm"))
        assertEquals("500/10", NativeImageCompressor.parseFocalLengthRational("500/10"))
        assertEquals(null, NativeImageCompressor.parseFocalLengthRational("0mm"))

        assertEquals("1.8", NativeImageCompressor.parseApertureDecimal("f/1.8"))
        assertEquals("2", NativeImageCompressor.parseApertureDecimal("F/2"))
        assertEquals("2.8", NativeImageCompressor.parseApertureDecimal("28/10"))
        assertEquals("2.8", NativeImageCompressor.parseApertureDecimal("2.8"))
        assertEquals(null, NativeImageCompressor.parseApertureDecimal("invalid"))

        assertEquals("0.001", NativeImageCompressor.parseExposureTimeDecimal("1/1000s"))
        assertEquals("0.000625", NativeImageCompressor.parseExposureTimeDecimal("1/1600s"))
        assertEquals("0.008", NativeImageCompressor.parseExposureTimeDecimal("1/125"))
        assertEquals("0.5", NativeImageCompressor.parseExposureTimeDecimal("0.5s"))
        assertEquals("2", NativeImageCompressor.parseExposureTimeDecimal("2\""))
        // Sub-1/10000s shutter speeds clamp to 0.0001 so AOSP (long)(d * 10000L) never yields 0/10000
        assertEquals("0.0001", NativeImageCompressor.parseExposureTimeDecimal("1/16000s"))
    }

    @Suppress("DEPRECATION")
    @Test
    fun buildStampExifTagsPopulatesLensExposureAndSensitivityTags() {
        val tags = NativeImageCompressor.buildStampExifTags(
            dateTimeOriginal = "2026:12:12 19:31:02",
            make = "NIKON CORPORATION",
            model = "NIKON Z 5",
            lensModel = "NIKKOR Z 50mm f/1.8 S",
            focalLength = "50mm",
            aperture = "f/1.8",
            shutterSpeed = "1/1600s",
            iso = 102400,
        )
        assertEquals("2026:12:12 19:31:02", tags[ExifInterface.TAG_DATETIME_ORIGINAL])
        assertEquals("2026:12:12 19:31:02", tags[ExifInterface.TAG_DATETIME])
        assertEquals("NIKON CORPORATION", tags[ExifInterface.TAG_MAKE])
        assertEquals("NIKON Z 5", tags[ExifInterface.TAG_MODEL])
        assertEquals("NIKKOR Z 50mm f/1.8 S", tags[NativeImageCompressor.TAG_LENS_MODEL_STR])
        assertEquals("50/1", tags[ExifInterface.TAG_FOCAL_LENGTH])
        assertEquals("1.8", tags[ExifInterface.TAG_F_NUMBER])
        assertEquals("0.000625", tags[ExifInterface.TAG_EXPOSURE_TIME])
        // Verify android.media.ExifInterface sTagSetForCompatibility Double.parseDouble compatibility
        assertEquals(1.8, tags[ExifInterface.TAG_F_NUMBER]!!.toDouble(), 1e-6)
        assertEquals(0.000625, tags[ExifInterface.TAG_EXPOSURE_TIME]!!.toDouble(), 1e-9)
        assertEquals("102400", tags[NativeImageCompressor.TAG_PHOTOGRAPHIC_SENSITIVITY_STR])
        assertEquals("65535", tags[ExifInterface.TAG_ISO_SPEED_RATINGS])
    }
}
