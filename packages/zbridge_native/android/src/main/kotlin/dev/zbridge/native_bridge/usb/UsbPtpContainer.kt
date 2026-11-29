package dev.zbridge.native_bridge.usb

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Pure-Kotlin USB Still Image Class (PTP) 12-byte container codec.
 *
 * Container layout (little-endian):
 * - [0..3] uint32 totalLength (12 + payload.size)
 * - [4..5] uint16 containerType (1=Command, 2=Data, 3=Response, 4=Event)
 * - [6..7] uint16 code (opcode / responseCode / eventCode)
 * - [8..11] uint32 transactionId
 * - [12..] uint8[] payload (or uint32 params for Command/Response)
 */
data class UsbPtpContainer(
    val type: Int,
    val code: Int,
    val transactionId: Int,
    val payload: ByteArray,
) {
    fun encode(): ByteArray {
        val totalLen = HEADER_SIZE + payload.size
        val buf = ByteBuffer.allocate(totalLen).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(totalLen)
        buf.putShort(type.toShort())
        buf.putShort(code.toShort())
        buf.putInt(transactionId)
        if (payload.isNotEmpty()) {
            buf.put(payload)
        }
        return buf.array()
    }

    fun readParams(): List<Int> {
        val count = payload.size / 4
        if (count == 0) return emptyList()
        val buf = ByteBuffer.wrap(payload).order(ByteOrder.LITTLE_ENDIAN)
        return List(count) { buf.int }
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is UsbPtpContainer) return false
        return type == other.type &&
            code == other.code &&
            transactionId == other.transactionId &&
            payload.contentEquals(other.payload)
    }

    override fun hashCode(): Int {
        var result = type
        result = 31 * result + code
        result = 31 * result + transactionId
        result = 31 * result + payload.contentHashCode()
        return result
    }

    companion object {
        const val HEADER_SIZE = 12
        const val TYPE_COMMAND = 1
        const val TYPE_DATA = 2
        const val TYPE_RESPONSE = 3
        const val TYPE_EVENT = 4

        fun command(opcode: Int, transactionId: Int, params: IntArray = intArrayOf()): UsbPtpContainer {
            val buf = ByteBuffer.allocate(params.size * 4).order(ByteOrder.LITTLE_ENDIAN)
            for (p in params) buf.putInt(p)
            return UsbPtpContainer(TYPE_COMMAND, opcode, transactionId, buf.array())
        }

        fun decodeHeader(header: ByteArray): Triple<Int, Int, Int> {
            require(header.size >= HEADER_SIZE) { "USB PTP header too short: ${header.size}" }
            val buf = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
            val totalLength = buf.int
            val type = buf.short.toInt() and 0xFFFF
            val code = buf.short.toInt() and 0xFFFF
            return Triple(totalLength, type, code)
        }

        fun decode(bytes: ByteArray): UsbPtpContainer {
            require(bytes.size >= HEADER_SIZE) { "USB PTP container too short: ${bytes.size}" }
            val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            val totalLength = buf.int
            val type = buf.short.toInt() and 0xFFFF
            val code = buf.short.toInt() and 0xFFFF
            val txId = buf.int
            require(totalLength >= HEADER_SIZE && totalLength <= bytes.size) {
                "Invalid USB PTP totalLength=$totalLength actual=${bytes.size}"
            }
            val payload = bytes.copyOfRange(HEADER_SIZE, totalLength)
            return UsbPtpContainer(type, code, txId, payload)
        }
    }
}
