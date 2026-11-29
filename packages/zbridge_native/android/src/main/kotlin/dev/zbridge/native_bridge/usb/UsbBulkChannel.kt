package dev.zbridge.native_bridge.usb

import java.io.IOException

/**
 * Abstraction over Android `UsbDeviceConnection.bulkTransfer` so [UsbPtpProtocol]
 * can be thoroughly unit-tested on JVM without physical USB hardware.
 */
interface UsbBulkChannel {
    val maxPacketSize: Int

    @Throws(IOException::class)
    fun bulkOut(bytes: ByteArray, length: Int = bytes.size, timeoutMs: Int = 5000): Int

    @Throws(IOException::class)
    fun bulkIn(buffer: ByteArray, maxLength: Int = buffer.size, timeoutMs: Int = 10000): Int

    fun close()
}
