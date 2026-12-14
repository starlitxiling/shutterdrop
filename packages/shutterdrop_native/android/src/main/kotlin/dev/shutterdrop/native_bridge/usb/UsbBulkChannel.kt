package dev.shutterdrop.native_bridge.usb

import java.io.IOException

interface UsbBulkChannel {
    val maxPacketSize: Int

    val interfaceNumber: Int
        get() = 0

    @Throws(IOException::class)
    fun bulkOut(bytes: ByteArray, length: Int = bytes.size, timeoutMs: Int = 5000): Int

    @Throws(IOException::class)
    fun bulkIn(buffer: ByteArray, maxLength: Int = buffer.size, timeoutMs: Int = 10000): Int

    fun controlTransfer(
        requestType: Int,
        request: Int,
        value: Int,
        index: Int,
        buffer: ByteArray?,
        length: Int,
        timeoutMs: Int = 1000,
    ): Int = -1

    fun close()
}
