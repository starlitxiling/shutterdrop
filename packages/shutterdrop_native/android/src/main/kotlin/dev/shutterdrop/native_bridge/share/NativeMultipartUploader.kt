package dev.shutterdrop.native_bridge.share

import android.net.Network
import dev.shutterdrop.native_bridge.wifi.WifiNetworkBinder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLHandshakeException

/**
 * Per-network streaming multipart/form-data uploader for Guest Drop 5G relay.
 *
 * When the phone is connected to a no-internet camera Wi-Fi AP, this binds ONLY
 * the upload `HttpURLConnection` to the cellular `Network` via `network.openConnection(url)`,
 * leaving the process-wide `cameraWifiNetwork` binding untouched so PTP/IP, Sony/Canon HTTP,
 * and background thumbnails never drop.
 *
 * Streams directly from disk with `setFixedLengthStreamingMode` for true TCP backpressure
 * and zero double-buffering OOM on 4K/RAW files.
 */
class NativeMultipartUploader(
    private val wifiBinder: WifiNetworkBinder,
    private val emitEvent: (Map<String, Any?>) -> Unit,
) {
    companion object {
        private const val CHUNK_BYTES = 64 * 1024
        private const val USER_AGENT = "ShutterDrop/0.5.2"
        private const val CELLULAR_ACQUIRE_TIMEOUT_MS = 6_500L
    }

    private val uploadExecutor = Executors.newFixedThreadPool(3)
    private val activeConnections = ConcurrentHashMap<String, HttpURLConnection>()
    private val cancelledIds = ConcurrentHashMap.newKeySet<String>()

    fun uploadAsync(
        uploadId: String,
        urlString: String,
        filePath: String,
        fieldName: String,
        filename: String,
        mimeType: String,
        extraFields: Map<String, String>,
        preferCellular: Boolean,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        onComplete: (Map<String, Any?>) -> Unit,
    ) {
        uploadExecutor.execute {
            val result = executeUpload(
                uploadId = uploadId,
                urlString = urlString,
                filePath = filePath,
                fieldName = fieldName,
                filename = filename,
                mimeType = mimeType,
                extraFields = extraFields,
                preferCellular = preferCellular,
                connectTimeoutMs = connectTimeoutMs.coerceIn(2_000, 30_000),
                readTimeoutMs = readTimeoutMs.coerceIn(10_000, 300_000),
            )
            onComplete(result)
        }
    }

    fun cancelUpload(uploadId: String) {
        cancelledIds.add(uploadId)
        activeConnections.remove(uploadId)?.let { conn ->
            try {
                conn.disconnect()
            } catch (_: Exception) {
            }
        }
    }

    fun cancelAll() {
        for ((id, conn) in activeConnections) {
            cancelledIds.add(id)
            try {
                conn.disconnect()
            } catch (_: Exception) {
            }
        }
        activeConnections.clear()
        uploadExecutor.shutdownNow()
    }

    private fun executeUpload(
        uploadId: String,
        urlString: String,
        filePath: String,
        fieldName: String,
        filename: String,
        mimeType: String,
        extraFields: Map<String, String>,
        preferCellular: Boolean,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): Map<String, Any?> {
        if (cancelledIds.contains(uploadId)) {
            return cancelledResult()
        }
        val file = File(filePath)
        if (!file.exists() || !file.isFile) {
            return errorResult("file_missing", "Upload file not found: $filePath")
        }

        var acquiredCellular = false
        var cellularNetwork: Network? = null
        if (preferCellular) {
            val latch = CountDownLatch(1)
            val netRef = AtomicReference<Network?>(null)
            wifiBinder.acquireCellularNetwork { net ->
                netRef.set(net)
                latch.countDown()
            }
            latch.await(CELLULAR_ACQUIRE_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            cellularNetwork = netRef.get()
            if (cellularNetwork == null) {
                wifiBinder.releaseCellularNetwork()
                return errorResult("no_cellular", "未检测到可用的 5G / 蜂窝移动网络")
            }
            acquiredCellular = true
        }

        var connection: HttpURLConnection? = null
        try {
            if (cancelledIds.contains(uploadId)) {
                return cancelledResult()
            }

            val boundary = "----ShutterDropBoundary${UUID.randomUUID().toString().replace("-", "")}"
            val safeFilename = filename.replace("\"", "_")
            val prefixBuf = ByteArrayOutputStream()
            for ((key, value) in extraFields) {
                prefixBuf.write("--$boundary\r\n".toByteArray(Charsets.UTF_8))
                prefixBuf.write(
                    "Content-Disposition: form-data; name=\"$key\"\r\n\r\n$value\r\n"
                        .toByteArray(Charsets.UTF_8),
                )
            }
            prefixBuf.write("--$boundary\r\n".toByteArray(Charsets.UTF_8))
            prefixBuf.write(
                "Content-Disposition: form-data; name=\"$fieldName\"; filename=\"$safeFilename\"\r\n"
                    .toByteArray(Charsets.UTF_8),
            )
            prefixBuf.write("Content-Type: $mimeType\r\n\r\n".toByteArray(Charsets.UTF_8))

            val prefixBytes = prefixBuf.toByteArray()
            val suffixBytes = "\r\n--$boundary--\r\n".toByteArray(Charsets.UTF_8)
            val fileLength = file.length()
            val totalContentLength = prefixBytes.size.toLong() + fileLength + suffixBytes.size.toLong()

            emitProgress(uploadId, 0L, fileLength, "connecting")

            val url = URL(urlString)
            connection = (
                if (cellularNetwork != null) {
                    cellularNetwork.openConnection(url)
                } else {
                    url.openConnection()
                }
                ) as HttpURLConnection

            activeConnections[uploadId] = connection
            connection.requestMethod = "POST"
            connection.doOutput = true
            connection.doInput = true
            connection.useCaches = false
            connection.instanceFollowRedirects = true
            connection.connectTimeout = connectTimeoutMs
            connection.readTimeout = readTimeoutMs
            connection.setRequestProperty("User-Agent", USER_AGENT)
            connection.setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
            connection.setRequestProperty("Accept", "application/json, text/plain, */*")
            connection.setFixedLengthStreamingMode(totalContentLength)

            connection.connect()
            if (cancelledIds.contains(uploadId)) {
                return cancelledResult()
            }
            emitProgress(uploadId, 0L, fileLength, "uploading")

            connection.outputStream.use { out ->
                out.write(prefixBytes)
                val buffer = ByteArray(CHUNK_BYTES)
                var sentFileBytes = 0L
                var lastEmitAt = 0L
                FileInputStream(file).use { input ->
                    while (true) {
                        if (cancelledIds.contains(uploadId)) {
                            return cancelledResult()
                        }
                        val read = input.read(buffer)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                        sentFileBytes += read.toLong()
                        val now = System.currentTimeMillis()
                        if (now - lastEmitAt >= 120L || sentFileBytes >= fileLength) {
                            lastEmitAt = now
                            emitProgress(uploadId, sentFileBytes, fileLength, "uploading")
                        }
                    }
                }
                out.write(suffixBytes)
                out.flush()
            }

            if (cancelledIds.contains(uploadId)) {
                return cancelledResult()
            }
            emitProgress(uploadId, fileLength, fileLength, "awaiting_response")

            val statusCode = connection.responseCode
            val stream = if (statusCode in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream ?: connection.inputStream
            }
            val body = try {
                stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: ""
            } catch (_: Exception) {
                ""
            }
            return mapOf(
                "ok" to (statusCode in 200..299),
                "statusCode" to statusCode,
                "body" to body,
            )
        } catch (e: SSLHandshakeException) {
            if (cancelledIds.contains(uploadId)) return cancelledResult()
            return errorResult("tls", e.message ?: "TLS handshake failed")
        } catch (e: SocketTimeoutException) {
            if (cancelledIds.contains(uploadId)) return cancelledResult()
            return errorResult("timeout", e.message ?: "Connection timed out")
        } catch (e: IOException) {
            if (cancelledIds.contains(uploadId)) return cancelledResult()
            return errorResult("io", e.message ?: e.javaClass.simpleName)
        } catch (e: Exception) {
            if (cancelledIds.contains(uploadId)) return cancelledResult()
            return errorResult("unknown", e.message ?: e.javaClass.simpleName)
        } finally {
            activeConnections.remove(uploadId)
            cancelledIds.remove(uploadId)
            try {
                connection?.disconnect()
            } catch (_: Exception) {
            }
            if (acquiredCellular) {
                wifiBinder.releaseCellularNetwork()
            }
        }
    }

    private fun emitProgress(
        uploadId: String,
        uploadedBytes: Long,
        totalBytes: Long,
        phase: String,
    ) {
        emitEvent(
            mapOf(
                "type" to "upload_progress",
                "uploadId" to uploadId,
                "uploadedBytes" to uploadedBytes,
                "totalBytes" to totalBytes,
                "phase" to phase,
            ),
        )
    }

    private fun cancelledResult(): Map<String, Any?> = mapOf(
        "ok" to false,
        "errorKind" to "cancelled",
        "errorMessage" to "已取消上传",
    )

    private fun errorResult(kind: String, message: String): Map<String, Any?> = mapOf(
        "ok" to false,
        "errorKind" to kind,
        "errorMessage" to message,
    )
}
