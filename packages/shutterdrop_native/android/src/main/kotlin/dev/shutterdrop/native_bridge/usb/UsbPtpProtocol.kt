package dev.shutterdrop.native_bridge.usb

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

data class UsbStorageRecord(
    val storageId: Int,
    val label: String,
    val maxCapacityBytes: Long,
    val freeSpaceBytes: Long,
)

data class UsbMediaRecord(
    val handle: Int,
    val storageId: Int,
    val filename: String,
    val formatCode: Int,
    val sizeBytes: Long,
    val width: Int,
    val height: Int,
)

data class UsbPtpResponse(
    val responseCode: Int,
    val params: List<Int>,
    val data: ByteArray,
)

/**
 * Multi-brand USB Still Image Class PTP/MTP engine with 64-bit object size support,
 * storage info enumeration (Hasselblad SSD+CFexpress, Sony, Nikon, Canon, Fujifilm),
 * and zero-copy streaming downloads.
 */
class UsbPtpProtocol(
    private val channel: UsbBulkChannel,
    private val chunkSize: Int = 256 * 1024,
) {
    private var nextTxId = 1
    private val lock = Any()

    @Throws(IOException::class)
    fun openSession(sessionId: Int = 1) {
        val res = sendCommand(OP_OPEN_SESSION, intArrayOf(sessionId))
        if (res.responseCode != RESP_OK && res.responseCode != RESP_SESSION_ALREADY_OPEN) {
            throw IOException("OpenSession failed: 0x${res.responseCode.toString(16)}")
        }
    }

    @Throws(IOException::class)
    fun closeSession() {
        sendCommand(OP_CLOSE_SESSION)
    }

    @Throws(IOException::class)
    fun getStorageIds(): List<Int> {
        val res = sendCommand(OP_GET_STORAGE_IDS)
        assertOk(res, OP_GET_STORAGE_IDS)
        return readUint32Array(res.data)
    }

    @Throws(IOException::class)
    fun getStorages(): List<UsbStorageRecord> {
        val ids = getStorageIds()
        val list = ArrayList<UsbStorageRecord>(ids.size)
        for ((index, sid) in ids.withIndex()) {
            val res = sendCommand(OP_GET_STORAGE_INFO, intArrayOf(sid))
            if (res.responseCode == RESP_OK) {
                val parsed = parseStorageInfo(sid, res.data)
                if (parsed != null) {
                    list.add(parsed)
                    continue
                }
            }
            list.add(
                UsbStorageRecord(
                    storageId = sid,
                    label = "存储槽 ${index + 1}",
                    maxCapacityBytes = 0L,
                    freeSpaceBytes = 0L,
                ),
            )
        }
        return list
    }

    @Throws(IOException::class)
    fun getObjectHandles(storageId: Int = 0xFFFFFFFF.toInt()): List<Int> {
        val res = sendCommand(OP_GET_OBJECT_HANDLES, intArrayOf(storageId, 0, 0))
        assertOk(res, OP_GET_OBJECT_HANDLES)
        return readUint32Array(res.data)
    }

    @Throws(IOException::class)
    fun listMedia(storageId: Int = 0xFFFFFFFF.toInt(), offset: Int = 0, limit: Int = 120): List<UsbMediaRecord> {
        val handles = getObjectHandles(storageId).asReversed()
        if (offset >= handles.size || limit <= 0) return emptyList()
        val end = minOf(offset + limit, handles.size)
        val page = handles.subList(offset, end)
        val results = ArrayList<UsbMediaRecord>(page.size)
        for (handle in page) {
            val res = sendCommand(OP_GET_OBJECT_INFO, intArrayOf(handle))
            if (res.responseCode != RESP_OK) continue
            var record = parseObjectInfo(handle, res.data) ?: continue
            if (record.formatCode == FORMAT_ASSOCIATION) continue
            if (record.sizeBytes == 0xFFFFFFFFL) {
                val size64 = queryObjectSize64(handle)
                if (size64 != null && size64 > 0L) {
                    record = record.copy(sizeBytes = size64)
                }
            }
            results.add(record)
        }
        return results
    }

    private fun queryObjectSize64(handle: Int): Long? {
        return try {
            val res = sendCommand(OP_GET_OBJECT_PROP_VALUE, intArrayOf(handle, PROP_OBJECT_SIZE))
            if (res.responseCode == RESP_OK && res.data.size >= 8) {
                ByteBuffer.wrap(res.data, 0, 8).order(ByteOrder.LITTLE_ENDIAN).long
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    @Throws(IOException::class)
    fun getThumbnail(handle: Int): ByteArray {
        val res = sendCommand(OP_GET_THUMB, intArrayOf(handle))
        assertOk(res, OP_GET_THUMB)
        return res.data
    }

    @Throws(IOException::class)
    fun getLargePreview(handle: Int): ByteArray {
        val res = sendCommand(OP_NIKON_GET_LARGE_THUMB, intArrayOf(handle))
        if (res.responseCode == RESP_OPERATION_NOT_SUPPORTED ||
            res.responseCode == RESP_PARAMETER_NOT_SUPPORTED
        ) {
            return getThumbnail(handle)
        }
        assertOk(res, OP_NIKON_GET_LARGE_THUMB)
        return res.data
    }

    @Throws(IOException::class)
    fun downloadObjectToStream(
        handle: Int,
        out: OutputStream,
        onProgress: ((Long, Long) -> Unit)? = null,
    ): Long {
        var totalWritten = 0L
        val res = sendCommandStreaming(OP_GET_OBJECT, intArrayOf(handle)) { chunk, total ->
            out.write(chunk)
            totalWritten += chunk.size
            onProgress?.invoke(chunk.size.toLong(), total)
        }
        assertOk(res, OP_GET_OBJECT)
        return totalWritten
    }

    @Throws(IOException::class)
    fun sendCommand(opcode: Int, params: IntArray = intArrayOf()): UsbPtpResponse {
        val out = ByteArrayOutputStream()
        val res = sendCommandStreaming(opcode, params) { chunk, _ ->
            out.write(chunk)
        }
        return res.copy(data = out.toByteArray())
    }

    @Throws(IOException::class)
    fun sendCommandStreaming(
        opcode: Int,
        params: IntArray = intArrayOf(),
        onDataChunk: (ByteArray, Long) -> Unit,
    ): UsbPtpResponse {
        synchronized(lock) {
            val txId = nextTxId++
            val cmdBytes = UsbPtpContainer.command(opcode, txId, params).encode()
            val written = channel.bulkOut(cmdBytes)
            if (written != cmdBytes.size) {
                throw IOException("USB bulkOut short write: $written/${cmdBytes.size}")
            }

            val readBuf = ByteArray(maxOf(chunkSize, UsbPtpContainer.HEADER_SIZE))
            var totalPayloadRead = 0L

            while (true) {
                val firstRead = readExactAtLeast(readBuf, UsbPtpContainer.HEADER_SIZE)
                val headerBuf = ByteBuffer.wrap(readBuf, 0, UsbPtpContainer.HEADER_SIZE)
                    .order(ByteOrder.LITTLE_ENDIAN)
                val totalLength = headerBuf.int
                val type = headerBuf.short.toInt() and 0xFFFF
                val code = headerBuf.short.toInt() and 0xFFFF
                val respTxId = headerBuf.int

                if (totalLength < UsbPtpContainer.HEADER_SIZE) {
                    throw IOException("Invalid USB PTP container length: $totalLength")
                }

                if (type == UsbPtpContainer.TYPE_DATA) {
                    val expectedDataBytes = totalLength.toLong() - UsbPtpContainer.HEADER_SIZE
                    val initialBytes = firstRead - UsbPtpContainer.HEADER_SIZE
                    if (initialBytes > 0) {
                        val toEmit = minOf(initialBytes.toLong(), expectedDataBytes).toInt()
                        onDataChunk(
                            readBuf.copyOfRange(UsbPtpContainer.HEADER_SIZE, UsbPtpContainer.HEADER_SIZE + toEmit),
                            expectedDataBytes,
                        )
                        totalPayloadRead += toEmit
                    }
                    while (totalPayloadRead < expectedDataBytes) {
                        val remaining = expectedDataBytes - totalPayloadRead
                        val requestLen = minOf(remaining, readBuf.size.toLong()).toInt()
                        val n = channel.bulkIn(readBuf, requestLen)
                        if (n <= 0) {
                            throw IOException("Unexpected EOF during USB DATA phase at $totalPayloadRead/$expectedDataBytes")
                        }
                        onDataChunk(readBuf.copyOf(n), expectedDataBytes)
                        totalPayloadRead += n
                    }
                } else if (type == UsbPtpContainer.TYPE_RESPONSE) {
                    val fullContainer = ByteArray(totalLength)
                    System.arraycopy(readBuf, 0, fullContainer, 0, minOf(firstRead, totalLength))
                    var have = firstRead
                    while (have < totalLength) {
                        val tmp = ByteArray(totalLength - have)
                        val n = channel.bulkIn(tmp, tmp.size)
                        if (n <= 0) throw IOException("Unexpected EOF reading USB RESPONSE")
                        System.arraycopy(tmp, 0, fullContainer, have, n)
                        have += n
                    }
                    val container = UsbPtpContainer.decode(fullContainer)
                    if (container.transactionId != txId && respTxId != txId) {
                        throw IOException("Transaction ID mismatch: expected=$txId got=$respTxId")
                    }
                    return UsbPtpResponse(
                        responseCode = code,
                        params = container.readParams(),
                        data = ByteArray(0),
                    )
                } else if (type == UsbPtpContainer.TYPE_EVENT) {
                    continue
                } else {
                    throw IOException("Unexpected USB PTP container type=$type")
                }
            }
        }
    }

    private fun readExactAtLeast(buf: ByteArray, minBytes: Int): Int {
        var total = 0
        while (total < minBytes) {
            val chunk = ByteArray(buf.size - total)
            val n = channel.bulkIn(chunk, chunk.size)
            if (n <= 0) {
                throw IOException("USB bulkIn returned $n while waiting for PTP header")
            }
            System.arraycopy(chunk, 0, buf, total, n)
            total += n
        }
        return total
    }

    private fun assertOk(res: UsbPtpResponse, opcode: Int) {
        if (res.responseCode != RESP_OK) {
            throw IOException(
                "PTP op 0x${opcode.toString(16)} failed with 0x${res.responseCode.toString(16)}",
            )
        }
    }

    companion object {
        const val OP_OPEN_SESSION = 0x1002
        const val OP_CLOSE_SESSION = 0x1003
        const val OP_GET_STORAGE_IDS = 0x1004
        const val OP_GET_STORAGE_INFO = 0x1005
        const val OP_GET_OBJECT_HANDLES = 0x1007
        const val OP_GET_OBJECT_INFO = 0x1008
        const val OP_GET_OBJECT = 0x1009
        const val OP_GET_THUMB = 0x100A
        const val OP_GET_OBJECT_PROP_VALUE = 0x9803
        const val OP_NIKON_GET_LARGE_THUMB = 0x90C4

        const val PROP_OBJECT_SIZE = 0xDC04

        const val RESP_OK = 0x2001
        const val RESP_OPERATION_NOT_SUPPORTED = 0x2005
        const val RESP_PARAMETER_NOT_SUPPORTED = 0x2006
        const val RESP_SESSION_ALREADY_OPEN = 0x201E

        const val FORMAT_ASSOCIATION = 0x3001

        fun readUint32Array(data: ByteArray): List<Int> {
            if (data.size < 4) return emptyList()
            val buf = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
            val count = buf.int
            val list = ArrayList<Int>(count)
            for (i in 0 until count) {
                if (buf.remaining() < 4) break
                list.add(buf.int)
            }
            return list
        }

        fun parseStorageInfo(storageId: Int, data: ByteArray): UsbStorageRecord? {
            if (data.size < 26) return null
            val buf = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
            buf.short // storageType
            buf.short // filesystemType
            buf.short // accessCapability
            val maxCapacity = buf.long
            val freeSpace = buf.long
            buf.int // freeSpaceInImages
            val desc = readPtpString(buf)
            val vol = readPtpString(buf)
            val label = when {
                desc.isNotBlank() -> desc.trim()
                vol.isNotBlank() -> vol.trim()
                else -> "存储槽 ${((storageId ushr 16) and 0xFFFF).coerceAtLeast(1)}"
            }
            return UsbStorageRecord(
                storageId = storageId,
                label = label,
                maxCapacityBytes = maxCapacity,
                freeSpaceBytes = freeSpace,
            )
        }

        fun parseObjectInfo(handle: Int, data: ByteArray): UsbMediaRecord? {
            if (data.size < 53) return null
            val buf = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
            val storageId = buf.int
            val formatCode = buf.short.toInt() and 0xFFFF
            buf.short // protectionStatus
            val sizeBytes = buf.int.toLong() and 0xFFFFFFFFL
            buf.short // thumbFormat
            buf.int // thumbCompressedSize
            buf.int // thumbPixWidth
            buf.int // thumbPixHeight
            val width = buf.int
            val height = buf.int
            buf.int // imageBitDepth
            buf.int // parentObject
            buf.short // associationType
            buf.int // associationDesc
            buf.int // sequenceNumber
            val filename = readPtpString(buf)
            return UsbMediaRecord(
                handle = handle,
                storageId = storageId,
                filename = filename,
                formatCode = formatCode,
                sizeBytes = sizeBytes,
                width = width,
                height = height,
            )
        }

        private fun readPtpString(buf: ByteBuffer): String {
            if (!buf.hasRemaining()) return ""
            val numChars = buf.get().toInt() and 0xFF
            if (numChars == 0) return ""
            val sb = StringBuilder(numChars)
            for (i in 0 until numChars) {
                if (buf.remaining() < 2) break
                val ch = buf.short.toInt() and 0xFFFF
                if (ch != 0) sb.append(ch.toChar())
            }
            return sb.toString()
        }
    }
}
