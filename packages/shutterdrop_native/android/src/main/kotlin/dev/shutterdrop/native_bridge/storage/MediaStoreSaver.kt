package dev.shutterdrop.native_bridge.storage

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.FileInputStream
import java.util.Locale

/**
 * Publishes downloaded JPEG, PNG watermark composites, HEIF/HIF, multi-brand RAWs
 * (`.3fr`, `.fff`, `.arw`, `.srf`, `.sr2`, `.nef`, `.nrw`, `.cr3`, `.cr2`, `.crw`,
 * `.raf`, `.dng`, `.rw2`, `.orf`, `.pef`, `.rwl`, `.srw`, `.x3f`, `.iiq`, `.gpr`),
 * and MOV/MP4 files to Android MediaStore using `IS_PENDING` atomic commits under
 * `DCIM/ShutterDrop`, `Download/ShutterDrop`, or `Movies/ShutterDrop`.
 */
class MediaStoreSaver(private val context: Context) {

    companion object {
        val RAW_EXTENSIONS: Set<String> = setOf(
            "3fr",
            "fff",
            "arw",
            "srf",
            "sr2",
            "nef",
            "nrw",
            "cr3",
            "cr2",
            "crw",
            "raf",
            "dng",
            "rw2",
            "orf",
            "pef",
            "rwl",
            "srw",
            "x3f",
            "iiq",
            "gpr",
        )

        private val VIDEO_EXTENSIONS: Set<String> = setOf(
            "mov",
            "mp4",
            "m4v",
            "mkv",
            "avi",
        )

        private fun normalizedExtension(filename: String): String {
            val trimmed = filename.trim()
            val dotIndex = trimmed.lastIndexOf('.')
            if (dotIndex < 0 || dotIndex == trimmed.lastIndex) return ""
            return trimmed.substring(dotIndex + 1).lowercase(Locale.ROOT)
        }

        fun isRawFilename(filename: String): Boolean {
            return normalizedExtension(filename) in RAW_EXTENSIONS
        }

        fun isVideoFilename(filename: String, mimeType: String): Boolean {
            if (mimeType.trim().lowercase(Locale.ROOT).startsWith("video/")) {
                return true
            }
            return normalizedExtension(filename) in VIDEO_EXTENSIONS
        }

        fun targetRelativeDirectory(
            filename: String,
            mimeType: String,
            albumName: String = "ShutterDrop",
        ): String {
            val cleanAlbum = albumName.trim().ifEmpty { "ShutterDrop" }
            return when {
                isVideoFilename(filename, mimeType) -> "Movies/$cleanAlbum"
                isRawFilename(filename) -> "Download/$cleanAlbum"
                else -> "DCIM/$cleanAlbum"
            }
        }
    }

    fun save(
        filePath: String,
        filename: String,
        mimeType: String,
        albumName: String = "ShutterDrop",
    ): Boolean {
        val source = File(filePath)
        if (!source.exists() || !source.isFile) return false

        val cleanAlbum = albumName.trim().ifEmpty { "ShutterDrop" }
        val resolvedMimeType = mimeType.trim().ifEmpty { "application/octet-stream" }
        val isVideo = isVideoFilename(filename, resolvedMimeType)
        val isRaw = !isVideo && isRawFilename(filename)

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val rootDir = when {
                isVideo -> Environment.DIRECTORY_MOVIES
                isRaw -> Environment.DIRECTORY_DOWNLOADS
                else -> Environment.DIRECTORY_DCIM
            }
            val destDir = File(
                Environment.getExternalStoragePublicDirectory(rootDir),
                cleanAlbum,
            )
            destDir.mkdirs()
            source.copyTo(File(destDir, filename), overwrite = true)
            return true
        }

        val collection = when {
            isVideo -> MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            isRaw -> MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            else -> MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
        val relativeRoot = targetRelativeDirectory(filename, resolvedMimeType, cleanAlbum)

        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
            put(MediaStore.MediaColumns.MIME_TYPE, resolvedMimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativeRoot)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }

        val resolver = context.contentResolver
        val uri = resolver.insert(collection, values) ?: return false
        return try {
            val outStream = resolver.openOutputStream(uri)
            if (outStream == null) {
                resolver.delete(uri, null, null)
                return false
            }
            outStream.use { out ->
                FileInputStream(source).use { input ->
                    input.copyTo(out, bufferSize = 256 * 1024)
                }
            }

            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            true
        } catch (_: Exception) {
            resolver.delete(uri, null, null)
            false
        }
    }
}
