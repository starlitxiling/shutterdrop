package dev.shutterdrop.native_bridge.usb

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.ArrayDeque

private class FakeUsbBulkChannel(
    override val maxPacketSize: Int = 512,
    private val coalesceDataAndResponse: Boolean = false,
    private val emitBoundaryZlp: Boolean = false,
    private val indeterminateGetObject: Boolean = false,
    private val largePreviewResponseCode: Int = UsbPtpProtocol.RESP_OPERATION_NOT_SUPPORTED,
) : UsbBulkChannel {
    private val inChunks = ArrayDeque<ByteArray>()
    private val fakePayload = ByteArray(700_000) { idx -> (idx * 31 and 0xFF).toByte() }
    private val fakeThumb = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x01, 0x02, 0xFF.toByte(), 0xD9.toByte())
    var partialCalls = 0
    var lastPartialOffset = -1L
    var cancelControlTransfers = 0

    fun expectedObjectBytes(): ByteArray = fakePayload

    override fun controlTransfer(
        requestType: Int,
        request: Int,
        value: Int,
        index: Int,
        buffer: ByteArray?,
        length: Int,
        timeoutMs: Int,
    ): Int {
        if (requestType == 0x21 && request == 0x64) {
            cancelControlTransfers++
            return length
        }
        if (requestType == 0xA1 && request == 0x67 && buffer != null && buffer.size >= 4) {
            buffer[0] = 4
            buffer[1] = 0
            buffer[2] = 0x01
            buffer[3] = 0x20 // RESP_OK
            return 4
        }
        return -1
    }

    override fun bulkOut(bytes: ByteArray, length: Int, timeoutMs: Int): Int {
        val cmd = UsbPtpContainer.decode(bytes.copyOf(length))
        val txId = cmd.transactionId

        when (cmd.code) {
            UsbPtpProtocol.OP_OPEN_SESSION -> {
                enqueue(UsbPtpContainer(UsbPtpContainer.TYPE_RESPONSE, UsbPtpProtocol.RESP_OK, txId, ByteArray(0)))
            }

            UsbPtpProtocol.OP_GET_DEVICE_INFO -> {
                enqueueDataAndOk(
                    txId,
                    encodeDeviceInfo(
                        intArrayOf(
                            UsbPtpProtocol.OP_OPEN_SESSION,
                            UsbPtpProtocol.OP_GET_STORAGE_IDS,
                            UsbPtpProtocol.OP_GET_OBJECT_INFO,
                            UsbPtpProtocol.OP_GET_OBJECT,
                            UsbPtpProtocol.OP_GET_THUMB,
                            UsbPtpProtocol.OP_GET_PARTIAL_OBJECT,
                            UsbPtpProtocol.OP_GET_PARTIAL_OBJECT_64,
                            UsbPtpProtocol.OP_NIKON_GET_LARGE_THUMB,
                        ),
                    ),
                )
            }

            UsbPtpProtocol.OP_GET_STORAGE_IDS -> {
                enqueueDataAndOk(txId, encodeUint32Array(intArrayOf(0x00010001, 0x00020001)))
            }

            UsbPtpProtocol.OP_GET_STORAGE_INFO -> {
                val sid = cmd.readParams().first()
                val label = if (sid == 0x00010001) "内置 1TB SSD" else "CFexpress Type B"
                enqueueDataAndOk(txId, encodeStorageInfo(label))
            }

            UsbPtpProtocol.OP_GET_OBJECT_HANDLES -> {
                enqueueDataAndOk(txId, encodeUint32Array(intArrayOf(0x48010001, 0x48010002)))
            }

            UsbPtpProtocol.OP_GET_OBJECT_INFO -> {
                val handle = cmd.readParams().first()
                val isLarge64 = handle == 0x48010002
                val name = if (isLarge64) "B000101.3FR" else "B000101.JPG"
                val size32 = if (isLarge64) 0xFFFFFFFF.toInt() else fakePayload.size
                enqueueDataAndOk(
                    txId,
                    encodeObjectInfo(0x00010001, 0x3800, size32, name, "20261212T193102"),
                )
            }

            UsbPtpProtocol.OP_GET_OBJECT_PROP_VALUE -> {
                val buf = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
                buf.putLong(5_000_000_000L)
                enqueueDataAndOk(txId, buf.array())
            }

            UsbPtpProtocol.OP_GET_THUMB -> {
                enqueueDataAndOk(txId, fakeThumb)
            }

            UsbPtpProtocol.OP_NIKON_GET_LARGE_THUMB -> {
                enqueue(
                    UsbPtpContainer(
                        UsbPtpContainer.TYPE_RESPONSE,
                        largePreviewResponseCode,
                        txId,
                        ByteArray(0),
                    ),
                )
            }

            UsbPtpProtocol.OP_GET_OBJECT -> {
                if (indeterminateGetObject) {
                    // Simulate >=4 GiB indeterminate (0xFFFFFFFF) TYPE_DATA container split into
                    // 16 KiB usbfs-sized bulk-IN transfers ending with a USB short packet.
                    val payload = ByteArray(40_000) { idx -> (idx * 17 and 0xFF).toByte() }
                    val container = ByteBuffer.allocate(12 + payload.size).order(ByteOrder.LITTLE_ENDIAN)
                        .putInt(0xFFFFFFFF.toInt())
                        .putShort(UsbPtpContainer.TYPE_DATA.toShort())
                        .putShort(UsbPtpProtocol.OP_GET_OBJECT.toShort())
                        .putInt(txId)
                        .put(payload)
                        .array()
                    var off = 0
                    while (off < container.size) {
                        val end = minOf(off + 16384, container.size)
                        inChunks.addLast(container.copyOfRange(off, end))
                        off = end
                    }
                    inChunks.addLast(
                        UsbPtpContainer(
                            UsbPtpContainer.TYPE_RESPONSE,
                            UsbPtpProtocol.RESP_OK,
                            txId,
                            ByteArray(0),
                        ).encode(),
                    )
                } else {
                    enqueueDataAndOk(txId, fakePayload, splitSize = 65536)
                }
            }

            UsbPtpProtocol.OP_GET_PARTIAL_OBJECT -> {
                val params = cmd.readParams()
                val offset = params[1].toLong() and 0xFFFFFFFFL
                val maxLen = params[2]
                partialCalls++
                lastPartialOffset = offset
                val start = offset.toInt().coerceIn(0, fakePayload.size)
                val end = (start + maxLen).coerceIn(start, fakePayload.size)
                enqueueDataAndOk(txId, fakePayload.copyOfRange(start, end), splitSize = 65536)
            }

            else -> {
                enqueue(
                    UsbPtpContainer(
                        UsbPtpContainer.TYPE_RESPONSE,
                        UsbPtpProtocol.RESP_OPERATION_NOT_SUPPORTED,
                        txId,
                        ByteArray(0),
                    ),
                )
            }
        }
        return length
    }

    override fun bulkIn(buffer: ByteArray, maxLength: Int, timeoutMs: Int): Int {
        val next = inChunks.pollFirst() ?: return -1
        if (next.isEmpty()) return 0 // Simulate USB ZLP
        if (next.size <= maxLength) {
            System.arraycopy(next, 0, buffer, 0, next.size)
            return next.size
        }
        System.arraycopy(next, 0, buffer, 0, maxLength)
        inChunks.addFirst(next.copyOfRange(maxLength, next.size))
        return maxLength
    }

    override fun close() {}

    private fun enqueue(container: UsbPtpContainer) {
        inChunks.addLast(container.encode())
    }

    private fun enqueueDataAndOk(txId: Int, data: ByteArray, splitSize: Int = 4096) {
        val full = UsbPtpContainer(UsbPtpContainer.TYPE_DATA, 0, txId, data).encode()
        val resp = UsbPtpContainer(UsbPtpContainer.TYPE_RESPONSE, UsbPtpProtocol.RESP_OK, txId, ByteArray(0)).encode()
        if (coalesceDataAndResponse) {
            val merged = ByteArray(full.size + resp.size)
            System.arraycopy(full, 0, merged, 0, full.size)
            System.arraycopy(resp, 0, merged, full.size, resp.size)
            inChunks.addLast(merged)
            return
        }
        var offset = 0
        while (offset < full.size) {
            val end = minOf(offset + splitSize, full.size)
            inChunks.addLast(full.copyOfRange(offset, end))
            offset = end
        }
        if (emitBoundaryZlp) {
            inChunks.addLast(ByteArray(0))
        }
        inChunks.addLast(resp)
    }

    private fun encodeDeviceInfo(ops: IntArray): ByteArray {
        val buf = ByteBuffer.allocate(64 + ops.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        buf.putShort(100)
        buf.putInt(0)
        buf.putShort(100)
        buf.put(0) // vendorExtensionDesc empty
        buf.putShort(0) // functionalMode
        buf.putInt(ops.size)
        for (op in ops) buf.putShort(op.toShort())
        return buf.array().copyOf(buf.position())
    }

    private fun encodeUint32Array(values: IntArray): ByteArray {
        val buf = ByteBuffer.allocate(4 + values.size * 4).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(values.size)
        for (v in values) buf.putInt(v)
        return buf.array()
    }

    private fun encodeStorageInfo(desc: String): ByteArray {
        val buf = ByteBuffer.allocate(128).order(ByteOrder.LITTLE_ENDIAN)
        buf.putShort(4)
        buf.putShort(2)
        buf.putShort(0)
        buf.putLong(1_000_000_000_000L)
        buf.putLong(700_000_000_000L)
        buf.putInt(2500)
        buf.put((desc.length + 1).toByte())
        for (ch in desc) buf.putShort(ch.code.toShort())
        buf.putShort(0)
        buf.put(0) // volumeLabel
        return buf.array().copyOf(buf.position())
    }

    private fun encodeObjectInfo(
        storageId: Int,
        format: Int,
        size: Int,
        filename: String,
        captureDate: String = "",
    ): ByteArray {
        val buf = ByteBuffer.allocate(256).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(storageId)
        buf.putShort(format.toShort())
        buf.putShort(0)
        buf.putInt(size)
        buf.putShort(0x3801.toShort())
        buf.putInt(0)
        buf.putInt(160)
        buf.putInt(120)
        buf.putInt(11656)
        buf.putInt(8742)
        buf.putInt(24)
        buf.putInt(0)
        buf.putShort(0)
        buf.putInt(0)
        buf.putInt(0)
        buf.put((filename.length + 1).toByte())
        for (ch in filename) buf.putShort(ch.code.toShort())
        buf.putShort(0)
        if (captureDate.isEmpty()) {
            buf.put(0)
        } else {
            buf.put((captureDate.length + 1).toByte())
            for (ch in captureDate) buf.putShort(ch.code.toShort())
            buf.putShort(0)
        }
        buf.put(0) // modificationDate
        buf.put(0) // keywords
        return buf.array().copyOf(buf.position())
    }
}

