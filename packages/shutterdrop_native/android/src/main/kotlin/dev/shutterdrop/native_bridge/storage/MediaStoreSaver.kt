package dev.shutterdrop.native_bridge.storage

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.FileInputStream

/**
 * Publishes downloaded JPEG, PNG watermark composites, multi-brand RAWs
 * (`.3fr`, `.fff`, `.arw`, `.nef`, `.cr3`, `.raf`), and MOV/MP4 files to Android MediaStore
 * using `IS_PENDING` atomic commits under `DCIM/ShutterDrop` (or `Download/ShutterDrop`).
 */
class MediaStoreSaver(private val context: Context) {

    fun save(
        filePath: String,
        filename: String,
        mimeType: String,
        albumName: String = "ShutterDrop",
    ): Boolean {
        val source = File(filePath)
        if (!source.exists() || !source.isFile) return false

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val destDir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM),
                albumName,
            )
            destDir.mkdirs()
            source.copyTo(File(destDir, filename), overwrite = true)
            return true
        }

        val lower = filename.lowercase()
        val isVideo = mimeType.startsWith("video/") ||
            lower.endsWith(".mov") ||
            lower.endsWith(".mp4")
        val isRaw = lower.endsWith(".3fr") ||
            lower.endsWith(".fff") ||
            lower.endsWith(".arw") ||
            lower.endsWith(".srf") ||
            lower.endsWith(".sr2") ||
            lower.endsWith(".nef") ||
            lower.endsWith(".nrw") ||
            lower.endsWith(".cr3") ||
            lower.endsWith(".cr2") ||
            lower.endsWith(".raf") ||
            lower.endsWith(".dng")

        val collection = when {
            isVideo -> MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            isRaw -> MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            else -> MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
        val relativeRoot = when {
            isVideo -> "${Environment.DIRECTORY_MOVIES}/$albumName"
            isRaw -> "${Environment.DIRECTORY_DOWNLOADS}/$albumName"
            else -> "${Environment.DIRECTORY_DCIM}/$albumName"
        }

        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativeRoot)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }

        val resolver = context.contentResolver
        val uri = resolver.insert(collection, values) ?: return false
        return try {
            resolver.openOutputStream(uri)?.use { out ->
                FileInputStream(source).use { input ->
                    input.copyTo(out, bufferSize = 256 * 1024)
                }
            } ?: return false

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
