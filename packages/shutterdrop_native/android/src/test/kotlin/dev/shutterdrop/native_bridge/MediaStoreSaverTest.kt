package dev.shutterdrop.native_bridge

import dev.shutterdrop.native_bridge.storage.MediaStoreSaver
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files

class MediaStoreSaverTest {

    @Test
    fun `classifies all supported multi-brand RAW formats and routes them to Download album`() {
        val rawFiles = listOf(
            "DSC_0001.NEF" to "image/x-nikon-nef",
            "DSC_0002.NRW" to "image/x-nikon-nrw",
            "DSC00003.ARW" to "image/x-sony-arw",
            "DSC00004.SRF" to "image/x-sony-srf",
            "DSC00005.SR2" to "image/x-sony-sr2",
            "IMG_0006.CR3" to "image/x-canon-cr3",
            "IMG_0007.CR2" to "image/x-canon-cr2",
            "IMG_0008.CRW" to "image/x-canon-crw",
            "DSCF0009.RAF" to "image/x-fuji-raf",
            "B0000010.3FR" to "application/octet-stream",
            "B0000011.FFF" to "application/octet-stream",
            "L1000012.DNG" to "image/x-adobe-dng",
            "P1000013.RW2" to "image/x-panasonic-rw2",
            "P1000014.ORF" to "image/x-olympus-orf",
            "IMGP0015.PEF" to "image/x-pentax-pef",
            "L1000016.RWL" to "image/x-leica-rwl",
            "SAM_0017.SRW" to "image/x-samsung-srw",
            "SDIM0018.X3F" to "image/x-sigma-x3f",
            "CF000019.IIQ" to "application/octet-stream",
            "GOPR0020.GPR" to "application/octet-stream",
        )

        assertEquals(20, MediaStoreSaver.RAW_EXTENSIONS.size)

        for ((filename, mimeType) in rawFiles) {
            assertTrue("Expected RAW for $filename", MediaStoreSaver.isRawFilename(filename))
            assertTrue(
                "Expected RAW for lowercase ${filename.lowercase()}",
                MediaStoreSaver.isRawFilename(filename.lowercase()),
            )
            assertFalse("Did not expect video for $filename", MediaStoreSaver.isVideoFilename(filename, mimeType))
            assertEquals(
                "Download/ShutterDrop",
                MediaStoreSaver.targetRelativeDirectory(filename, mimeType, "ShutterDrop"),
            )
            assertEquals(
                "Download/CustomAlbum",
                MediaStoreSaver.targetRelativeDirectory(filename, mimeType, "CustomAlbum"),
            )
        }
    }

    @Test
    fun `routes JPEG PNG HEIF and HIF images to DCIM album`() {
        val imageFiles = listOf(
            "DSC_1001.JPG" to "image/jpeg",
            "DSC_1002.jpeg" to "image/jpeg",
            "DSC_1003.HIF" to "image/heif",
            "IMG_1004.HEIF" to "image/heif",
            "IMG_1005.HEIC" to "image/heic",
            "FRAME_1006.PNG" to "image/png",
        )

        for ((filename, mimeType) in imageFiles) {
            assertFalse("Did not expect RAW for $filename", MediaStoreSaver.isRawFilename(filename))
            assertFalse("Did not expect video for $filename", MediaStoreSaver.isVideoFilename(filename, mimeType))
            assertEquals(
                "DCIM/ShutterDrop",
                MediaStoreSaver.targetRelativeDirectory(filename, mimeType, "ShutterDrop"),
            )
        }
    }

    @Test
    fun `routes MOV MP4 and video mime types to Movies album`() {
        val videoFiles = listOf(
            "CLIP_0001.MOV" to "video/quicktime",
            "CLIP_0002.MP4" to "video/mp4",
            "clip_0003.mov" to "application/octet-stream",
            "clip_0004.mp4" to "application/octet-stream",
            "RAW_VIDEO.DAT" to "video/mp4",
        )

        for ((filename, mimeType) in videoFiles) {
            assertTrue("Expected video for $filename ($mimeType)", MediaStoreSaver.isVideoFilename(filename, mimeType))
            assertEquals(
                "Movies/ShutterDrop",
                MediaStoreSaver.targetRelativeDirectory(filename, mimeType, "ShutterDrop"),
            )
        }
    }