class UsbPtpProtocolTest {
    @Test
    fun `enumerates multi-brand storages, resolves 64-bit size, and streams cleanly`() {
        val channel = FakeUsbBulkChannel()
        val proto = UsbPtpProtocol(channel, chunkSize = 131072)

        proto.openSession()
        val storages = proto.getStorages()
        assertEquals(listOf("内置 1TB SSD", "CFexpress Type B"), storages.map { it.label })

        val media = proto.listMedia()
        assertEquals(2, media.size)
        assertEquals("B000101.3FR", media[0].filename)
        assertEquals(5_000_000_000L, media[0].sizeBytes)
        assertEquals("B000101.JPG", media[1].filename)

        val out = ByteArrayOutputStream()
        var reportedProgress = 0L
        proto.downloadObjectToStream(0x48010001, out) { bytes, total ->
            reportedProgress += bytes
            assertTrue(total > 0)
        }
        assertArrayEquals(channel.expectedObjectBytes(), out.toByteArray())
        assertEquals(channel.expectedObjectBytes().size.toLong(), reportedProgress)
    }

    @Test
    fun `falls back to getThumbnail when getLargePreview is unsupported`() {
        val channel = FakeUsbBulkChannel()
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val thumb = proto.getLargePreview(0x48010001)
        assertEquals(0xFF.toByte(), thumb[0])
        assertEquals(0xD8.toByte(), thumb[1])
    }

