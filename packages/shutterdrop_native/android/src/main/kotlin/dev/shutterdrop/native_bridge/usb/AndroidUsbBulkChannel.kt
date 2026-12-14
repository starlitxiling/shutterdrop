package dev.shutterdrop.native_bridge.usb

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import androidx.core.content.ContextCompat
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class AndroidUsbBulkChannel private constructor(
    private val connection: UsbDeviceConnection,
    private val usbInterface: UsbInterface,
    private val epIn: UsbEndpoint,
    private val epOut: UsbEndpoint,
) : UsbBulkChannel {

    override val maxPacketSize: Int
        get() = epIn.maxPacketSize.coerceAtLeast(64)

    override val interfaceNumber: Int
        get() = usbInterface.id

    override fun bulkOut(bytes: ByteArray, length: Int, timeoutMs: Int): Int {
        val n = connection.bulkTransfer(epOut, bytes, length, timeoutMs)
        if (n < 0) throw IOException("USB bulkOut failed ($n)")
        return n
    }

    override fun bulkIn(buffer: ByteArray, maxLength: Int, timeoutMs: Int): Int {
        val n = connection.bulkTransfer(epIn, buffer, maxLength, timeoutMs)
        if (n < 0) throw IOException("USB bulkIn failed ($n)")
        return n
    }

    override fun controlTransfer(
        requestType: Int,
        request: Int,
        value: Int,
        index: Int,
        buffer: ByteArray?,
        length: Int,
        timeoutMs: Int,
    ): Int {
        return try {
            connection.controlTransfer(requestType, request, value, index, buffer, length, timeoutMs)
        } catch (_: Exception) {
            -1
        }
    }

    override fun close() {
        try {
            connection.releaseInterface(usbInterface)
        } catch (_: Exception) {
        }
        try {
            connection.close()
        } catch (_: Exception) {
        }
    }

    companion object {
        internal fun permissionAction(packageName: String): String =
            "$packageName.USB_PERMISSION"

        fun findStillImageInterface(device: UsbDevice): Triple<UsbInterface, UsbEndpoint, UsbEndpoint>? {
            for (i in 0 until device.interfaceCount) {
                val intf = device.getInterface(i)
                if (intf.interfaceClass != UsbConstants.USB_CLASS_STILL_IMAGE) continue
                var epIn: UsbEndpoint? = null
                var epOut: UsbEndpoint? = null
                for (e in 0 until intf.endpointCount) {
                    val ep = intf.getEndpoint(e)
                    if (ep.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
                    if (ep.direction == UsbConstants.USB_DIR_IN) epIn = ep
                    if (ep.direction == UsbConstants.USB_DIR_OUT) epOut = ep
                }
                if (epIn != null && epOut != null) {
                    return Triple(intf, epIn, epOut)
                }
            }
            return null
        }

        fun open(context: Context, usbManager: UsbManager, device: UsbDevice): AndroidUsbBulkChannel {
            if (!usbManager.hasPermission(device)) {
                val granted = requestPermissionBlocking(context, usbManager, device)
                if (!granted) {
                    throw IOException("USB permission denied for ${device.deviceName}")
                }
            }
            val (intf, epIn, epOut) = findStillImageInterface(device)
                ?: throw IOException("No Still Image PTP bulk endpoints found on ${device.deviceName}")

            val conn = usbManager.openDevice(device)
                ?: throw IOException("Unable to open USB device ${device.deviceName}")
            if (!conn.claimInterface(intf, true)) {
                conn.close()
                throw IOException("Unable to claim USB Still Image interface")
            }
            return AndroidUsbBulkChannel(conn, intf, epIn, epOut)
        }

        private fun requestPermissionBlocking(
            context: Context,
            usbManager: UsbManager,
            device: UsbDevice,
        ): Boolean {
            val action = permissionAction(context.packageName)
            val latch = CountDownLatch(1)
            val granted = AtomicBoolean(false)
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context?, intent: Intent?) {
                    if (intent?.action != action) return
                    @Suppress("DEPRECATION")
                    val extraDevice = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
                    } else {
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
                    }
                    if (extraDevice != null && extraDevice.deviceName != device.deviceName) {
                        return
                    }
                    // Trust system_server's usbManager.hasPermission(device) directly rather than
                    // intent extras from an exported broadcast receiver.
                    val ok = usbManager.hasPermission(device)
                    granted.set(ok)
                    latch.countDown()
                }
            }
            val filter = IntentFilter(action)
            // Must use RECEIVER_EXPORTED on Android 13–15 (e.g. vivo OriginOS 5) because
            // UsbManager permission confirmation is sent by com.android.systemui (non-system UID);
            // RECEIVER_NOT_EXPORTED silently drops the callback. Security is guaranteed by
            // verifying usbManager.hasPermission(device) directly against system_server.
            ContextCompat.registerReceiver(
                context,
                receiver,
                filter,
                ContextCompat.RECEIVER_EXPORTED,
            )
            try {
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val permissionIntent = Intent(action).setPackage(context.packageName)
                val pi = PendingIntent.getBroadcast(context, device.deviceId, permissionIntent, flags)
                usbManager.requestPermission(device, pi)
                latch.await(20, TimeUnit.SECONDS)
            } finally {
                try {
                    context.unregisterReceiver(receiver)
                } catch (_: Exception) {
                }
            }
            return usbManager.hasPermission(device)
        }
    }
}
