package dev.shutterdrop.native_bridge.storage

import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.net.Uri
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

        /**
         * Resolves safe MediaStore timestamp metadata (`DATE_TAKEN` in ms) for
         * Images and Videos. `MediaStore.Downloads` (used for RAW files) does
         * not support `DATE_TAKEN` on all Android OEM MediaProviders, so it is
         * omitted for RAW files.
         */
        fun resolveDateTakenMillis(
            capturedAtMillis: Long?,
            isRaw: Boolean,
        ): Long? {
            if (isRaw) return null
            val ms = capturedAtMillis ?: return null
            return if (ms > 0L) ms else null
        }

        /**
         * Builds post-scan MediaStore timestamp columns applied right after
         * `IS_PENDING: 1 -> 0` so Android's `ModernMediaScanner` cannot clobber
         * `.MOV` QuickTime timestamps (8h UTC offset or import-time fallback)
         * and custom album folders sorted by `DATE_MODIFIED` stay chronological.
         */
        internal fun buildPostScanTimestampColumns(
            capturedAtMillis: Long?,
            isRaw: Boolean,
        ): Map<String, Long> {
            val validMs = capturedAtMillis?.takeIf { it > 0L } ?: return emptyMap()
            val modifiedSec = validMs / 1000L
            return if (isRaw) {
                mapOf(MediaStore.MediaColumns.DATE_MODIFIED to modifiedSec)
            } else {
                mapOf(
                    MediaStore.MediaColumns.DATE_TAKEN to validMs,
                    MediaStore.MediaColumns.DATE_MODIFIED to modifiedSec,
                )
            }
        }
    }

    private fun lockTimestampsAfterPendingCommit(
        resolver: ContentResolver,
        uri: Uri,
        capturedAtMillis: Long?,
        isRaw: Boolean,
    ) {
        val columns = buildPostScanTimestampColumns(capturedAtMillis, isRaw = isRaw)
        if (columns.isEmpty()) return
        val fullValues = ContentValues().apply {
            for ((k, v) in columns) {
                put(k, v)
            }
        }
        try {
            resolver.update(uri, fullValues, null, null)
            return
        } catch (_: Exception) {
            // Some OEM MediaProviders reject direct DATE_MODIFIED writes;
            // retry locking DATE_TAKEN alone for images/videos.
        }
        val dateTaken = columns[MediaStore.MediaColumns.DATE_TAKEN] ?: return
        try {
            val takenOnly = ContentValues().apply {
                put(MediaStore.MediaColumns.DATE_TAKEN, dateTaken)
            }
            resolver.update(uri, takenOnly, null, null)
        } catch (_: Exception) {
        }
    }

    /**
     * Opens an `IS_PENDING=1` MediaStore entry on Android Q+ and returns its
     * detached POSIX file descriptor so large videos/RAWs can stream directly
     * into `Movies/ShutterDrop` or `Download/ShutterDrop` with zero temp copy.
     */
    fun openPendingWriteFd(
        filename: String,
        mimeType: String,
        albumName: String = "ShutterDrop",
        capturedAtMillis: Long? = null,
    ): Map<String, Any?>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val cleanAlbum = albumName.trim().ifEmpty { "ShutterDrop" }
        val resolvedMimeType = mimeType.trim().ifEmpty { "application/octet-stream" }
        val isVideo = isVideoFilename(filename, resolvedMimeType)
        val isRaw = !isVideo && isRawFilename(filename)
        val validCapturedMs = capturedAtMillis?.takeIf { it > 0L }
        val collection = when {
            isVideo -> MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            isRaw -> MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            else -> MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
        val relativeRoot = targetRelativeDirectory(filename, resolvedMimeType, cleanAlbum)
        val dateTakenMs = resolveDateTakenMillis(validCapturedMs, isRaw = isRaw)
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
            put(MediaStore.MediaColumns.MIME_TYPE, resolvedMimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativeRoot)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
            if (dateTakenMs != null) {
                put(MediaStore.MediaColumns.DATE_TAKEN, dateTakenMs)
            }
        }
        val resolver = context.contentResolver
        val uri = try {
            resolver.insert(collection, values)
        } catch (_: Exception) {
            null
        } ?: return null

        return try {
            val pfd = resolver.openFileDescriptor(uri, "rw")
                ?: resolver.openFileDescriptor(uri, "w")
            if (pfd == null) {
                resolver.delete(uri, null, null)
                return null
            }
            val fd = pfd.detachFd()
            mapOf(
                "uri" to uri.toString(),
                "fd" to fd,
                "isRaw" to isRaw,
            )
        } catch (_: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
            null
        }
    }

    fun commitPendingWrite(
        uriString: String,
        capturedAtMillis: Long? = null,
        isRaw: Boolean = false,
    ): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || uriString.isBlank()) {
            return false
        }
        val resolver = context.contentResolver
        val uri = try {
            Uri.parse(uriString)
        } catch (_: Exception) {
            return false
        }
        val validCapturedMs = capturedAtMillis?.takeIf { it > 0L }
        val dateTakenMs = resolveDateTakenMillis(validCapturedMs, isRaw = isRaw)
        return try {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
                if (dateTakenMs != null) {
                    put(MediaStore.MediaColumns.DATE_TAKEN, dateTakenMs)
                }
            }
            resolver.update(uri, values, null, null)
            lockTimestampsAfterPendingCommit(
                resolver = resolver,
                uri = uri,
                capturedAtMillis = validCapturedMs,
                isRaw = isRaw,
            )
            true
        } catch (_: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
            false
        }
    }

    fun abortPendingWrite(uriString: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || uriString.isBlank()) return
        try {
            context.contentResolver.delete(Uri.parse(uriString), null, null)
        } catch (_: Exception) {
        }
    }

    fun save(
        filePath: String,
        filename: String,
        mimeType: String,
        albumName: String = "ShutterDrop",
        capturedAtMillis: Long? = null,
    ): Boolean {
        val source = File(filePath)
        if (!source.exists() || !source.isFile) return false

        val cleanAlbum = albumName.trim().ifEmpty { "ShutterDrop" }
        val resolvedMimeType = mimeType.trim().ifEmpty { "application/octet-stream" }
        val isVideo = isVideoFilename(filename, resolvedMimeType)
        val isRaw = !isVideo && isRawFilename(filename)
        val validCapturedMs = capturedAtMillis?.takeIf { it > 0L }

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
            val destFile = File(destDir, filename)
            source.copyTo(destFile, overwrite = true)
            if (validCapturedMs != null) {
                destFile.setLastModified(validCapturedMs)
            }
            return true
        }

        val collection = when {
            isVideo -> MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            isRaw -> MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            else -> MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
        val relativeRoot = targetRelativeDirectory(filename, resolvedMimeType, cleanAlbum)
        val dateTakenMs = resolveDateTakenMillis(validCapturedMs, isRaw = isRaw)

        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
            put(MediaStore.MediaColumns.MIME_TYPE, resolvedMimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativeRoot)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
            if (dateTakenMs != null) {
                put(MediaStore.MediaColumns.DATE_TAKEN, dateTakenMs)
            }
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
                    input.copyTo(out, bufferSize = 1024 * 1024)
                }
            }

            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            if (dateTakenMs != null) {
                values.put(MediaStore.MediaColumns.DATE_TAKEN, dateTakenMs)
            }
            resolver.update(uri, values, null, null)
            lockTimestampsAfterPendingCommit(
                resolver = resolver,
                uri = uri,
                capturedAtMillis = validCapturedMs,
                isRaw = isRaw,
            )
            true
        } catch (_: Exception) {
            resolver.delete(uri, null, null)
            false
        }
    }
}