    @Test
    fun `handles blank album names and extensionless filenames safely`() {
        assertFalse(MediaStoreSaver.isRawFilename("no_extension"))
        assertFalse(MediaStoreSaver.isRawFilename("trailing_dot."))
        assertEquals(
            "DCIM/ShutterDrop",
            MediaStoreSaver.targetRelativeDirectory("no_extension", "image/jpeg", "   "),
        )
        assertEquals(
            "Download/ShutterDrop",
            MediaStoreSaver.targetRelativeDirectory("DSC_0001.NEF", "image/x-nikon-nef", ""),
        )
    }

    @Test
    fun `sanitizePickedFilename strips path traversal while preserving RAW extension`() {
        assertEquals("DSC_0001.NEF", ShutterDropNativePlugin.sanitizePickedFilename("DSC_0001.NEF"))
        assertEquals("B000101.3FR", ShutterDropNativePlugin.sanitizePickedFilename("primary:DCIM/Hasselblad/B000101.3FR"))
        assertEquals("IMG_0002.CR3", ShutterDropNativePlugin.sanitizePickedFilename("../../IMG_0002.CR3"))
        assertEquals("a_b_c.ARW", ShutterDropNativePlugin.sanitizePickedFilename("a*b?c.ARW"))
        assertEquals("picked_media.bin", ShutterDropNativePlugin.sanitizePickedFilename("   "))
        assertEquals("picked_media.bin", ShutterDropNativePlugin.sanitizePickedFilename("..."))
    }

    @Test
    fun `copyStreamWithLimit streams payloads over 8MB and cleans up when limit exceeded`() {
        val tempDir = Files.createTempDirectory("shutterdrop_raw_test").toFile()
        try {
            val largeSize = 10 * 1024 * 1024 // 10MB > old 8MB cap
            val payload = ByteArray(largeSize) { idx -> (idx * 17 and 0xFF).toByte() }
            val outFile = File(tempDir, "DSC_LARGE.NEF")

            val written = ShutterDropNativePlugin.copyStreamWithLimit(
                input = ByteArrayInputStream(payload),
                outputFile = outFile,
            )
            assertNotNull(written)
            assertEquals(largeSize.toLong(), written)
            assertTrue(outFile.exists())
            assertEquals(largeSize.toLong(), outFile.length())

            val cappedFile = File(tempDir, "TOO_BIG.3FR")
            val rejected = ShutterDropNativePlugin.copyStreamWithLimit(
                input = ByteArrayInputStream(payload),
                outputFile = cappedFile,
                maxBytes = 1024 * 1024L,
            )
            assertNull(rejected)
            assertFalse("Oversized partial file should be deleted", cappedFile.exists())
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `resolveDateTakenMillis preserves timestamps for images and videos but omits Downloads RAW`() {
        val sampleTs = 1765546500000L
        assertEquals(sampleTs, MediaStoreSaver.resolveDateTakenMillis(sampleTs, isRaw = false))
        assertNull(MediaStoreSaver.resolveDateTakenMillis(sampleTs, isRaw = true))
        assertNull(MediaStoreSaver.resolveDateTakenMillis(null, isRaw = false))
        assertNull(MediaStoreSaver.resolveDateTakenMillis(0L, isRaw = false))
        assertNull(MediaStoreSaver.resolveDateTakenMillis(-100L, isRaw = false))
    }

    @Test
    fun `buildPostScanTimestampColumns locks DATE_TAKEN and DATE_MODIFIED after IS_PENDING commit`() {
        val sampleTs = 1765546500123L
        val expectedSec = sampleTs / 1000L

        val mediaCols = MediaStoreSaver.buildPostScanTimestampColumns(sampleTs, isRaw = false)
        assertEquals(sampleTs, mediaCols["datetaken"])
        assertEquals(expectedSec, mediaCols["date_modified"])

        val rawCols = MediaStoreSaver.buildPostScanTimestampColumns(sampleTs, isRaw = true)
        assertFalse(rawCols.containsKey("datetaken"))
        assertEquals(expectedSec, rawCols["date_modified"])

        assertTrue(MediaStoreSaver.buildPostScanTimestampColumns(null, isRaw = false).isEmpty())
        assertTrue(MediaStoreSaver.buildPostScanTimestampColumns(0L, isRaw = false).isEmpty())
    }
}
