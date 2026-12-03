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
        get() = epIn.maxPacketSize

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
        private const val ACTION_USB_PERMISSION = "dev.shutterdrop.app.USB_PERMISSION"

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
            val latch = CountDownLatch(1)
            val granted = AtomicBoolean(false)
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context?, intent: Intent?) {
                    if (intent?.action == ACTION_USB_PERMISSION) {
                        granted.set(intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false))
                        latch.countDown()
                    }
                }
            }
            val filter = IntentFilter(ACTION_USB_PERMISSION)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                context.registerReceiver(receiver, filter)
            }
            try {
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val permissionIntent = Intent(ACTION_USB_PERMISSION).setPackage(context.packageName)
                val pi = PendingIntent.getBroadcast(context, 0, permissionIntent, flags)
                usbManager.requestPermission(device, pi)
                latch.await(20, TimeUnit.SECONDS)
            } finally {
                try {
                    context.unregisterReceiver(receiver)
                } catch (_: Exception) {
                }
            }
            return granted.get()
        }
    }
}