    @Test
    fun `handles coalesced DATA+RESPONSE without dropping response header and parses CaptureDate`() {
        val channel = FakeUsbBulkChannel(coalesceDataAndResponse = true)
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val media = proto.listMedia()
        assertEquals(2, media.size)
        assertNotNull(media[0].captureTimestampMs)
        assertTrue(media[0].captureTimestampMs!! > 1_700_000_000_000L)
    }

    @Test
    fun `tolerates USB ZLP zero-length packets at container boundaries`() {
        val channel = FakeUsbBulkChannel(emitBoundaryZlp = true)
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val out = ByteArrayOutputStream()
        proto.downloadObjectToStream(0x48010001, out)
        assertArrayEquals(channel.expectedObjectBytes(), out.toByteArray())
    }

    @Test
    fun `resumes download cleanly from mid-file startOffset via GetPartialObject`() {
        val channel = FakeUsbBulkChannel()
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val startOffset = 262_144L
        val expected = channel.expectedObjectBytes()
        val out = ByteArrayOutputStream()
        val written = proto.downloadObjectToStream(
            handle = 0x48010001,
            out = out,
            startOffset = startOffset,
            totalSize = expected.size.toLong(),
            partialChunkSize = 262_144,
        )

        assertTrue(channel.partialCalls >= 2)
        assertEquals(expected.size.toLong() - startOffset, written)
        assertArrayEquals(
            expected.copyOfRange(startOffset.toInt(), expected.size),
            out.toByteArray(),
        )
    }

