package dev.shutterdrop.native_bridge

import android.content.Context
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.os.Handler
import android.os.Looper
import dev.shutterdrop.native_bridge.ble.BleGattManager
import dev.shutterdrop.native_bridge.share.NativeShareHelper
import dev.shutterdrop.native_bridge.storage.MediaStoreSaver
import dev.shutterdrop.native_bridge.usb.AndroidUsbBulkChannel
import dev.shutterdrop.native_bridge.usb.UsbPtpProtocol
import dev.shutterdrop.native_bridge.wifi.WifiNetworkBinder
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.concurrent.Executors

class ShutterDropNativePlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private lateinit var context: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    private var eventSink: EventChannel.EventSink? = null
    private var usbChannel: AndroidUsbBulkChannel? = null
    private var usbProtocol: UsbPtpProtocol? = null

    private lateinit var wifiBinder: WifiNetworkBinder
    private lateinit var mediaSaver: MediaStoreSaver
    private lateinit var shareHelper: NativeShareHelper
    private lateinit var bleManager: BleGattManager

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, "dev.shutterdrop.app/camera")
        eventChannel = EventChannel(binding.binaryMessenger, "dev.shutterdrop.app/events")
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)

        wifiBinder = WifiNetworkBinder(context)
        mediaSaver = MediaStoreSaver(context)
        shareHelper = NativeShareHelper(context)
        bleManager = BleGattManager(context) { event -> emitEvent(event) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        closeUsb()
        wifiBinder.unbind()
        bleManager.disconnect()
        ioExecutor.shutdownNow()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(payload) }
    }

    private fun replyMain(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun replyErrorMain(result: MethodChannel.Result, code: String, message: String?) {
        mainHandler.post { result.error(code, message, null) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getCapabilities" -> {
                result.success(
                    mapOf(
                        "platform" to "android",
                        "supportsUsbHostPtp" to true,
                        "supportsWifiNetworkBinding" to true,
                        "supportsBleGatt" to true,
                        "supportsNativeGallerySave" to true,
                        "supportsNativeShare" to true,
                    ),
                )
            }

            "listUsbCameras" -> {
                val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
                val list = usbManager.deviceList.values
                    .filter { AndroidUsbBulkChannel.findStillImageInterface(it) != null }
                    .map { d ->
                        mapOf(
                            "deviceId" to d.deviceName,
                            "vendorId" to d.vendorId,
                            "productId" to d.productId,
                            "productName" to (d.productName ?: inferVendorName(d.vendorId)),
                            "manufacturerName" to (d.manufacturerName ?: inferVendorName(d.vendorId)),
                            "hasPermission" to usbManager.hasPermission(d),
                        )
                    }
                result.success(list)
            }

            "openUsbSession" -> {
                val deviceId = call.argument<String>("deviceId") ?: ""
                ioExecutor.execute {
                    try {
                        closeUsb()
                        val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
                        val target: UsbDevice = usbManager.deviceList[deviceId]
                            ?: usbManager.deviceList.values.firstOrNull {
                                AndroidUsbBulkChannel.findStillImageInterface(it) != null
                            }
                            ?: throw IllegalStateException("No USB PTP camera attached")

                        val ch = AndroidUsbBulkChannel.open(context, usbManager, target)
                        val proto = UsbPtpProtocol(ch)
                        proto.openSession()
                        usbChannel = ch
                        usbProtocol = proto
                        replyMain(result, true)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_OPEN_FAILED", e.message)
                    }
                }
            }

            "closeUsbSession" -> {
                ioExecutor.execute {
                    closeUsb()
                    replyMain(result, null)
                }
            }

            "usbListStorages" -> {
                ioExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val list = proto.getStorages().map { s ->
                            mapOf(
                                "storageId" to s.storageId,
                                "label" to s.label,
                                "maxCapacityBytes" to s.maxCapacityBytes,
                                "freeSpaceBytes" to s.freeSpaceBytes,
                            )
                        }
                        replyMain(result, list)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_STORAGES_FAILED", e.message)
                    }
                }
            }

            "usbListMedia" -> {
                val storageId = call.argument<Number>("storageId")?.toInt() ?: 0xFFFFFFFF.toInt()
                val offset = call.argument<Int>("offset") ?: 0
                val limit = call.argument<Int>("limit") ?: 120
                ioExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val list = proto.listMedia(storageId, offset, limit).map { m ->
                            mapOf(
                                "handle" to m.handle,
                                "storageId" to m.storageId,
                                "filename" to m.filename,
                                "formatCode" to m.formatCode,
                                "sizeBytes" to m.sizeBytes,
                                "width" to m.width,
                                "height" to m.height,
                            )
                        }
                        replyMain(result, list)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_LIST_FAILED", e.message)
                    }
                }
            }

            "usbGetThumbnail" -> {
                val handle = call.argument<Int>("handle") ?: 0
                ioExecutor.execute {
                    try {
                        val bytes = usbProtocol?.getThumbnail(handle)
                        replyMain(result, bytes)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_THUMB_FAILED", e.message)
                    }
                }
            }

            "usbGetLargePreview" -> {
                val handle = call.argument<Int>("handle") ?: 0
                ioExecutor.execute {
                    try {
                        val bytes = usbProtocol?.getLargePreview(handle)
                        replyMain(result, bytes)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_PREVIEW_FAILED", e.message)
                    }
                }
            }

            "usbDownloadToFile" -> {
                val handle = call.argument<Int>("handle") ?: 0
                val targetPath = call.argument<String>("targetPath") ?: ""
                ioExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val file = File(targetPath)
                        file.parentFile?.mkdirs()
                        var received = 0L
                        FileOutputStream(file).use { fos ->
                            proto.downloadObjectToStream(handle, fos) { chunkBytes, total ->
                                received += chunkBytes
                                emitEvent(
                                    mapOf(
                                        "type" to "usb_transfer_progress",
                                        "handle" to handle,
                                        "bytesReceived" to received,
                                        "totalBytes" to total,
                                    ),
                                )
                            }
                        }
                        replyMain(result, true)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_DOWNLOAD_FAILED", e.message)
                    }
                }
            }

            "bindToCameraWifi" -> {
                val ssid = call.argument<String>("ssid") ?: ""
                val passphrase = call.argument<String>("passphrase") ?: ""
                wifiBinder.bindToCameraWifi(ssid, passphrase) { ok ->
                    replyMain(result, ok)
                }
            }

            "unbindCameraWifi" -> {
                wifiBinder.unbind()
                result.success(null)
            }

            "getLocalIpAddress" -> {
                result.success(findLocalIpv4Address())
            }

            "saveToGallery" -> {
                val filePath = call.argument<String>("filePath") ?: ""
                val filename = call.argument<String>("filename") ?: ""
                val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                val albumName = call.argument<String>("albumName") ?: "ShutterDrop"
                ioExecutor.execute {
                    val ok = mediaSaver.save(filePath, filename, mimeType, albumName)
                    replyMain(result, ok)
                }
            }

            "shareFile" -> {
                val filePath = call.argument<String>("filePath") ?: ""
                val mimeType = call.argument<String>("mimeType") ?: "image/*"
                val text = call.argument<String>("text")
                try {
                    result.success(shareHelper.shareFile(filePath, mimeType, text))
                } catch (e: Exception) {
                    result.error("SHARE_FAILED", e.message, null)
                }
            }

            "bleStartScan" -> {
                val serviceUuid = call.argument<String>("serviceUuid")
                bleManager.startScan(serviceUuid)
                result.success(null)
            }

            "bleStopScan" -> {
                bleManager.stopScan()
                result.success(null)
            }

            "bleConnect" -> {
                val deviceId = call.argument<String>("deviceId") ?: ""
                bleManager.connect(deviceId) { ok -> replyMain(result, ok) }
            }

            "bleDisconnect" -> {
                bleManager.disconnect()
                result.success(null)
            }

            "bleWriteCharacteristic" -> {
                val charUuid = call.argument<String>("characteristicUuid") ?: ""
                val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                result.success(bleManager.writeCharacteristic(charUuid, bytes))
            }

            "bleReadCharacteristic" -> {
                val charUuid = call.argument<String>("characteristicUuid") ?: ""
                bleManager.readCharacteristic(charUuid) { bytes ->
                    replyMain(result, bytes)
                }
            }

            "bleSetGpsSyncEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                bleManager.setGpsSyncEnabled(enabled)
                result.success(null)
            }

            "bleTriggerWifiWakeup" -> {
                val charUuid = call.argument<String>("characteristicUuid")
                result.success(bleManager.triggerWifiWakeup(charUuid))
            }

            "getTempDirectory" -> {
                result.success(context.cacheDir.absolutePath)
            }

            "getStringList" -> {
                val key = call.argument<String>("key") ?: ""
                val prefs = context.getSharedPreferences("shutterdrop_prefs", Context.MODE_PRIVATE)
                val set = prefs.getStringSet(key, emptySet()) ?: emptySet()
                result.success(set.toList())
            }

            "setStringList" -> {
                val key = call.argument<String>("key") ?: ""
                val values = call.argument<List<String>>("values") ?: emptyList()
                val prefs = context.getSharedPreferences("shutterdrop_prefs", Context.MODE_PRIVATE)
                prefs.edit().putStringSet(key, values.toSet()).apply()
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun closeUsb() {
        try {
            usbProtocol?.closeSession()
        } catch (_: Exception) {
        }
        try {
            usbChannel?.close()
        } catch (_: Exception) {
        }
        usbProtocol = null
        usbChannel = null
    }

    private fun findLocalIpv4Address(): String? {
        return try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
            for (intf in interfaces) {
                if (!intf.isUp || intf.isLoopback) continue
                for (addr in intf.inetAddresses) {
                    if (!addr.isLoopbackAddress && addr is Inet4Address) {
                        return addr.hostAddress
                    }
                }
            }
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun inferVendorName(vendorId: Int): String = when (vendorId) {
        0x1D5C, 0x2C70, 0x0525 -> "Hasselblad"
        0x054C -> "Sony"
        0x04B0 -> "Nikon"
        0x04A9 -> "Canon"
        0x04CB -> "Fujifilm"
        else -> "USB Camera"
    }
}
