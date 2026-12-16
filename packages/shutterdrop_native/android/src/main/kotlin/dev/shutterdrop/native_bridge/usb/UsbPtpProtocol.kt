package dev.shutterdrop.native_bridge.usb

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Calendar
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicLong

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
    val captureTimestampMs: Long? = null,
)

data class UsbPtpResponse(
    val responseCode: Int,
    val params: List<Int>,
    val data: ByteArray,
)

class UsbTransferCancelledException(message: String = "USB transfer cancelled") : IOException(message)

/**
 * Multi-brand USB Still Image Class PTP/MTP engine with:
 * - Cross-container carryover framing buffer (never swallows trailing TYPE_RESPONSE bytes)
 * - USB ZLP (Zero-Length Packet, bulkIn == 0) boundary tolerance
 * - Unsigned 32-bit container length parsing + 64-bit object size & partial chunked reads
 *   (`0x101B` / MTP `0x95C1` / Nikon `0x9431`) for >=4 GiB videos and resumable downloads
 * - Fast cooperative cancellation (`cancelActiveTransfer`) with Class-Specific Cancel (`0x64`)
 * - CaptureDate parsing + `GetDeviceInfo` capability probing
 */
class UsbPtpProtocol(
    private val channel: UsbBulkChannel,
    chunkSize: Int = 256 * 1024,
) {
    private val alignedReadChunkSize: Int = run {
        val mps = channel.maxPacketSize.coerceAtLeast(64)
        val desired = maxOf(chunkSize, maxOf(mps * 4, 16 * 1024))
        val remainder = desired % mps
        if (remainder == 0) desired else desired + (mps - remainder)
    }

    private val carryBuf = ByteArray(alignedReadChunkSize)
    private var carryOffset = 0
    private var carryLen = 0

    private var nextTxId = 1
    private val lock = Any()
    private val transferSeq = AtomicLong(0L)
    private val cancelledUpToSeq = AtomicLong(0L)

    @Volatile
    private var activeTxId: Int = 0

    private var supportedOperations: Set<Int> = emptySet()
    private var cachedStorageIds: List<Int>? = null
    private val handlesByStorageCache = HashMap<Int, List<Int>>()
    private val objectInfoCache = HashMap<Int, UsbMediaRecord>()
    private val associationHandles = HashSet<Int>()

    val supportsGetPartialObject: Boolean
        get() = supportedOperations.isEmpty() || supportedOperations.contains(OP_GET_PARTIAL_OBJECT)

    val supportsAndroidGetPartialObject64: Boolean
        get() = supportedOperations.contains(OP_GET_PARTIAL_OBJECT_64)

    val supportsNikonGetPartialObjectEx: Boolean
        get() = supportedOperations.contains(OP_NIKON_GET_PARTIAL_OBJECT_EX)

    val supportsGetPartialObject64: Boolean
        get() = supportsAndroidGetPartialObject64 || supportsNikonGetPartialObjectEx

    val supportsNikonLargeThumb: Boolean
        get() = supportedOperations.isEmpty() || supportedOperations.contains(OP_NIKON_GET_LARGE_THUMB)

    val supportsNikonGetObjectSize: Boolean
        get() = supportedOperations.contains(OP_NIKON_GET_OBJECT_SIZE)

    /**
     * Allocates a monotonic generation token for an upcoming transfer before enqueueing on
     * a single-threaded executor. If [cancelActiveTransfer] is called while this transfer is
     * still queued, [isTransferCancelled] returns true immediately upon dequeue.
     */
    fun nextTransferToken(): Long = transferSeq.incrementAndGet()

    fun isTransferCancelled(token: Long): Boolean =
        token > 0L && token <= cancelledUpToSeq.get()

    fun cancelActiveTransfer() {
        while (true) {
            val target = maxOf(transferSeq.get(), 1L)
            val prev = cancelledUpToSeq.get()
            if (prev >= target) break
            if (cancelledUpToSeq.compareAndSet(prev, target)) break
        }
    }

    fun clearCancelFlag() {
        cancelledUpToSeq.set(0L)
    }

    @Throws(IOException::class)
    fun openSession(sessionId: Int = 1) {
        synchronized(lock) {
            carryOffset = 0
            carryLen = 0
            cancelledUpToSeq.set(0L)
            cachedStorageIds = null
            handlesByStorageCache.clear()
            objectInfoCache.clear()
            associationHandles.clear()
        }
        val res = sendCommand(OP_OPEN_SESSION, intArrayOf(sessionId))
        if (res.responseCode != RESP_OK && res.responseCode != RESP_SESSION_ALREADY_OPEN) {
            throw IOException("OpenSession failed: 0x${res.responseCode.toString(16)}")
        }
        probeDeviceCapabilities()
    }

    private fun probeDeviceCapabilities() {
        try {
            val infoRes = sendCommand(OP_GET_DEVICE_INFO)
            if (infoRes.responseCode == RESP_OK && infoRes.data.isNotEmpty()) {
                supportedOperations = parseSupportedOperations(infoRes.data)
            }
        } catch (_: Exception) {
            // Best-effort: fallback to permissive defaults if camera rejects GetDeviceInfo.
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
        return readUint32Array(res.data).also { cachedStorageIds = it }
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
    fun getObjectInfo(handle: Int): UsbMediaRecord? {
        handlesByStorageCache.clear()
        val res = sendCommandWithBusyRetry(OP_GET_OBJECT_INFO, intArrayOf(handle))
        if (res.responseCode != RESP_OK) return null
        var record = parseObjectInfo(handle, res.data) ?: return null
        if (record.formatCode == FORMAT_ASSOCIATION) {
            associationHandles.add(handle)
            return null
        }
        if (record.sizeBytes == 0xFFFFFFFFL) {
            val size64 = queryObjectSize64(handle)
            if (size64 != null && size64 > 0L) {
                record = record.copy(sizeBytes = size64)
            }
        }
        objectInfoCache[handle] = record
        return record
    }

    @Throws(IOException::class)
    private fun getCachedOrLoadObjectInfo(handle: Int): UsbMediaRecord? {
        if (associationHandles.contains(handle)) return null
        objectInfoCache[handle]?.let { return it }
        val res = sendCommandWithBusyRetry(OP_GET_OBJECT_INFO, intArrayOf(handle))
        if (res.responseCode != RESP_OK) return null
        var record = parseObjectInfo(handle, res.data) ?: return null
        if (record.formatCode == FORMAT_ASSOCIATION) {
            associationHandles.add(handle)
            return null
        }
        if (record.sizeBytes == 0xFFFFFFFFL) {
            val size64 = queryObjectSize64(handle)
            if (size64 != null && size64 > 0L) {
                record = record.copy(sizeBytes = size64)
            }
        }
        objectInfoCache[handle] = record
        return record
    }

    @Throws(IOException::class)
    private fun getCachedOrLoadHandles(storageId: Int, forceRefresh: Boolean): List<Int> {
        if (!forceRefresh) {
            handlesByStorageCache[storageId]?.let { return it }
        }
        return getObjectHandles(storageId).also { handlesByStorageCache[storageId] = it }
    }

    @Throws(IOException::class)
    fun listMedia(
        storageId: Int = 0xFFFFFFFF.toInt(),
        offset: Int = 0,
        limit: Int = 120,
    ): List<UsbMediaRecord> {
        if (limit <= 0) return emptyList()
        val forceRefresh = offset == 0
        if (forceRefresh) {
            handlesByStorageCache.clear()
        }

        // Dual-slot cameras (e.g. Nikon Z 5 Slot 1 + Slot 2) queried with allStorages (0xFFFFFFFF)
        // return all Slot 1 handles before Slot 2 handles; merge per-slot newest windows sorted by
        // captureTimestampMs descending so newest captures across both cards always appear first.
        if (storageId == 0xFFFFFFFF.toInt()) {
            val sids = cachedStorageIds ?: try {
                getStorageIds()
            } catch (_: Exception) {
                emptyList()
            }
            if (sids.size > 1) {
                val windowSize = offset + limit
                val candidates = ArrayList<UsbMediaRecord>(windowSize * sids.size)
                val seenHandles = HashSet<Int>(windowSize * sids.size)
                var activeSlots = 0
                for (sid in sids) {
                    val slotHandles = getCachedOrLoadHandles(sid, forceRefresh)
                    if (slotHandles.isEmpty()) continue
                    var collected = 0
                    for (i in slotHandles.indices.reversed()) {
                        val h = slotHandles[i]
                        if (!seenHandles.add(h)) continue
                        val rec = getCachedOrLoadObjectInfo(h) ?: continue
                        candidates.add(rec)
                        collected++
                        if (collected >= windowSize) break
                    }
                    if (collected > 0) {
                        activeSlots++
                    }
                }
                if (activeSlots > 1) {
                    candidates.sortWith { a, b ->
                        val ta = a.captureTimestampMs
                        val tb = b.captureTimestampMs
                        when {
                            ta != null && tb != null && ta != tb -> tb.compareTo(ta)
                            ta != null && tb == null -> -1
                            ta == null && tb != null -> 1
                            else -> {
                                val stemCmp = b.filename.substringBeforeLast('.')
                                    .compareTo(a.filename.substringBeforeLast('.'))
                                if (stemCmp != 0) {
                                    stemCmp
                                } else {
                                    (b.handle.toLong() and 0xFFFFFFFFL)
                                        .compareTo(a.handle.toLong() and 0xFFFFFFFFL)
                                }
                            }
                        }
                    }
                    if (offset >= candidates.size) return emptyList()
                    val end = minOf(offset + limit, candidates.size)
                    return ArrayList(candidates.subList(offset, end))
                }
                if (candidates.isNotEmpty()) {
                    if (offset >= candidates.size) return emptyList()
                    val end = minOf(offset + limit, candidates.size)
                    return ArrayList(candidates.subList(offset, end))
                }
            }
        }

        // Count offset and limit strictly in valid non-association media records so folder
        // association handles (0x3001) never shrink a page below limit or shift item offsets.
        val handles = getCachedOrLoadHandles(storageId, forceRefresh)
        if (offset >= handles.size) return emptyList()
        val results = ArrayList<UsbMediaRecord>(minOf(limit, handles.size))
        var validSeen = 0
        for (i in handles.indices.reversed()) {
            val h = handles[i]
            if (associationHandles.contains(h)) continue
            if (validSeen < offset && objectInfoCache.containsKey(h)) {
                validSeen++
                continue
            }
            val record = getCachedOrLoadObjectInfo(h) ?: continue
            if (validSeen < offset) {
                validSeen++
                continue
            }
            results.add(record)
            validSeen++
            if (results.size >= limit) break
        }
        return results
    }

    private fun queryObjectSize64(handle: Int): Long? {
        try {
            val res = sendCommand(OP_GET_OBJECT_PROP_VALUE, intArrayOf(handle, PROP_OBJECT_SIZE))
            if (res.responseCode == RESP_OK && res.data.size >= 8) {
                val size = ByteBuffer.wrap(res.data, 0, 8).order(ByteOrder.LITTLE_ENDIAN).long
                if (size > 0L) return size
            }
        } catch (_: Exception) {
        }
        if (supportsNikonGetObjectSize) {
            try {
                val res = sendCommand(OP_NIKON_GET_OBJECT_SIZE, intArrayOf(handle))
                if (res.responseCode == RESP_OK && res.data.size >= 8) {
                    val size = ByteBuffer.wrap(res.data, 0, 8).order(ByteOrder.LITTLE_ENDIAN).long
                    if (size > 0L) return size
                }
            } catch (_: Exception) {
            }
        }
        return null
    }

    @Throws(IOException::class)
    fun getThumbnail(handle: Int): ByteArray {
        val res = sendCommandWithBusyRetry(OP_GET_THUMB, intArrayOf(handle))
        assertOk(res, OP_GET_THUMB)
        return res.data
    }

    @Throws(IOException::class)
    fun getLargePreview(handle: Int): ByteArray {
        if (supportsNikonLargeThumb) {
            val res = sendCommandWithBusyRetry(OP_NIKON_GET_LARGE_THUMB, intArrayOf(handle))
            if (res.responseCode == RESP_OK && res.data.isNotEmpty()) {
                return res.data
            }
            if (res.responseCode == RESP_OPERATION_NOT_SUPPORTED ||
                res.responseCode == RESP_PARAMETER_NOT_SUPPORTED ||
                res.responseCode == RESP_NO_THUMBNAIL_PRESENT ||
                res.responseCode == RESP_GENERAL_ERROR ||
                (res.responseCode and 0xF000) == 0xA000
            ) {
                return getThumbnail(handle)
            }
            assertOk(res, OP_NIKON_GET_LARGE_THUMB)
            return res.data
        }
        return getThumbnail(handle)
    }

    @Throws(IOException::class)
    fun downloadObjectToStream(
        handle: Int,
        out: OutputStream,
        startOffset: Long = 0L,
        totalSize: Long = -1L,
        partialChunkSize: Int = DEFAULT_PARTIAL_CHUNK_BYTES,
        transferToken: Long = nextTransferToken(),
        onProgress: ((Long, Long) -> Unit)? = null,
    ): Long {
        if (isTransferCancelled(transferToken)) {
            throw UsbTransferCancelledException()
        }
        val resolvedSize = if (totalSize > 0L) {
            totalSize
        } else if (startOffset > 0L) {
            getObjectInfo(handle)?.sizeBytes ?: -1L
        } else {
            -1L
        }

        // ISO 15740 uses 0xFFFFFFFF (4 GiB - 1) as the overflow sentinel when
        // 64-bit size queries (0x9803 / Nikon 0x9421) are unsupported. Never use
        // bounded GetPartialObject against an unresolved sentinel or >=4 GiB files
        // will be silently truncated at 4,294,967,295 bytes.
        val isUnresolvedSizeSentinel = resolvedSize == 0xFFFFFFFFL
        // Standard 32-bit GetPartialObject (0x101B) supports unsigned offsets up to 4 GiB;
        // 64-bit extensions are preferred above 2 GiB when advertised and mandatory >= 4 GiB.
        val requires64Bit = resolvedSize >= 0x100000000L || startOffset > 0xFFFFFFFFL
        val canSafelyPartial = !isUnresolvedSizeSentinel &&
            supportsGetPartialObject &&
            (!requires64Bit || supportsGetPartialObject64)
        val usePartial = resolvedSize > 0L &&
            canSafelyPartial &&
            (startOffset > 0L || resolvedSize >= PARTIAL_THRESHOLD_BYTES)

        if (startOffset > 0L && (!usePartial || resolvedSize <= 0L || isUnresolvedSizeSentinel)) {
            throw IOException(
                "Camera does not support resumable partial read at offset=$startOffset (size=$resolvedSize)",
            )
        }

        if (usePartial) {
            return downloadObjectResumableInternal(
                handle = handle,
                out = out,
                startOffset = startOffset,
                totalSize = resolvedSize,
                initialChunkSize = partialChunkSize.coerceIn(256 * 1024, 8 * 1024 * 1024),
                transferToken = transferToken,
                onProgress = onProgress,
            )
        }

        var totalWritten = 0L
        val res = sendCommandStreamingZeroCopy(
            opcode = OP_GET_OBJECT,
            params = intArrayOf(handle),
            cancellable = true,
            transferToken = transferToken,
        ) { buf, off, len, total ->
            out.write(buf, off, len)
            totalWritten += len
            val reportedTotal = if (total > 0L) {
                total
            } else if (isUnresolvedSizeSentinel) {
                -1L
            } else {
                maxOf(resolvedSize, totalWritten)
            }
            onProgress?.invoke(len.toLong(), reportedTotal)
        }
        assertOk(res, OP_GET_OBJECT)
        return totalWritten
    }

    @Throws(IOException::class)
    private fun downloadObjectResumableInternal(
        handle: Int,
        out: OutputStream,
        startOffset: Long,
        totalSize: Long,
        initialChunkSize: Int,
        transferToken: Long,
        onProgress: ((Long, Long) -> Unit)?,
    ): Long {
        var offset = startOffset
        var totalWrittenThisRun = 0L
        var activeChunkSize = initialChunkSize
        var steppedDown = false

        while (offset < totalSize) {
            if (isTransferCancelled(transferToken)) {
                throw UsbTransferCancelledException()
            }
            val remaining = totalSize - offset
            val toRead = minOf(remaining, activeChunkSize.toLong()).toInt()
            val exceeds4GiB = offset > 0xFFFFFFFFL || (offset + toRead) > 0x100000000L
            if (exceeds4GiB && !supportsGetPartialObject64) {
                throw IOException("Camera does not support 64-bit GetPartialObject beyond 4 GiB")
            }

            val use64 = supportsGetPartialObject64 &&
                (offset > 0x7FFFFFFFL || (offset + toRead) > 0x7FFFFFFFL)
            val opcode: Int
            val params: IntArray
            if (use64 && supportsAndroidGetPartialObject64) {
                opcode = OP_GET_PARTIAL_OBJECT_64
                params = intArrayOf(
                    handle,
                    (offset and 0xFFFFFFFFL).toInt(),
                    ((offset ushr 32) and 0xFFFFFFFFL).toInt(),
                    toRead,
                )
            } else if (use64 && supportsNikonGetPartialObjectEx) {
                opcode = OP_NIKON_GET_PARTIAL_OBJECT_EX
                params = intArrayOf(
                    handle,
                    (offset and 0xFFFFFFFFL).toInt(),
                    ((offset ushr 32) and 0xFFFFFFFFL).toInt(),
                    toRead,
                    0,
                )
            } else {
                opcode = OP_GET_PARTIAL_OBJECT
                params = intArrayOf(handle, offset.toInt(), toRead)
            }

            var chunkReceived = 0L
            var retrySmallerChunk = false
            for (attempt in 0..DEVICE_BUSY_BACKOFFS_MS.size) {
                chunkReceived = 0L
                val res = sendCommandStreamingZeroCopy(
                    opcode = opcode,
                    params = params,
                    cancellable = true,
                    transferToken = transferToken,
                ) { buf, off, len, _ ->
                    out.write(buf, off, len)
                    chunkReceived += len
                    offset += len
                    totalWrittenThisRun += len
                    onProgress?.invoke(len.toLong(), totalSize)
                }

                if (res.responseCode == RESP_DEVICE_BUSY &&
                    chunkReceived == 0L &&
                    attempt < DEVICE_BUSY_BACKOFFS_MS.size &&
                    !isTransferCancelled(transferToken)
                ) {
                    try {
                        Thread.sleep(DEVICE_BUSY_BACKOFFS_MS[attempt])
                    } catch (_: InterruptedException) {
                        throw UsbTransferCancelledException()
                    }
                    continue
                }

                // If camera rejects GetPartialObject before sending any bytes on offset 0,
                // step down to 1 MiB once, or fall back to full GetObject if unsupported.
                if (chunkReceived == 0L &&
                    !steppedDown &&
                    activeChunkSize > 1024 * 1024 &&
                    (res.responseCode == RESP_INVALID_PARAMETER ||
                        res.responseCode == RESP_PARAMETER_NOT_SUPPORTED ||
                        res.responseCode == RESP_GENERAL_ERROR ||
                        res.responseCode == RESP_INCOMPLETE_TRANSFER)
                ) {
                    steppedDown = true
                    activeChunkSize = 1024 * 1024
                    retrySmallerChunk = true
                    break
                }

                if (chunkReceived == 0L &&
                    totalWrittenThisRun == 0L &&
                    startOffset == 0L &&
                    (res.responseCode == RESP_OPERATION_NOT_SUPPORTED ||
                        res.responseCode == RESP_PARAMETER_NOT_SUPPORTED)
                ) {
                    var fallbackWritten = 0L
                    val fallbackRes = sendCommandStreamingZeroCopy(
                        opcode = OP_GET_OBJECT,
                        params = intArrayOf(handle),
                        cancellable = true,
                        transferToken = transferToken,
                    ) { buf, off, len, total ->
                        out.write(buf, off, len)
                        fallbackWritten += len
                        onProgress?.invoke(len.toLong(), if (total > 0L) total else totalSize)
                    }
                    assertOk(fallbackRes, OP_GET_OBJECT)
                    return fallbackWritten
                }

                assertOk(res, opcode)
                break
            }

            if (retrySmallerChunk) continue
            if (chunkReceived == 0L) {
                throw IOException("USB camera returned 0 bytes at offset $offset/$totalSize")
            }
            if (chunkReceived < toRead && offset < totalSize && chunkReceived >= 256 * 1024) {
                activeChunkSize = chunkReceived.toInt()
            }
        }
        return totalWrittenThisRun
    }

    @Throws(IOException::class)
    private fun sendCommandWithBusyRetry(
        opcode: Int,
        params: IntArray = intArrayOf(),
    ): UsbPtpResponse {
        for (attempt in 0..DEVICE_BUSY_BACKOFFS_MS.size) {
            val res = sendCommand(opcode, params)
            if (res.responseCode == RESP_DEVICE_BUSY && attempt < DEVICE_BUSY_BACKOFFS_MS.size) {
                try {
                    Thread.sleep(DEVICE_BUSY_BACKOFFS_MS[attempt])
                } catch (_: InterruptedException) {
                    throw UsbTransferCancelledException()
                }
                continue
            }
            return res
        }
        return sendCommand(opcode, params)
    }

    @Throws(IOException::class)
    fun sendCommand(opcode: Int, params: IntArray = intArrayOf()): UsbPtpResponse {
        val out = ByteArrayOutputStream()
        val res = sendCommandStreamingZeroCopy(opcode, params, cancellable = false) { buf, off, len, _ ->
            out.write(buf, off, len)
        }
        return res.copy(data = out.toByteArray())
    }

    @Throws(IOException::class)
    fun sendCommandStreaming(
        opcode: Int,
        params: IntArray = intArrayOf(),
        onDataChunk: (ByteArray, Long) -> Unit,
    ): UsbPtpResponse {
        val token = nextTransferToken()
        return sendCommandStreamingZeroCopy(
            opcode = opcode,
            params = params,
            cancellable = true,
            transferToken = token,
        ) { buf, off, len, total ->
            onDataChunk(buf.copyOfRange(off, off + len), total)
        }
    }

    @Throws(IOException::class)
    fun sendCommandStreamingZeroCopy(
        opcode: Int,
        params: IntArray = intArrayOf(),
        cancellable: Boolean = false,
        transferToken: Long = 0L,
        onDataSlice: (ByteArray, Int, Int, Long) -> Unit,
    ): UsbPtpResponse {
        synchronized(lock) {
            if (cancellable && isTransferCancelled(transferToken)) {
                throw UsbTransferCancelledException()
            }
            val txId = nextTxId++
            activeTxId = txId
            val cmdBytes = UsbPtpContainer.command(opcode, txId, params).encode()
            val written = channel.bulkOut(cmdBytes)
            if (written != cmdBytes.size) {
                throw IOException("USB bulkOut short write: $written/${cmdBytes.size}")
            }

            val headerBytes = ByteArray(UsbPtpContainer.HEADER_SIZE)
            var sawDataForCurrentTx = false
            try {
                while (true) {
                    readFullyFromStream(headerBytes, 0, UsbPtpContainer.HEADER_SIZE, allowBoundaryZlp = true)
                    val headerBuf = ByteBuffer.wrap(headerBytes).order(ByteOrder.LITTLE_ENDIAN)
                    val totalLength = headerBuf.int.toLong() and 0xFFFFFFFFL
                    val type = headerBuf.short.toInt() and 0xFFFF
                    val code = headerBuf.short.toInt() and 0xFFFF
                    val respTxId = headerBuf.int

                    val isIndeterminateData =
                        type == UsbPtpContainer.TYPE_DATA && totalLength == 0xFFFFFFFFL
                    if (!isIndeterminateData && totalLength < UsbPtpContainer.HEADER_SIZE.toLong()) {
                        throw IOException("Invalid USB PTP container length: $totalLength")
                    }

                    when (type) {
                        UsbPtpContainer.TYPE_DATA -> {
                            if (respTxId in 1 until txId && !isIndeterminateData) {
                                // Late bounded DATA container from an earlier cancelled transaction:
                                // drain and discard its payload without delivering to caller.
                                val staleBytes = totalLength - UsbPtpContainer.HEADER_SIZE
                                drainBoundedDataPayload(
                                    expectedDataBytes = staleBytes,
                                    txId = txId,
                                    cancellable = cancellable,
                                    transferToken = transferToken,
                                )
                                continue
                            }
                            if (respTxId != txId) {
                                abortInFlightTransaction(txId)
                                throw IOException("Transaction ID mismatch in USB DATA: expected=$txId got=$respTxId")
                            }
                            sawDataForCurrentTx = true
                            try {
                                if (isIndeterminateData) {
                                    // Indeterminate >=4 GiB single-container stream: drain until
                                    // ZLP (n == 0) or a genuine USB short packet (len % maxPacketSize != 0).
                                    // Never terminate merely because len < alignedReadChunkSize, since
                                    // Linux/Android usbfs routinely returns 16 KiB aligned chunks.
                                    val mps = channel.maxPacketSize.coerceAtLeast(64)
                                    while (true) {
                                        if (cancellable && isTransferCancelled(transferToken)) {
                                            abortInFlightTransaction(txId)
                                            throw UsbTransferCancelledException()
                                        }
                                        if (carryOffset < carryLen) {
                                            val pktLen = carryLen
                                            val avail = carryLen - carryOffset
                                            onDataSlice(carryBuf, carryOffset, avail, -1L)
                                            carryOffset = 0
                                            carryLen = 0
                                            if (pktLen % mps != 0) break
                                            continue
                                        }
                                        val n = channel.bulkIn(carryBuf, alignedReadChunkSize)
                                        if (n == 0) break // ZLP ends indeterminate DATA phase
                                        onDataSlice(carryBuf, 0, n, -1L)
                                        if (n % mps != 0) break // True USB short packet
                                    }
                                } else {
                                    val expectedDataBytes = totalLength - UsbPtpContainer.HEADER_SIZE
                                    var totalPayloadRead = 0L
                                    var consecutiveZlps = 0

                                    while (totalPayloadRead < expectedDataBytes) {
                                        if (cancellable && isTransferCancelled(transferToken)) {
                                            abortInFlightTransaction(txId)
                                            throw UsbTransferCancelledException()
                                        }
                                        val remaining = expectedDataBytes - totalPayloadRead
                                        if (carryOffset < carryLen) {
                                            val take = minOf(remaining, (carryLen - carryOffset).toLong()).toInt()
                                            onDataSlice(carryBuf, carryOffset, take, expectedDataBytes)
                                            carryOffset += take
                                            totalPayloadRead += take
                                            consecutiveZlps = 0
                                            continue
                                        }

                                        // Always request a maxPacketSize-aligned chunk (alignedReadChunkSize)
                                        // so the USB host controller never suffers babble errors; any trailing
                                        // bytes belonging to the subsequent TYPE_RESPONSE stay in carryBuf.
                                        val n = channel.bulkIn(carryBuf, alignedReadChunkSize)
                                        if (n == 0) {
                                            consecutiveZlps++
                                            if (consecutiveZlps > 2) {
                                                throw IOException(
                                                    "Unexpected repeated ZLP during USB DATA at $totalPayloadRead/$expectedDataBytes",
                                                )
                                            }
                                            continue
                                        }
                                        consecutiveZlps = 0
                                        val take = minOf(remaining, n.toLong()).toInt()
                                        onDataSlice(carryBuf, 0, take, expectedDataBytes)
                                        totalPayloadRead += take
                                        if (take < n) {
                                            carryOffset = take
                                            carryLen = n
                                        } else {
                                            carryOffset = 0
                                            carryLen = 0
                                        }
                                    }
                                }
                            } catch (e: UsbTransferCancelledException) {
                                throw e
                            } catch (e: Exception) {
                                // Mid-stream sink or I/O failure (e.g. ENOSPC): abort & drain the
                                // in-flight PTP transaction so bulk-IN FIFO residue does not desync
                                // subsequent commands on the same USB session.
                                abortInFlightTransaction(txId)
                                throw e
                            }
                        }

                        UsbPtpContainer.TYPE_RESPONSE -> {
                            val payloadLen = (totalLength - UsbPtpContainer.HEADER_SIZE).toInt()
                            if (payloadLen < 0 || payloadLen > MAX_CONTROL_PAYLOAD_BYTES) {
                                throw IOException("Invalid USB RESPONSE payload length: $payloadLen")
                            }
                            val payload = if (payloadLen > 0) {
                                ByteArray(payloadLen).also {
                                    readFullyFromStream(it, 0, payloadLen, allowBoundaryZlp = false)
                                }
                            } else {
                                ByteArray(0)
                            }
                            if (respTxId in 1 until txId && !sawDataForCurrentTx) {
                                // Discard delayed RESPONSE (e.g. 0x201F Transaction Cancelled) from an
                                // earlier aborted transaction so the current transaction stays aligned.
                                continue
                            }
                            if (respTxId != txId) {
                                throw IOException("Transaction ID mismatch: expected=$txId got=$respTxId")
                            }
                            val container = UsbPtpContainer(type, code, respTxId, payload)
                            return UsbPtpResponse(
                                responseCode = code,
                                params = container.readParams(),
                                data = ByteArray(0),
                            )
                        }

                        UsbPtpContainer.TYPE_EVENT -> {
                            val payloadLen = (totalLength - UsbPtpContainer.HEADER_SIZE).toInt()
                            if (payloadLen > 0 && payloadLen <= MAX_CONTROL_PAYLOAD_BYTES) {
                                readFullyFromStream(ByteArray(payloadLen), 0, payloadLen, allowBoundaryZlp = false)
                            }
                            continue
                        }

                        else -> {
                            throw IOException("Unexpected USB PTP container type=$type")
                        }
                    }
                }
            } finally {
                activeTxId = 0
            }
        }
    }

    @Throws(IOException::class)
    private fun drainBoundedDataPayload(
        expectedDataBytes: Long,
        txId: Int,
        cancellable: Boolean,
        transferToken: Long,
    ) {
        var totalDrained = 0L
        var consecutiveZlps = 0
        while (totalDrained < expectedDataBytes) {
            if (cancellable && isTransferCancelled(transferToken)) {
                abortInFlightTransaction(txId)
                throw UsbTransferCancelledException()
            }
            val remaining = expectedDataBytes - totalDrained
            if (carryOffset < carryLen) {
                val take = minOf(remaining, (carryLen - carryOffset).toLong()).toInt()
                carryOffset += take
                totalDrained += take
                consecutiveZlps = 0
                if (carryOffset >= carryLen) {
                    carryOffset = 0
                    carryLen = 0
                }
                continue
            }
            val n = channel.bulkIn(carryBuf, alignedReadChunkSize)
            if (n < 0) {
                abortInFlightTransaction(txId)
                throw IOException(
                    "USB bulkIn failed ($n) while draining stale USB DATA at $totalDrained/$expectedDataBytes",
                )
            }
            if (n == 0) {
                consecutiveZlps++
                if (consecutiveZlps > 2) {
                    abortInFlightTransaction(txId)
                    throw IOException(
                        "Unexpected repeated ZLP draining stale USB DATA at $totalDrained/$expectedDataBytes",
                    )
                }
                continue
            }
            consecutiveZlps = 0
            val take = minOf(remaining, n.toLong()).toInt()
            totalDrained += take
            if (take < n) {
                carryOffset = take
                carryLen = n
            } else {
                carryOffset = 0
                carryLen = 0
            }
        }
    }

    /**
     * Sends USB Still Image Class-Specific Cancel Request (`bmRequestType=0x21, bRequest=0x64`)
     * and drains residual bulk-IN FIFO / polls `GetDeviceStatus (0x67)` so subsequent PTP
     * commands on the same USB session do not desynchronize.
     */
    private fun abortInFlightTransaction(txId: Int) {
        carryOffset = 0
        carryLen = 0
        try {
            val cancelPayload = ByteBuffer.allocate(6).order(ByteOrder.LITTLE_ENDIAN).apply {
                putShort(0x4001.toShort()) // CancelTransaction event code
                putInt(txId)
            }.array()
            channel.controlTransfer(
                requestType = 0x21,
                request = 0x64,
                value = 0,
                index = channel.interfaceNumber,
                buffer = cancelPayload,
                length = cancelPayload.size,
                timeoutMs = 1000,
            )
        } catch (_: Exception) {
        }

        // Best-effort drain of any buffered packets already queued by the camera.
        val drainBuf = ByteArray(minOf(alignedReadChunkSize, 65536))
        for (i in 0 until 8) {
            val n = try {
                channel.bulkIn(drainBuf, drainBuf.size, timeoutMs = 120)
            } catch (_: Exception) {
                -1
            }
            if (n <= 0) break
        }

        // Poll GetDeviceStatus (0xA1, 0x67) up to ~600 ms until camera returns OK / Cancelled.
        val statusBuf = ByteArray(64)
        for (attempt in 0 until 10) {
            val n = channel.controlTransfer(
                requestType = 0xA1,
                request = 0x67,
                value = 0,
                index = channel.interfaceNumber,
                buffer = statusBuf,
                length = statusBuf.size,
                timeoutMs = 300,
            )
            if (n >= 4) {
                val statusCode = (statusBuf[2].toInt() and 0xFF) or ((statusBuf[3].toInt() and 0xFF) shl 8)
                if (statusCode == RESP_OK || statusCode == RESP_TRANSACTION_CANCELLED) break
            } else {
                break
            }
            try {
                Thread.sleep(60)
            } catch (_: InterruptedException) {
                break
            }
        }

        // Post-status lightweight bulk-IN drain: flushes any delayed 0x201F (Transaction Cancelled)
        // response container emitted by Nikon Z bodies after finishing 0x64 cancel processing.
        for (i in 0 until 4) {
            val n = try {
                channel.bulkIn(drainBuf, drainBuf.size, timeoutMs = 80)
            } catch (_: Exception) {
                -1
            }
            if (n <= 0) break
        }
    }

    /**
     * Reads exactly [length] bytes into [dest] starting at [destOffset], pulling from [carryBuf]
     * first and leaving any excess bulk-IN bytes in [carryBuf] for the next container.
     * Tolerates up to 2 consecutive USB ZLP (`bulkIn == 0`) packets at container boundaries.
     */
    @Throws(IOException::class)
    private fun readFullyFromStream(
        dest: ByteArray,
        destOffset: Int,
        length: Int,
        allowBoundaryZlp: Boolean,
    ) {
        var written = 0
        var consecutiveZlps = 0
        while (written < length) {
            if (carryOffset < carryLen) {
                val take = minOf(length - written, carryLen - carryOffset)
                System.arraycopy(carryBuf, carryOffset, dest, destOffset + written, take)
                carryOffset += take
                written += take
                if (carryOffset >= carryLen) {
                    carryOffset = 0
                    carryLen = 0
                }
                continue
            }
            val n = channel.bulkIn(carryBuf, alignedReadChunkSize)
            if (n < 0) {
                throw IOException("USB bulkIn failed ($n) (written=$written/$length)")
            }
            if (n == 0) {
                if (allowBoundaryZlp && written == 0 && consecutiveZlps < 2) {
                    consecutiveZlps++
                    continue
                }
                throw IOException("USB bulkIn returned unexpected ZLP (written=$written/$length)")
            }
            consecutiveZlps = 0
            val take = minOf(length - written, n)
            System.arraycopy(carryBuf, 0, dest, destOffset + written, take)
            written += take
            if (take < n) {
                carryOffset = take
                carryLen = n
            } else {
                carryOffset = 0
                carryLen = 0
            }
        }
    }

    private fun assertOk(res: UsbPtpResponse, opcode: Int) {
        if (res.responseCode != RESP_OK) {
            throw IOException(
                "PTP op 0x${opcode.toString(16)} failed with 0x${res.responseCode.toString(16)}",
            )
        }
    }

    companion object {
        const val OP_GET_DEVICE_INFO = 0x1001
        const val OP_OPEN_SESSION = 0x1002
        const val OP_CLOSE_SESSION = 0x1003
        const val OP_GET_STORAGE_IDS = 0x1004
        const val OP_GET_STORAGE_INFO = 0x1005
        const val OP_GET_OBJECT_HANDLES = 0x1007
        const val OP_GET_OBJECT_INFO = 0x1008
        const val OP_GET_OBJECT = 0x1009
        const val OP_GET_THUMB = 0x100A
        const val OP_GET_PARTIAL_OBJECT = 0x101B
        const val OP_NIKON_GET_LARGE_THUMB = 0x90C4
        const val OP_NIKON_GET_OBJECT_SIZE = 0x9421
        const val OP_NIKON_GET_PARTIAL_OBJECT_EX = 0x9431
        const val OP_GET_PARTIAL_OBJECT_64 = 0x95C1
        const val OP_GET_OBJECT_PROP_VALUE = 0x9803

        const val PROP_OBJECT_SIZE = 0xDC04

        const val RESP_OK = 0x2001
        const val RESP_GENERAL_ERROR = 0x2002
        const val RESP_OPERATION_NOT_SUPPORTED = 0x2005
        const val RESP_PARAMETER_NOT_SUPPORTED = 0x2006
        const val RESP_INCOMPLETE_TRANSFER = 0x2007
        const val RESP_NO_THUMBNAIL_PRESENT = 0x200A
        const val RESP_DEVICE_BUSY = 0x2019
        const val RESP_INVALID_PARAMETER = 0x201D
        const val RESP_SESSION_ALREADY_OPEN = 0x201E
        const val RESP_TRANSACTION_CANCELLED = 0x201F

        const val FORMAT_ASSOCIATION = 0x3001

        const val DEFAULT_PARTIAL_CHUNK_BYTES = 4 * 1024 * 1024
        const val PARTIAL_THRESHOLD_BYTES = 16L * 1024L * 1024L
        private const val MAX_CONTROL_PAYLOAD_BYTES = 4 * 1024 * 1024
        private val DEVICE_BUSY_BACKOFFS_MS = longArrayOf(120L, 280L, 600L, 1200L)

        fun readUint32Array(data: ByteArray): List<Int> {
            if (data.size < 4) return emptyList()
            val buf = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
            val count = buf.int
            if (count <= 0) return emptyList()
            val safeCount = minOf(count, buf.remaining() / 4)
            val list = ArrayList<Int>(safeCount)
            for (i in 0 until safeCount) {
                list.add(buf.int)
            }
            return list
        }

        internal fun parseSupportedOperations(data: ByteArray): Set<Int> {
            if (data.size < 16) return emptySet()
            return try {
                val buf = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
                buf.short // standardVersion
                buf.int // vendorExtensionId
                buf.short // vendorExtensionVersion
                readPtpString(buf) // vendorExtensionDesc
                buf.short // functionalMode
                if (buf.remaining() < 4) return emptySet()
                val opCount = buf.int
                if (opCount <= 0) return emptySet()
                val safeCount = minOf(opCount, buf.remaining() / 2)
                val ops = HashSet<Int>(safeCount)
                for (i in 0 until safeCount) {
                    ops.add(buf.short.toInt() and 0xFFFF)
                }
                ops
            } catch (_: Exception) {
                emptySet()
            }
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
            val captureDateStr = readPtpString(buf)
            val modifyDateStr = readPtpString(buf)
            val captureMs = parsePtpDateTimeMillis(captureDateStr)
                ?: parsePtpDateTimeMillis(modifyDateStr)
            return UsbMediaRecord(
                handle = handle,
                storageId = storageId,
                filename = filename,
                formatCode = formatCode,
                sizeBytes = sizeBytes,
                width = width,
                height = height,
                captureTimestampMs = captureMs,
            )
        }

        /**
         * Parses PTP ISO-8601 basic datetime strings such as `20261212T193102`,
         * `20261212T193102.0`, or `20261212T193102Z` into epoch milliseconds.
         * Matches Dart's `CameraMediaItem.parsePtpDateTime` local-time semantics
         * when no explicit UTC suffix is present (standard Nikon camera behavior).
         */
        internal fun parsePtpDateTimeMillis(raw: String?): Long? {
            val s = raw?.trim().orEmpty()
            if (s.length < 15 || s[8] != 'T') return null
            val year = s.substring(0, 4).toIntOrNull() ?: return null
            val month = s.substring(4, 6).toIntOrNull() ?: return null
            val day = s.substring(6, 8).toIntOrNull() ?: return null
            val hour = s.substring(9, 11).toIntOrNull() ?: return null
            val minute = s.substring(11, 13).toIntOrNull() ?: return null
            val second = s.substring(13, 15).toIntOrNull() ?: return null
            if (year < 1970 || month !in 1..12 || day !in 1..31 ||
                hour !in 0..23 || minute !in 0..59 || second !in 0..59
            ) {
                return null
            }
            val isUtc = s.endsWith("Z", ignoreCase = true)
            val cal = if (isUtc) {
                Calendar.getInstance(TimeZone.getTimeZone("UTC"))
            } else {
                Calendar.getInstance()
            }
            cal.isLenient = false
            cal.set(Calendar.YEAR, year)
            cal.set(Calendar.MONTH, month - 1)
            cal.set(Calendar.DAY_OF_MONTH, day)
            cal.set(Calendar.HOUR_OF_DAY, hour)
            cal.set(Calendar.MINUTE, minute)
            cal.set(Calendar.SECOND, second)
            cal.set(Calendar.MILLISECOND, 0)
            return try {
                cal.timeInMillis
            } catch (_: Exception) {
                null
            }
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
