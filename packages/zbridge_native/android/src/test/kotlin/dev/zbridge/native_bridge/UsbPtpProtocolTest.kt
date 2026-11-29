package dev.zbridge.native_bridge.usb

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.ArrayDeque

private class FakeUsbBulkChannel(
    override val maxPacketSize: Int = 512,
) : UsbBulkChannel {
    private val inChunks = ArrayDeque<ByteArray>()
    private val outLog = mutableListOf<UsbPtpContainer>()

    private val fakePayload = ByteArray(700_000) { idx -> (idx * 31 and 0xFF).toByte() }
    private val fakeThumb = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x01, 0x02, 0xFF.toByte(), 0xD9.toByte())

    fun expectedObjectBytes(): ByteArray = fakePayload

    override fun bulkOut(bytes: ByteArray, length: Int, timeoutMs: Int): Int {
        val cmd = UsbPtpContainer.decode(bytes.copyOf(length))
        outLog.add(cmd)
        val txId = cmd.transactionId

        when (cmd.code) {
            UsbPtpProtocol.OP_OPEN_SESSION -> {
                enqueue(UsbPtpContainer(UsbPtpContainer.TYPE_RESPONSE, UsbPtpProtocol.RESP_OK, txId, ByteArray(0)))
            }

            UsbPtpProtocol.OP_GET_STORAGE_IDS -> {
                val data = encodeUint32Array(intArrayOf(0x00010001, 0x00020001))
                enqueueDataAndOk(txId, data)
            }

            UsbPtpProtocol.OP_GET_OBJECT_HANDLES -> {
                val data = encodeUint32Array(intArrayOf(0x29190001, 0x29190002))
                enqueueDataAndOk(txId, data)
            }

            UsbPtpProtocol.OP_GET_OBJECT_INFO -> {
                val handle = cmd.readParams().first()
                val name = if (handle == 0x29190001) "DSC_0401.JPG" else "DSC_0402.NEF"
                val data = encodeObjectInfo(0x00010001, 0x3801, fakePayload.size, name)
                enqueueDataAndOk(txId, data)
            }

            UsbPtpProtocol.OP_GET_THUMB -> {
                enqueueDataAndOk(txId, fakeThumb)
            }

            UsbPtpProtocol.OP_NIKON_GET_LARGE_THUMB -> {
                enqueue(
                    UsbPtpContainer(
                        UsbPtpContainer.TYPE_RESPONSE,
                        UsbPtpProtocol.RESP_OPERATION_NOT_SUPPORTED,
                        txId,
                        ByteArray(0),
                    ),
                )
            }

            UsbPtpProtocol.OP_GET_OBJECT -> {
                enqueueDataAndOk(txId, fakePayload, splitSize = 65536)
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
        var offset = 0
        while (offset < full.size) {
            val end = minOf(offset + splitSize, full.size)
            inChunks.addLast(full.copyOfRange(offset, end))
            offset = end
        }
        inChunks.addLast(
            UsbPtpContainer(UsbPtpContainer.TYPE_RESPONSE, UsbPtpProtocol.RESP_OK, txId, ByteArray(0)).encode(),
        )
    }

    private fun encodeUint32Array(values: IntArray): ByteArray {
        val buf = ByteBuffer.allocate(4 + values.size * 4).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(values.size)
        for (v in values) buf.putInt(v)
        return buf.array()
    }

    private fun encodeObjectInfo(storageId: Int, format: Int, size: Int, filename: String): ByteArray {
        val buf = ByteBuffer.allocate(128).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(storageId)
        buf.putShort(format.toShort())
        buf.putShort(0)
        buf.putInt(size)
        buf.putShort(0x3801.toShort())
        buf.putInt(0)
        buf.putInt(160)
        buf.putInt(120)
        buf.putInt(6016)
        buf.putInt(4016)
        buf.putInt(24)
        buf.putInt(0)
        buf.putShort(0)
        buf.putInt(0)
        buf.putInt(0)
        buf.put((filename.length + 1).toByte())
        for (ch in filename) buf.putShort(ch.code.toShort())
        buf.putShort(0)
        buf.put(0) // captureDate
        buf.put(0) // modDate
        buf.put(0) // keywords
        return buf.array().copyOf(buf.position())
    }
}

class UsbPtpProtocolTest {
    @Test
    fun `enumerates dual Z5 slots and streams large object cleanly`() {
        val channel = FakeUsbBulkChannel()
        val proto = UsbPtpProtocol(channel, chunkSize = 131072)

        proto.openSession()
        val storages = proto.getStorageIds()
        assertEquals(listOf(0x00010001, 0x00020001), storages)

        val media = proto.listMedia()
        assertEquals(2, media.size)
        // Newest-first reversed handles
        assertEquals("DSC_0402.NEF", media[0].filename)
        assertEquals("DSC_0401.JPG", media[1].filename)

        val out = ByteArrayOutputStream()
        var reportedProgress = 0L
        proto.downloadObjectToStream(0x29190002, out) { bytes, total ->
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

        val thumb = proto.getLargePreview(0x29190001)
        assertEquals(0xFF.toByte(), thumb[0])
        assertEquals(0xD8.toByte(), thumb[1])
    }
}