    @Test
    fun `falls back cleanly on 0x200A NoThumbnailPresent`() {
        val channel = FakeUsbBulkChannel(
            largePreviewResponseCode = UsbPtpProtocol.RESP_NO_THUMBNAIL_PRESENT,
        )
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val thumb = proto.getLargePreview(0x48010001)
        assertEquals(0xFF.toByte(), thumb[0])
        assertEquals(0xD8.toByte(), thumb[1])
    }

    @Test
    fun `cancels transfer cleanly and sends class-specific cancel request`() {
        val channel = FakeUsbBulkChannel()
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val out = ByteArrayOutputStream()
        try {
            proto.downloadObjectToStream(0x48010001, out) { _, _ ->
                proto.cancelActiveTransfer()
            }
            fail("Expected UsbTransferCancelledException")
        } catch (_: UsbTransferCancelledException) {
            assertTrue(channel.cancelControlTransfers >= 1)
        }
    }

    @Test
    fun `permissionAction uses packageName so debug and release do not collide`() {
        assertEquals(
            "dev.shutterdrop.app.debug.USB_PERMISSION",
            AndroidUsbBulkChannel.permissionAction("dev.shutterdrop.app.debug"),
        )
    }

    @Test
    fun `streams indeterminate 0xFFFFFFFF container across multiple 16 KiB usbfs chunks until short packet`() {
        val channel = FakeUsbBulkChannel(indeterminateGetObject = true)
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val expected = ByteArray(40_000) { idx -> (idx * 17 and 0xFF).toByte() }
        val out = ByteArrayOutputStream()
        // Use OP_GET_OBJECT directly (totalSize = -1) to exercise indeterminate TYPE_DATA container.
        val written = proto.downloadObjectToStream(0x48010001, out, startOffset = 0L, totalSize = -1L)
        assertEquals(expected.size.toLong(), written)
        assertArrayEquals(expected, out.toByteArray())
    }

    @Test
    fun `queued transfer token cancelled before start aborts immediately without reading`() {
        val channel = FakeUsbBulkChannel()
        val proto = UsbPtpProtocol(channel)
        proto.openSession()

        val queuedToken = proto.nextTransferToken()
        proto.cancelActiveTransfer()
        val out = ByteArrayOutputStream()
        try {
            proto.downloadObjectToStream(
                handle = 0x48010001,
                out = out,
                transferToken = queuedToken,
            )
            fail("Expected UsbTransferCancelledException for pre-cancelled queued transfer")
        } catch (_: UsbTransferCancelledException) {
            assertEquals(0, out.size())
        }
    }
}
