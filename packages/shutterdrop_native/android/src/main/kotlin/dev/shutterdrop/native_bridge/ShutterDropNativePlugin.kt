package dev.shutterdrop.native_bridge

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.os.SystemClock
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import android.webkit.MimeTypeMap
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import dev.shutterdrop.native_bridge.ble.BleGattManager
import dev.shutterdrop.native_bridge.service.ShutterDropForegroundService
import dev.shutterdrop.native_bridge.service.TaskRemovedContext
import dev.shutterdrop.native_bridge.share.NativeImageCompressor
import dev.shutterdrop.native_bridge.share.NativeMultipartUploader
import dev.shutterdrop.native_bridge.share.NativeShareHelper
import dev.shutterdrop.native_bridge.storage.MediaStoreSaver
import dev.shutterdrop.native_bridge.usb.AndroidUsbBulkChannel
import dev.shutterdrop.native_bridge.usb.UsbPtpProtocol
import dev.shutterdrop.native_bridge.wifi.LocalOnlyHotspotManager
import dev.shutterdrop.native_bridge.wifi.WifiNetworkBinder
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import org.json.JSONArray
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.UUID
import java.util.concurrent.Executors

class ShutterDropNativePlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    ActivityAware,
    PluginRegistry.ActivityResultListener,
    PluginRegistry.RequestPermissionsResultListener,
    PluginRegistry.NewIntentListener {

    companion object {
        private const val FILE_PICK_REQ_CODE = 42091
        private const val BLE_PERMISSION_REQ_CODE = 42092
        private const val LOCATION_PERMISSION_REQ_CODE = 42093
        private const val LOCAL_MEDIA_PICK_REQ_CODE = 42094
        private const val MEDIA_LOCATION_PERMISSION_REQ_CODE = 42095
        private const val NOTIFICATION_PERMISSION_REQ_CODE = 42096
        private const val HOTSPOT_PERMISSION_REQ_CODE = 42097
        private const val MAX_TEXT_FILE_BYTES = 8 * 1024 * 1024
        internal const val MAX_LOCAL_MEDIA_FILE_BYTES = 512L * 1024L * 1024L
        internal const val FILE_COPY_BUFFER_BYTES = 256 * 1024
        private const val STALE_PICKED_FILE_AGE_MS = 60L * 60L * 1000L
        private const val PREFS_NAME = "shutterdrop_prefs"

        internal fun sanitizePickedFilename(rawName: String?): String {
            val base = rawName
                ?.substringAfterLast('/')
                ?.substringAfterLast('\\')
                ?.substringAfterLast(':')
                ?.trim()
                .orEmpty()
            if (base.isEmpty()) return "picked_media.bin"

            val cleaned = buildString(base.length) {
                for (ch in base) {
                    val unsafe = ch < ' ' ||
                        ch == '/' ||
                        ch == '\\' ||
                        ch == ':' ||
                        ch == '*' ||
                        ch == '?' ||
                        ch == '"' ||
                        ch == '<' ||
                        ch == '>' ||
                        ch == '|'
                    append(if (unsafe) '_' else ch)
                }
            }.trim().trimStart('.')

            if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") {
                return "picked_media.bin"
            }
            return cleaned
        }

        internal fun copyStreamWithLimit(
            input: InputStream,
            outputFile: File,
            maxBytes: Long = MAX_LOCAL_MEDIA_FILE_BYTES,
            bufferSize: Int = FILE_COPY_BUFFER_BYTES,
        ): Long? {
            outputFile.parentFile?.mkdirs()
            val buffer = ByteArray(bufferSize)
            var total = 0L
            var exceeded = false
            FileOutputStream(outputFile).use { output ->
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    if (read == 0) continue
                    total += read.toLong()
                    if (total > maxBytes) {
                        exceeded = true
                        break
                    }
                    output.write(buffer, 0, read)
                }
                if (!exceeded) {
                    output.flush()
                }
            }
            if (exceeded) {
                outputFile.delete()
                return null
            }
            return total
        }

        internal fun rankInterfaceScore(interfaceName: String, isSiteLocal: Boolean): Int {
            val lower = interfaceName.lowercase()
            val base = when {
                lower.startsWith("ap") ||
                    lower.startsWith("softap") ||
                    lower.startsWith("swlan") -> 110
                lower.startsWith("wlan") -> 100
                lower.startsWith("p2p") -> 90
                lower.startsWith("dummy") -> 0
                lower.startsWith("tun") ||
                    lower.startsWith("tap") ||
                    lower.startsWith("ppp") ||
                    lower.startsWith("wg") ||
                    lower.startsWith("ipsec") -> 10
                lower.startsWith("rmnet") ||
                    lower.startsWith("ccmni") ||
                    lower.startsWith("wwan") ||
                    lower.startsWith("pdp") ||
                    lower.startsWith("seth_lte") ||
                    lower.startsWith("clat") -> 20
                else -> 50
            }
            if (base == 0) return 0
            return base + if (isSiteLocal) 5 else 0
        }

        internal fun classifyInterfaceKind(interfaceName: String?): String {
            val lower = interfaceName?.trim()?.lowercase() ?: return "other"
            if (lower.isEmpty()) return "other"
            return when {
                lower.startsWith("ap") ||
                    lower.startsWith("softap") ||
                    lower.startsWith("swlan") -> "hotspot"
                lower.startsWith("wlan") ||
                    lower.startsWith("p2p") -> "wifi"
                lower.startsWith("rmnet") ||
                    lower.startsWith("ccmni") ||
                    lower.startsWith("wwan") ||
                    lower.startsWith("pdp") ||
                    lower.startsWith("seth_lte") ||
                    lower.startsWith("clat") -> "cellular"
                else -> "other"
            }
        }
    }

    private lateinit var context: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val usbExecutor = Executors.newSingleThreadExecutor()
    private val imageExecutor = Executors.newFixedThreadPool(2)

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingFilePickResult: MethodChannel.Result? = null
    private var pendingFilePickBinary: Boolean = false
    private var pendingLocalMediaPickResult: MethodChannel.Result? = null
    private val pendingPermissionResults = mutableMapOf<Int, MutableList<MethodChannel.Result>>()

    private var eventSink: EventChannel.EventSink? = null
    private var pendingServiceAction: String? = null
    @Volatile
    private var usbChannel: AndroidUsbBulkChannel? = null
    @Volatile
    private var usbProtocol: UsbPtpProtocol? = null
    @Volatile
    private var activeUsbDeviceName: String? = null
    private var usbHotplugReceiver: BroadcastReceiver? = null

    private lateinit var wifiBinder: WifiNetworkBinder
    private lateinit var hotspotManager: LocalOnlyHotspotManager
    private lateinit var nativeUploader: NativeMultipartUploader
    private lateinit var mediaSaver: MediaStoreSaver
    private lateinit var shareHelper: NativeShareHelper
    private lateinit var bleManager: BleGattManager

    private fun resolveDeviceDisplayName(): String {
        val friendly = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
                Settings.Global.getString(
                    context.contentResolver,
                    Settings.Global.DEVICE_NAME,
                )?.trim()?.takeIf { it.isNotEmpty() }
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
        return friendly ?: Build.MODEL?.trim()?.takeIf { it.isNotEmpty() } ?: ""
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, "dev.shutterdrop.app/camera")
        eventChannel = EventChannel(binding.binaryMessenger, "dev.shutterdrop.app/events")
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)

        wifiBinder = WifiNetworkBinder(context)
        hotspotManager = LocalOnlyHotspotManager(context) {
            emitEvent(mapOf("type" to "hotspot_stopped"))
        }
        nativeUploader = NativeMultipartUploader(wifiBinder) { event -> emitEvent(event) }
        mediaSaver = MediaStoreSaver(context)
        shareHelper = NativeShareHelper(context)
        bleManager = BleGattManager(context) { event -> emitEvent(event) }

        ShutterDropForegroundService.autoSleepOnClose =
            ShutterDropForegroundService.readPersistedAutoSleep(context)
        ShutterDropForegroundService.actionListener = { action ->
            handleServiceNotificationAction(action)
        }
        ShutterDropForegroundService.taskRemovedHandler = { taskCtx ->
            handleTaskRemovedCleanup(taskCtx)
        }
        registerUsbHotplugReceiver()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        unregisterUsbHotplugReceiver()
        ShutterDropForegroundService.actionListener = null
        ShutterDropForegroundService.taskRemovedHandler = null
        ShutterDropForegroundService.stopFromPlugin(context, cancelAlerts = false)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        for (waiters in pendingPermissionResults.values) {
            for (waiter in waiters) {
                waiter.success(false)
            }
        }
        pendingPermissionResults.clear()
        // Never block the main thread acquiring usbProtocol.lock while usbExecutor is in bulkIn;
        // signal cancel and close the underlying UsbDeviceConnection immediately to unblock I/O.
        closeUsbNonBlocking()
        hotspotManager.stopHotspot()
        nativeUploader.cancelAll()
        wifiBinder.unbind()
        wifiBinder.unbindCellularInternet()
        bleManager.setGpsSyncEnabled(false)
        bleManager.disconnect()
        bleManager.cleanupClassicPairing()
        ioExecutor.shutdownNow()
        usbExecutor.shutdownNow()
        imageExecutor.shutdownNow()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        val queued = pendingServiceAction
        if (queued != null && events != null) {
            pendingServiceAction = null
            emitEvent(mapOf("type" to "service_action", "action" to queued))
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun handleServiceNotificationAction(action: String) {
        if (eventSink != null) {
            emitEvent(mapOf("type" to "service_action", "action" to action))
            return
        }
        when (action) {
            ShutterDropForegroundService.SERVICE_ACTION_SLEEP_CAMERA -> {
                dispatchNativeBestEffortSleep()
                wifiBinder.unbind()
                wifiBinder.unbindCellularInternet()
                ShutterDropForegroundService.stopFromPlugin(context, cancelAlerts = false)
            }
            ShutterDropForegroundService.SERVICE_ACTION_DISCONNECT_CAMERA -> {
                wifiBinder.unbind()
                wifiBinder.unbindCellularInternet()
                ShutterDropForegroundService.stopFromPlugin(context, cancelAlerts = false)
            }
            else -> {
                pendingServiceAction = action
            }
        }
    }

    private fun handleTaskRemovedCleanup(taskCtx: TaskRemovedContext): Boolean {
        if (taskCtx.wasTransferring) {
            emitEvent(mapOf("type" to "service_action", "action" to "task_removed_abort_transfer"))
            // Cancel cooperatively and close asynchronously on usbExecutor so main-thread
            // Service.onTaskRemoved can never deadlock against an active bulkIn holding lock.
            usbProtocol?.cancelActiveTransfer()
            try {
                usbExecutor.execute { closeUsb() }
            } catch (_: Exception) {
                closeUsbNonBlocking()
            }
        }
        var dispatchedSleep = false
        if (taskCtx.wasConnected && taskCtx.autoSleepOnClose) {
            emitEvent(mapOf("type" to "service_action", "action" to "task_removed_sleep"))
            dispatchedSleep = dispatchNativeBestEffortSleep()
        }
        hotspotManager.stopHotspot()
        wifiBinder.unbind()
        wifiBinder.unbindCellularInternet()
        bleManager.setGpsSyncEnabled(false)
        return dispatchedSleep
    }

    private fun dispatchNativeBestEffortSleep(): Boolean {
        val charUuid = ShutterDropForegroundService.sleepCharacteristicUuid
        val payload = ShutterDropForegroundService.sleepPayloadBytes
        if (!bleManager.isGattConnected() || charUuid.isBlank() || payload.isEmpty()) {
            return false
        }
        bleManager.writeCharacteristic(charUuid, payload) { _ -> }
        return true
    }

    private fun consumeServiceActionFromIntent(intent: Intent?) {
        val action = intent?.getStringExtra(ShutterDropForegroundService.EXTRA_SERVICE_ACTION)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: return
        intent.removeExtra(ShutterDropForegroundService.EXTRA_SERVICE_ACTION)
        if (eventSink != null) {
            emitEvent(mapOf("type" to "service_action", "action" to action))
        } else {
            pendingServiceAction = action
        }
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
                        "deviceName" to resolveDeviceDisplayName(),
                    ),
                )
            }

            "requestBlePermissions" -> {
                val permissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    arrayOf(
                        Manifest.permission.BLUETOOTH_SCAN,
                        Manifest.permission.BLUETOOTH_CONNECT,
                    )
                } else {
                    arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
                }
                requestRuntimePermissions(
                    requestCode = BLE_PERMISSION_REQ_CODE,
                    permissions = permissions,
                    requireAll = true,
                    result = result,
                )
            }

            "requestLocationPermission" -> {
                val permissions = arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                )
                requestRuntimePermissions(
                    requestCode = LOCATION_PERMISSION_REQ_CODE,
                    permissions = permissions,
                    requireAll = false,
                    result = result,
                )
            }

            "requestNotificationPermission" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                    result.success(true)
                } else {
                    requestRuntimePermissions(
                        requestCode = NOTIFICATION_PERMISSION_REQ_CODE,
                        permissions = arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                        requireAll = true,
                        result = result,
                    )
                }
            }

            "getAutoSleepOnClose" -> {
                result.success(ShutterDropForegroundService.readPersistedAutoSleep(context))
            }

            "setAutoSleepOnClose" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                ShutterDropForegroundService.savePersistedAutoSleep(context, enabled)
                val sleepUuid = call.argument<String>("sleepCharacteristicUuid")
                if (!sleepUuid.isNullOrBlank()) {
                    ShutterDropForegroundService.sleepCharacteristicUuid = sleepUuid
                }
                val rawPayload = call.argument<Any>("sleepPayload")
                if (rawPayload != null) {
                    val bytes = extractByteArray(rawPayload)
                    if (bytes.isNotEmpty()) {
                        ShutterDropForegroundService.sleepPayloadBytes = bytes
                    }
                }
                result.success(null)
            }

            "updateForegroundService" -> {
                val mode = call.argument<String>("mode") ?: ShutterDropForegroundService.MODE_CONNECTED_IDLE
                val title = call.argument<String>("title") ?: "ShutterDrop"
                val text = call.argument<String>("text") ?: ""
                val bigText = call.argument<String>("bigText")
                val subText = call.argument<String>("subText")
                val progress = call.argument<Number>("progress")?.toInt()
                val maxProgress = call.argument<Number>("maxProgress")?.toInt()
                val cameraModel = call.argument<String>("cameraModel")
                val completedCount = call.argument<Number>("completedCount")?.toInt()
                val totalCount = call.argument<Number>("totalCount")?.toInt()
                val autoSleep = call.argument<Boolean>("autoSleepOnClose")
                val sleepCharUuid = call.argument<String>("sleepCharacteristicUuid")
                val rawSleepPayload = call.argument<Any>("sleepPayload")
                val sleepPayload = if (rawSleepPayload != null) extractByteArray(rawSleepPayload) else null
                val stopForegroundOnAlert = call.argument<Boolean>("stopForegroundOnAlert") ?: false
                val includeLocation = call.argument<Boolean>("includeLocation") ?: false
                val ok = ShutterDropForegroundService.updateFromPlugin(
                    context = context,
                    mode = mode,
                    title = title,
                    text = text,
                    bigText = bigText,
                    subText = subText,
                    progress = progress,
                    maxProgress = maxProgress,
                    cameraModel = cameraModel,
                    completedCount = completedCount,
                    totalCount = totalCount,
                    autoSleep = autoSleep,
                    sleepCharUuid = sleepCharUuid,
                    sleepPayload = sleepPayload,
                    stopForegroundOnAlert = stopForegroundOnAlert,
                    includeLocation = includeLocation,
                )
                result.success(ok)
            }

            "stopForegroundService" -> {
                val cancelAlerts = call.argument<Boolean>("cancelAlerts") ?: false
                ShutterDropForegroundService.stopFromPlugin(context, cancelAlerts = cancelAlerts)
                result.success(null)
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
                usbExecutor.execute {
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
                        activeUsbDeviceName = target.deviceName
                        replyMain(result, true)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_OPEN_FAILED", e.message)
                    }
                }
            }

            "closeUsbSession" -> {
                usbProtocol?.cancelActiveTransfer()
                usbExecutor.execute {
                    closeUsb()
                    replyMain(result, null)
                }
            }

            "usbCancelTransfer" -> {
                usbProtocol?.cancelActiveTransfer()
                result.success(true)
            }

            "usbListStorages" -> {
                usbExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val list = proto.getStorages().map { s ->
                            mapOf(
                                "storageId" to (s.storageId.toLong() and 0xFFFFFFFFL),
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
                usbExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val list = proto.listMedia(storageId, offset, limit).map { m ->
                            mapOf(
                                "handle" to (m.handle.toLong() and 0xFFFFFFFFL),
                                "storageId" to (m.storageId.toLong() and 0xFFFFFFFFL),
                                "filename" to m.filename,
                                "formatCode" to m.formatCode,
                                "sizeBytes" to m.sizeBytes,
                                "width" to m.width,
                                "height" to m.height,
                                "captureTimestampMs" to m.captureTimestampMs,
                            )
                        }
                        replyMain(result, list)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_LIST_FAILED", e.message)
                    }
                }
            }

            "usbGetObjectHandles" -> {
                val storageId = call.argument<Number>("storageId")?.toInt() ?: 0xFFFFFFFF.toInt()
                usbExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val unsignedHandles = proto.getObjectHandles(storageId).map { it.toLong() and 0xFFFFFFFFL }
                        replyMain(result, unsignedHandles)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_HANDLES_FAILED", e.message)
                    }
                }
            }

            "usbGetObjectInfo" -> {
                val handle = call.argument<Number>("handle")?.toInt() ?: 0
                usbExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val m = proto.getObjectInfo(handle)
                        if (m == null) {
                            replyMain(result, null)
                        } else {
                            replyMain(
                                result,
                                mapOf(
                                    "handle" to (m.handle.toLong() and 0xFFFFFFFFL),
                                    "storageId" to (m.storageId.toLong() and 0xFFFFFFFFL),
                                    "filename" to m.filename,
                                    "formatCode" to m.formatCode,
                                    "sizeBytes" to m.sizeBytes,
                                    "width" to m.width,
                                    "height" to m.height,
                                    "captureTimestampMs" to m.captureTimestampMs,
                                ),
                            )
                        }
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_OBJECT_INFO_FAILED", e.message)
                    }
                }
            }

            "usbGetThumbnail" -> {
                val handle = call.argument<Number>("handle")?.toInt() ?: 0
                usbExecutor.execute {
                    try {
                        val bytes = usbProtocol?.getThumbnail(handle)
                        replyMain(result, bytes)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_THUMB_FAILED", e.message)
                    }
                }
            }

            "usbGetLargePreview" -> {
                val handle = call.argument<Number>("handle")?.toInt() ?: 0
                usbExecutor.execute {
                    try {
                        val bytes = usbProtocol?.getLargePreview(handle)
                        replyMain(result, bytes)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_PREVIEW_FAILED", e.message)
                    }
                }
            }

            "usbDownloadToFile" -> {
                val handle = call.argument<Number>("handle")?.toInt() ?: 0
                val targetPath = call.argument<String>("targetPath") ?: ""
                val startOffset = (call.argument<Number>("startOffset")?.toLong() ?: 0L).coerceAtLeast(0L)
                val totalSize = call.argument<Number>("totalSize")?.toLong() ?: -1L
                val append = call.argument<Boolean>("append") ?: (startOffset > 0L)
                // Allocate generation token on the calling thread BEFORE queueing on usbExecutor
                // so a concurrent usbCancelTransfer() cannot be wiped when this task dequeues.
                val transferToken = usbProtocol?.nextTransferToken() ?: 0L
                usbExecutor.execute {
                    try {
                        val proto = usbProtocol ?: throw IllegalStateException("USB session not open")
                        val file = File(targetPath)
                        file.parentFile?.mkdirs()
                        var received = startOffset
                        var lastEmitMs = 0L
                        val startNs = SystemClock.elapsedRealtimeNanos()

                        val emitProgress: (Long, Long, Boolean) -> Unit = { bytesNow, total, force ->
                            val nowMs = SystemClock.elapsedRealtime()
                            if (force || nowMs - lastEmitMs >= 150L) {
                                lastEmitMs = nowMs
                                val elapsedSec = (SystemClock.elapsedRealtimeNanos() - startNs) / 1e9
                                val deltaBytes = (bytesNow - startOffset).coerceAtLeast(0L)
                                val bps = if (elapsedSec > 0.05) deltaBytes / elapsedSec else 0.0
                                emitEvent(
                                    mapOf(
                                        "type" to "usb_transfer_progress",
                                        "handle" to (handle.toLong() and 0xFFFFFFFFL),
                                        "bytesReceived" to bytesNow,
                                        "totalBytes" to total,
                                        "bytesPerSecond" to bps,
                                    ),
                                )
                            }
                        }

                        if (append && startOffset > 0L) {
                            if (!file.exists() || file.length() < startOffset) {
                                throw IOException(
                                    "Resume target missing or shorter than offset " +
                                        "(len=${if (file.exists()) file.length() else -1L}, offset=$startOffset)",
                                )
                            }
                            RandomAccessFile(file, "rw").use { raf ->
                                raf.setLength(startOffset)
                                raf.seek(startOffset)
                                val rafOut = object : OutputStream() {
                                    override fun write(b: Int) {
                                        raf.write(b)
                                    }

                                    override fun write(b: ByteArray, off: Int, len: Int) {
                                        raf.write(b, off, len)
                                    }
                                }
                                BufferedOutputStream(rafOut, 256 * 1024).use { bos ->
                                    proto.downloadObjectToStream(
                                        handle = handle,
                                        out = bos,
                                        startOffset = startOffset,
                                        totalSize = totalSize,
                                        transferToken = transferToken,
                                    ) { chunkBytes, total ->
                                        received += chunkBytes
                                        emitProgress(received, total, total > 0L && received >= total)
                                    }
                                    bos.flush()
                                }
                            }
                        } else {
                            BufferedOutputStream(FileOutputStream(file), 256 * 1024).use { bos ->
                                proto.downloadObjectToStream(
                                    handle = handle,
                                    out = bos,
                                    startOffset = 0L,
                                    totalSize = totalSize,
                                    transferToken = transferToken,
                                ) { chunkBytes, total ->
                                    received += chunkBytes
                                    emitProgress(received, total, total > 0L && received >= total)
                                }
                                bos.flush()
                            }
                        }
                        emitProgress(received, maxOf(totalSize, received), true)
                        replyMain(result, true)
                    } catch (e: Exception) {
                        replyErrorMain(result, "USB_DOWNLOAD_FAILED", e.message)
                    }
                }
            }

            "bindToCameraWifi" -> {
                val ssid = call.argument<String>("ssid") ?: ""
                val passphrase = call.argument<String>("passphrase") ?: ""
                val bssid = call.argument<String>("bssid")
                wifiBinder.bindToCameraWifi(ssid, passphrase, bssid) { ok ->
                    replyMain(result, ok)
                }
            }

            "bindToCameraWifiDetailed" -> {
                val ssid = call.argument<String>("ssid") ?: ""
                val passphrase = call.argument<String>("passphrase") ?: ""
                val bssid = call.argument<String>("bssid")
                val timeoutMs = call.argument<Number>("timeoutMs")?.toLong()
                wifiBinder.bindToCameraWifiDetailed(ssid, passphrase, bssid, timeoutMs) { payload ->
                    replyMain(result, payload)
                }
            }

            "bindToCameraWifiByPrefix" -> {
                val ssidPrefix = call.argument<String>("ssidPrefix") ?: ""
                val passphrase = call.argument<String>("passphrase") ?: ""
                wifiBinder.bindToCameraWifiByPrefix(ssidPrefix, passphrase) { payload ->
                    replyMain(result, payload)
                }
            }

            "bindToCurrentCameraWifi" -> {
                result.success(wifiBinder.bindToCurrentCameraWifi())
            }

            "isVpnActive" -> {
                result.success(wifiBinder.isVpnActive())
            }

            "openVpnSettings" -> {
                result.success(wifiBinder.openVpnSettings(activity))
            }

            "bindToCellularInternet" -> {
                wifiBinder.bindToCellularInternet { ok ->
                    replyMain(result, ok)
                }
            }

            "unbindCellularInternet" -> {
                wifiBinder.unbindCellularInternet()
                result.success(null)
            }

            "openWifiSettingsPanel" -> {
                result.success(wifiBinder.openWifiSettingsPanel(activity))
            }

            "isWifiEnabled" -> {
                result.success(wifiBinder.isWifiEnabled())
            }

            "ensureWifiEnabled" -> {
                val timeoutMs = call.argument<Number>("timeoutMs")?.toLong() ?: 25_000L
                wifiBinder.ensureWifiEnabled(activity, timeoutMs) { enabled ->
                    replyMain(result, enabled)
                }
            }

            "openExternalUrl" -> {
                val url = call.argument<String>("url")?.trim() ?: ""
                result.success(openExternalUrl(url))
            }

            "getAppVersion" -> {
                result.success(readAppVersionName())
            }

            "getSystemHttpProxy" -> {
                result.success(readSystemHttpProxy())
            }

            "cancelWifiBind" -> {
                wifiBinder.cancelPendingBind()
                result.success(null)
            }

            "isCameraWifiBound" -> {
                result.success(wifiBinder.isCameraWifiBound())
            }

            "unbindCameraWifi" -> {
                wifiBinder.unbind()
                result.success(null)
            }

            "unbindCameraWifiAndWait" -> {
                val timeoutMs = call.argument<Number>("timeoutMs")?.toLong() ?: 800L
                wifiBinder.unbindAndWaitForRelease(timeoutMs) {
                    replyMain(result, true)
                }
            }

            "hasHotspotPermission" -> {
                result.success(
                    mapOf(
                        "granted" to hotspotManager.hasRequiredPermission(),
                        "locationEnabled" to hotspotManager.isLocationEnabled(),
                        "sdkInt" to Build.VERSION.SDK_INT,
                    ),
                )
            }

            "requestHotspotPermission" -> {
                if (hotspotManager.hasRequiredPermission()) {
                    result.success(true)
                    return
                }
                val currentActivity = activity
                if (currentActivity == null) {
                    result.success(false)
                    return
                }
                val waiters = pendingPermissionResults.getOrPut(HOTSPOT_PERMISSION_REQ_CODE) {
                    mutableListOf()
                }
                waiters.add(result)
                if (waiters.size == 1) {
                    try {
                        ActivityCompat.requestPermissions(
                            currentActivity,
                            hotspotManager.requiredPermissions(),
                            HOTSPOT_PERMISSION_REQ_CODE,
                        )
                    } catch (_: Exception) {
                        val failed = pendingPermissionResults.remove(HOTSPOT_PERMISSION_REQ_CODE)
                        failed?.forEach { it.success(false) }
                    }
                }
            }

            "startLocalOnlyHotspot" -> {
                hotspotManager.startHotspot { payload ->
                    replyMain(result, payload)
                }
            }

            "stopLocalOnlyHotspot" -> {
                hotspotManager.stopHotspot()
                result.success(null)
            }

            "detectHotspotGatewayIp" -> {
                val ap = hotspotManager.detectActiveHotspotGatewayIp()
                result.success(
                    if (ap != null) {
                        mapOf("ip" to ap.ip, "interfaceName" to ap.interfaceName)
                    } else {
                        null
                    },
                )
            }

            "shareFiles" -> {
                val paths = call.argument<List<*>>("filePaths")
                    ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
                    ?: emptyList()
                val mimeType = call.argument<String>("mimeType") ?: "image/*"
                val text = call.argument<String>("text")
                result.success(shareHelper.shareFiles(paths, mimeType, text))
            }

            "setKeepScreenOn" -> {
                val keepOn = call.argument<Boolean>("enabled") ?: false
                val currentActivity = activity
                if (currentActivity != null) {
                    mainHandler.post {
                        try {
                            if (keepOn) {
                                currentActivity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                currentActivity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        } catch (_: Exception) {
                        }
                    }
                }
                result.success(true)
            }

            "nativeMultipartUpload" -> {
                val uploadId = call.argument<String>("uploadId") ?: UUID.randomUUID().toString()
                val url = call.argument<String>("url") ?: ""
                val filePath = call.argument<String>("filePath") ?: ""
                val fieldName = call.argument<String>("fieldName") ?: "file"
                val filename = call.argument<String>("filename") ?: "photo.jpg"
                val mimeType = call.argument<String>("mimeType") ?: "image/jpeg"
                val rawFields = call.argument<Map<*, *>>("extraFields")
                val extraFields = linkedMapOf<String, String>()
                if (rawFields != null) {
                    for ((k, v) in rawFields) {
                        if (k != null && v != null) {
                            extraFields[k.toString()] = v.toString()
                        }
                    }
                }
                val preferCellular = call.argument<Boolean>("preferCellular") ?: false
                val connectTimeoutMs = call.argument<Number>("connectTimeoutMs")?.toInt() ?: 6_000
                val readTimeoutMs = call.argument<Number>("readTimeoutMs")?.toInt() ?: 60_000
                nativeUploader.uploadAsync(
                    uploadId = uploadId,
                    urlString = url,
                    filePath = filePath,
                    fieldName = fieldName,
                    filename = filename,
                    mimeType = mimeType,
                    extraFields = extraFields,
                    preferCellular = preferCellular,
                    connectTimeoutMs = connectTimeoutMs,
                    readTimeoutMs = readTimeoutMs,
                ) { payload ->
                    replyMain(result, payload)
                }
            }

            "cancelNativeUpload" -> {
                val uploadId = call.argument<String>("uploadId") ?: ""
                if (uploadId.isNotEmpty()) {
                    nativeUploader.cancelUpload(uploadId)
                }
                result.success(null)
            }

            "getLocalIpAddress" -> {
                result.success(findLocalIpv4Address())
            }

            "getLocalNetworkInfo" -> {
                result.success(findLocalNetworkInfo())
            }

            "openHotspotSettings" -> {
                result.success(openHotspotSettings())
            }

            "saveToGallery" -> {
                val filePath = call.argument<String>("filePath") ?: ""
                val filename = call.argument<String>("filename") ?: ""
                val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                val albumName = call.argument<String>("albumName") ?: "ShutterDrop"
                val capturedAtMillis = (call.argument<Number>("capturedAtMillis"))?.toLong()
                ioExecutor.execute {
                    val ok = mediaSaver.save(
                        filePath = filePath,
                        filename = filename,
                        mimeType = mimeType,
                        albumName = albumName,
                        capturedAtMillis = capturedAtMillis,
                    )
                    replyMain(result, ok)
                }
            }

            "openPendingMediaStoreWrite" -> {
                val filename = call.argument<String>("filename") ?: ""
                val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                val albumName = call.argument<String>("albumName") ?: "ShutterDrop"
                val capturedAtMillis = (call.argument<Number>("capturedAtMillis"))?.toLong()
                ioExecutor.execute {
                    val payload = mediaSaver.openPendingWriteFd(
                        filename = filename,
                        mimeType = mimeType,
                        albumName = albumName,
                        capturedAtMillis = capturedAtMillis,
                    )
                    replyMain(result, payload)
                }
            }

            "commitPendingMediaStoreWrite" -> {
                val uri = call.argument<String>("uri") ?: ""
                val capturedAtMillis = (call.argument<Number>("capturedAtMillis"))?.toLong()
                val isRaw = call.argument<Boolean>("isRaw") ?: false
                ioExecutor.execute {
                    val ok = mediaSaver.commitPendingWrite(
                        uriString = uri,
                        capturedAtMillis = capturedAtMillis,
                        isRaw = isRaw,
                    )
                    replyMain(result, ok)
                }
            }

            "abortPendingMediaStoreWrite" -> {
                val uri = call.argument<String>("uri") ?: ""
                ioExecutor.execute {
                    mediaSaver.abortPendingWrite(uri)
                    replyMain(result, null)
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
                val serviceUuid = call.argument<String>("serviceUuid")
                val deepSleepWakePulse = call.argument<Boolean>("deepSleepWakePulse") ?: false
                bleManager.connect(
                    deviceId = deviceId,
                    requiredServiceUuid = serviceUuid,
                    deepSleepWakePulse = deepSleepWakePulse,
                ) { ok -> replyMain(result, ok) }
            }

            "bleDisconnect" -> {
                bleManager.disconnect { replyMain(result, null) }
            }

            "bleWriteCharacteristic" -> {
                val charUuid = call.argument<String>("characteristicUuid") ?: ""
                val bytes = extractByteArray(call.argument<Any>("bytes"))
                bleManager.writeCharacteristic(charUuid, bytes) { ok ->
                    replyMain(result, ok)
                }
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
                val rawBytes = call.argument<Any>("bytes")
                val bytes = if (rawBytes != null) extractByteArray(rawBytes) else null
                bleManager.triggerWifiWakeup(charUuid, bytes) { ok ->
                    replyMain(result, ok)
                }
            }

            "bleEnableSubscription" -> {
                val charUuid = call.argument<String>("characteristicUuid") ?: ""
                val indication = call.argument<Boolean>("indication") ?: false
                bleManager.enableSubscription(charUuid, indication) { ok ->
                    replyMain(result, ok)
                }
            }

            "bleCreateBond" -> {
                val deviceId = call.argument<String>("deviceId") ?: ""
                result.success(bleManager.createBond(deviceId))
            }

            "bleHasClassicCameraBond" -> {
                val cameraName = call.argument<String>("cameraName") ?: ""
                val serverDeviceName = call.argument<String>("serverDeviceName")
                val fallbackName = call.argument<String>("fallbackName")
                result.success(
                    bleManager.hasClassicCameraBond(
                        cameraName = cameraName,
                        serverDeviceName = serverDeviceName,
                        fallbackName = fallbackName,
                    ),
                )
            }

            "blePairClassicCamera" -> {
                val cameraName = call.argument<String>("cameraName") ?: ""
                val serverDeviceName = call.argument<String>("serverDeviceName")
                val timeoutMs = call.argument<Number>("timeoutMs")?.toLong() ?: 45_000L
                val forceRebond = call.argument<Boolean>("forceRebond") ?: false
                bleManager.pairClassicCamera(
                    cameraName = cameraName,
                    serverDeviceName = serverDeviceName,
                    timeoutMs = timeoutMs,
                    forceRebond = forceRebond,
                ) { ok ->
                    replyMain(result, ok)
                }
            }

            "pickTextFile", "pickBinaryFile" -> {
                val currentActivity = activity
                if (currentActivity == null ||
                    pendingFilePickResult != null ||
                    pendingLocalMediaPickResult != null
                ) {
                    result.success(null)
                    return
                }
                pendingFilePickBinary = call.method == "pickBinaryFile"
                pendingFilePickResult = result
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                }
                try {
                    currentActivity.startActivityForResult(intent, FILE_PICK_REQ_CODE)
                } catch (_: Exception) {
                    pendingFilePickResult = null
                    pendingFilePickBinary = false
                    result.success(null)
                }
            }

            "pickLocalMediaFile" -> {
                val currentActivity = activity
                if (currentActivity == null ||
                    pendingFilePickResult != null ||
                    pendingLocalMediaPickResult != null
                ) {
                    result.success(null)
                    return
                }
                val preferGallery = call.argument<Boolean>("preferGallery") ?: true
                pendingLocalMediaPickResult = result
                val needsMediaLocPerm = preferGallery &&
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                    ContextCompat.checkSelfPermission(
                        context,
                        Manifest.permission.ACCESS_MEDIA_LOCATION,
                    ) != PackageManager.PERMISSION_GRANTED
                if (needsMediaLocPerm) {
                    try {
                        ActivityCompat.requestPermissions(
                            currentActivity,
                            arrayOf(Manifest.permission.ACCESS_MEDIA_LOCATION),
                            MEDIA_LOCATION_PERMISSION_REQ_CODE,
                        )
                        return
                    } catch (_: Exception) {
                        // Degrade gracefully and launch gallery picker below.
                    }
                }
                val launched = launchLocalMediaPicker(currentActivity, preferGallery)
                if (!launched) {
                    pendingLocalMediaPickResult = null
                    result.success(null)
                }
            }

            "getTempDirectory" -> {
                result.success(context.cacheDir.absolutePath)
            }

            "getAvailableStorageBytes" -> {
                val available = try {
                    StatFs(context.cacheDir.absolutePath).availableBytes
                } catch (_: Exception) {
                    null
                }
                result.success(available)
            }

            "getDevicePlatformInfo" -> {
                // Intentionally excludes Settings.Global.DEVICE_NAME (often contains real user name).
                result.success(
                    mapOf(
                        "os" to "Android",
                        "release" to (Build.VERSION.RELEASE ?: ""),
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "manufacturer" to (Build.MANUFACTURER ?: ""),
                        "model" to (Build.MODEL ?: ""),
                    ),
                )
            }

            "stampJpegExif" -> {
                val filePath = call.argument<String>("filePath") ?: ""
                val dateTimeOriginal = call.argument<String>("dateTimeOriginal")
                val make = call.argument<String>("make")
                val model = call.argument<String>("model")
                val lensModel = call.argument<String>("lensModel")
                val focalLength = call.argument<String>("focalLength")
                val aperture = call.argument<String>("aperture")
                val shutterSpeed = call.argument<String>("shutterSpeed")
                val iso = call.argument<Number>("iso")?.toInt()
                val stripGps = call.argument<Boolean>("stripGps") ?: false
                imageExecutor.execute {
                    val ok = NativeImageCompressor.stampBasicExif(
                        filePath = filePath,
                        dateTimeOriginal = dateTimeOriginal,
                        make = make,
                        model = model,
                        lensModel = lensModel,
                        focalLength = focalLength,
                        aperture = aperture,
                        shutterSpeed = shutterSpeed,
                        iso = iso,
                        stripGps = stripGps,
                    )
                    replyMain(result, ok)
                }
            }

            "getStringList" -> {
                val key = call.argument<String>("key") ?: ""
                result.success(loadStringList(key))
            }

            "setStringList" -> {
                val key = call.argument<String>("key") ?: ""
                val values = call.argument<List<String>>("values") ?: emptyList()
                saveStringList(key, values)
                result.success(null)
            }

            "encodeJpeg" -> {
                val bytes = extractByteArray(call.argument<Any>("bytes"))
                if (bytes.isEmpty()) {
                    result.success(null)
                    return
                }
                val maxEdge = call.argument<Number>("maxEdge")?.toInt() ?: 2048
                val quality = call.argument<Number>("quality")?.toInt() ?: 88
                val skipReencodeMaxBytes =
                    call.argument<Number>("skipReencodeMaxBytes")?.toInt() ?: (550 * 1024)
                val stripGps = call.argument<Boolean>("stripGps") ?: true
                val preserveSafeExif = call.argument<Boolean>("preserveSafeExif") ?: true
                val scratchDir = File(context.cacheDir, "exif_scratch")
                imageExecutor.execute {
                    val encoded = try {
                        NativeImageCompressor.encodeJpeg(
                            sourceBytes = bytes,
                            maxEdge = maxEdge,
                            quality = quality,
                            skipReencodeMaxBytes = skipReencodeMaxBytes,
                            stripGps = stripGps,
                            preserveSafeExif = preserveSafeExif,
                            scratchDir = scratchDir,
                        )
                    } catch (_: Exception) {
                        null
                    }
                    replyMain(result, encoded)
                }
            }

            "encodeJpegFile" -> {
                val inputPath = call.argument<String>("inputPath") ?: ""
                val outputPath = call.argument<String>("outputPath") ?: ""
                if (inputPath.isEmpty() || outputPath.isEmpty()) {
                    result.success(false)
                    return
                }
                val maxEdge = call.argument<Number>("maxEdge")?.toInt() ?: 2048
                val quality = call.argument<Number>("quality")?.toInt() ?: 88
                val skipReencodeMaxBytes =
                    call.argument<Number>("skipReencodeMaxBytes")?.toInt() ?: (550 * 1024)
                val stripGps = call.argument<Boolean>("stripGps") ?: true
                val preserveSafeExif = call.argument<Boolean>("preserveSafeExif") ?: true
                imageExecutor.execute {
                    val ok = try {
                        NativeImageCompressor.encodeJpegFile(
                            inputPath = inputPath,
                            outputPath = outputPath,
                            maxEdge = maxEdge,
                            quality = quality,
                            skipReencodeMaxBytes = skipReencodeMaxBytes,
                            stripGps = stripGps,
                            preserveSafeExif = preserveSafeExif,
                        )
                    } catch (_: Exception) {
                        false
                    }
                    replyMain(result, ok)
                }
            }

            else -> result.notImplemented()
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addActivityResultListener(this)
        binding.addRequestPermissionsResultListener(this)
        binding.addOnNewIntentListener(this)
        consumeServiceActionFromIntent(binding.activity.intent)
        handleUsbAttachIntent(binding.activity.intent)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding = null
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding = null
        activity = null
    }

    override fun onNewIntent(intent: Intent): Boolean {
        consumeServiceActionFromIntent(intent)
        handleUsbAttachIntent(intent)
        return false
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode == MEDIA_LOCATION_PERMISSION_REQ_CODE) {
            val currentActivity = activity
            val pending = pendingLocalMediaPickResult
            if (pending != null) {
                val launched = currentActivity != null &&
                    launchLocalMediaPicker(currentActivity, preferGallery = true)
                if (!launched) {
                    pendingLocalMediaPickResult = null
                    pending.success(null)
                }
            }
            return true
        }
        if (requestCode != BLE_PERMISSION_REQ_CODE &&
            requestCode != LOCATION_PERMISSION_REQ_CODE &&
            requestCode != NOTIFICATION_PERMISSION_REQ_CODE &&
            requestCode != HOTSPOT_PERMISSION_REQ_CODE
        ) {
            return false
        }
        val waiters = pendingPermissionResults.remove(requestCode) ?: return true
        val granted = when (requestCode) {
            BLE_PERMISSION_REQ_CODE, NOTIFICATION_PERMISSION_REQ_CODE, HOTSPOT_PERMISSION_REQ_CODE ->
                grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            LOCATION_PERMISSION_REQ_CODE ->
                grantResults.any { it == PackageManager.PERMISSION_GRANTED }
            else -> false
        }
        for (waiter in waiters) {
            waiter.success(granted)
        }
        return true
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == LOCAL_MEDIA_PICK_REQ_CODE) {
            val pending = pendingLocalMediaPickResult
            pendingLocalMediaPickResult = null
            if (pending == null) return true

            val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                pending.success(null)
                return true
            }

            ioExecutor.execute {
                var outFile: File? = null
                try {
                    val filename = resolvePickedMediaFilename(uri)
                    val cacheDir = File(context.cacheDir, "picked_raw").apply { mkdirs() }
                    pruneStalePickedFiles(cacheDir)
                    val uniquePrefix = "${System.currentTimeMillis()}_${UUID.randomUUID().toString().take(8)}"
                    val targetFile = File(cacheDir, "${uniquePrefix}_$filename")
                    outFile = targetFile

                    val openUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        try {
                            MediaStore.setRequireOriginal(uri)
                        } catch (_: Exception) {
                            uri
                        }
                    } else {
                        uri
                    }
                    val inputStream = try {
                        context.contentResolver.openInputStream(openUri)
                    } catch (_: SecurityException) {
                        if (openUri !== uri) {
                            context.contentResolver.openInputStream(uri)
                        } else {
                            null
                        }
                    }
                    val writtenBytes = inputStream?.use { input ->
                        copyStreamWithLimit(
                            input = input,
                            outputFile = targetFile,
                            maxBytes = MAX_LOCAL_MEDIA_FILE_BYTES,
                            bufferSize = FILE_COPY_BUFFER_BYTES,
                        )
                    }

                    if (writtenBytes == null || writtenBytes <= 0L) {
                        targetFile.delete()
                        replyMain(pending, null)
                    } else {
                        replyMain(
                            pending,
                            mapOf(
                                "filePath" to targetFile.absolutePath,
                                "filename" to filename,
                                "sizeBytes" to writtenBytes,
                            ),
                        )
                    }
                } catch (_: Exception) {
                    outFile?.delete()
                    replyMain(pending, null)
                }
            }
            return true
        }

        if (requestCode != FILE_PICK_REQ_CODE) return false
        val pending = pendingFilePickResult
        val isBinary = pendingFilePickBinary
        pendingFilePickResult = null
        pendingFilePickBinary = false
        if (pending == null) return true

        val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri == null) {
            pending.success(null)
            return true
        }

        ioExecutor.execute {
            try {
                val filename = resolveDisplayName(uri) ?: "custom.np3"
                val bytes = context.contentResolver.openInputStream(uri)?.use { stream ->
                    val raw = stream.readBytes()
                    if (raw.size > MAX_TEXT_FILE_BYTES) null else raw
                }
                if (bytes == null) {
                    replyMain(pending, null)
                } else if (isBinary) {
                    replyMain(pending, mapOf("filename" to filename, "bytes" to bytes))
                } else {
                    replyMain(
                        pending,
                        mapOf("filename" to filename, "content" to String(bytes, Charsets.UTF_8)),
                    )
                }
            } catch (_: Exception) {
                replyMain(pending, null)
            }
        }
        return true
    }

    private fun requestRuntimePermissions(
        requestCode: Int,
        permissions: Array<String>,
        requireAll: Boolean,
        result: MethodChannel.Result,
    ) {
        val alreadyGranted = if (requireAll) {
            permissions.all {
                ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
            }
        } else {
            permissions.any {
                ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
            }
        }
        if (alreadyGranted) {
            result.success(true)
            return
        }
        val currentActivity = activity
        if (currentActivity == null) {
            result.success(false)
            return
        }
        val waiters = pendingPermissionResults.getOrPut(requestCode) { mutableListOf() }
        val shouldDispatch = waiters.isEmpty()
        waiters.add(result)
        if (shouldDispatch) {
            try {
                ActivityCompat.requestPermissions(currentActivity, permissions, requestCode)
            } catch (_: Exception) {
                val failedWaiters = pendingPermissionResults.remove(requestCode) ?: emptyList()
                for (waiter in failedWaiters) {
                    waiter.success(false)
                }
            }
        }
    }

    private fun loadStringList(key: String): List<String> {
        if (key.isEmpty()) return emptyList()
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val rawJson = try {
            prefs.getString(key, null)
        } catch (_: ClassCastException) {
            null
        }
        if (rawJson != null) {
            return try {
                val array = JSONArray(rawJson)
                List(array.length()) { index -> array.optString(index, "") }
            } catch (_: Exception) {
                emptyList()
            }
        }
        val legacySet = try {
            prefs.getStringSet(key, null)
        } catch (_: ClassCastException) {
            null
        }
        return legacySet?.toList() ?: emptyList()
    }

    private fun saveStringList(key: String, values: List<String>) {
        if (key.isEmpty()) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val array = JSONArray()
        for (value in values) {
            array.put(value)
        }
        prefs.edit().putString(key, array.toString()).apply()
    }

    private fun launchLocalMediaPicker(
        currentActivity: Activity,
        preferGallery: Boolean,
    ): Boolean {
        if (preferGallery) {
            val galleryIntent = Intent(Intent.ACTION_PICK).apply {
                setDataAndType(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, "image/*")
            }
            try {
                currentActivity.startActivityForResult(galleryIntent, LOCAL_MEDIA_PICK_REQ_CODE)
                return true
            } catch (_: ActivityNotFoundException) {
                // Fall back to ACTION_GET_CONTENT image/* below.
            } catch (_: Exception) {
                // Fall back to ACTION_GET_CONTENT image/* below.
            }

            val fallbackIntent = Intent(Intent.ACTION_GET_CONTENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
            }
            return try {
                currentActivity.startActivityForResult(fallbackIntent, LOCAL_MEDIA_PICK_REQ_CODE)
                true
            } catch (_: Exception) {
                false
            }
        }

        val documentIntent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        return try {
            currentActivity.startActivityForResult(documentIntent, LOCAL_MEDIA_PICK_REQ_CODE)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun resolvePickedMediaFilename(uri: Uri): String {
        val rawDisplayName = resolveDisplayName(uri)
        val mimeType = try {
            context.contentResolver.getType(uri)
        } catch (_: Exception) {
            null
        }
        val inferredExt = if (!mimeType.isNullOrBlank()) {
            MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)?.trim()?.lowercase()
        } else {
            null
        }
        if (rawDisplayName.isNullOrBlank()) {
            return if (!inferredExt.isNullOrBlank()) {
                "picked_media.$inferredExt"
            } else {
                "picked_media.bin"
            }
        }
        val sanitized = sanitizePickedFilename(rawDisplayName)
        return if (!sanitized.contains('.') && !inferredExt.isNullOrBlank()) {
            "$sanitized.$inferredExt"
        } else {
            sanitized
        }
    }

    private fun pruneStalePickedFiles(cacheDir: File) {
        try {
            val cutoffMs = System.currentTimeMillis() - STALE_PICKED_FILE_AGE_MS
            val files = cacheDir.listFiles() ?: return
            for (file in files) {
                if (file.isFile && file.lastModified() < cutoffMs) {
                    file.delete()
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun resolveDisplayName(uri: Uri): String? {
        return try {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            uri.lastPathSegment
        }
    }

    private fun registerUsbHotplugReceiver() {
        if (usbHotplugReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val action = intent?.action ?: return
                val device = extractUsbDevice(intent) ?: return
                val isStillImage = AndroidUsbBulkChannel.findStillImageInterface(device) != null
                when (action) {
                    UsbManager.ACTION_USB_DEVICE_ATTACHED -> {
                        if (!isStillImage) return
                        emitEvent(
                            mapOf(
                                "type" to "usb_attached",
                                "deviceId" to device.deviceName,
                                "vendorId" to device.vendorId,
                                "productId" to device.productId,
                                "productName" to (device.productName ?: inferVendorName(device.vendorId)),
                            ),
                        )
                    }

                    UsbManager.ACTION_USB_DEVICE_DETACHED -> {
                        val wasActive = activeUsbDeviceName != null &&
                            activeUsbDeviceName == device.deviceName
                        if (wasActive) {
                            closeUsbNonBlocking()
                        }
                        if (wasActive || isStillImage) {
                            emitEvent(
                                mapOf(
                                    "type" to "usb_detached",
                                    "deviceId" to device.deviceName,
                                    "vendorId" to device.vendorId,
                                    "productId" to device.productId,
                                    "wasActiveSession" to wasActive,
                                ),
                            )
                        }
                    }
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        try {
            ContextCompat.registerReceiver(
                context,
                receiver,
                filter,
                ContextCompat.RECEIVER_EXPORTED,
            )
            usbHotplugReceiver = receiver
        } catch (_: Exception) {
        }
    }

    private fun unregisterUsbHotplugReceiver() {
        val receiver = usbHotplugReceiver ?: return
        usbHotplugReceiver = null
        try {
            context.unregisterReceiver(receiver)
        } catch (_: Exception) {
        }
    }

    private fun handleUsbAttachIntent(intent: Intent?) {
        if (intent?.action != UsbManager.ACTION_USB_DEVICE_ATTACHED) return
        val device = extractUsbDevice(intent) ?: return
        if (AndroidUsbBulkChannel.findStillImageInterface(device) == null) return
        emitEvent(
            mapOf(
                "type" to "usb_attached",
                "deviceId" to device.deviceName,
                "vendorId" to device.vendorId,
                "productId" to device.productId,
                "productName" to (device.productName ?: inferVendorName(device.vendorId)),
            ),
        )
    }

    @Suppress("DEPRECATION")
    private fun extractUsbDevice(intent: Intent): UsbDevice? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
        } else {
            intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
        }
    }

    private fun closeUsb() {
        val proto = usbProtocol
        val ch = usbChannel
        usbProtocol = null
        usbChannel = null
        activeUsbDeviceName = null
        try {
            proto?.closeSession()
        } catch (_: Exception) {
        }
        try {
            ch?.close()
        } catch (_: Exception) {
        }
    }

    /**
     * Non-blocking emergency USB teardown safe to call on the main thread (onDetachedFromEngine,
     * USB hot-unplug, or executor fallback): signals transfer cancellation and closes the raw
     * UsbDeviceConnection without acquiring UsbPtpProtocol's internal monitor lock.
     */
    private fun closeUsbNonBlocking() {
        val proto = usbProtocol
        val ch = usbChannel
        usbProtocol = null
        usbChannel = null
        activeUsbDeviceName = null
        proto?.cancelActiveTransfer()
        try {
            ch?.close()
        } catch (_: Exception) {
        }
    }

    private fun findLocalIpv4Address(): String? {
        return findLocalNetworkInfo()["ip"] as? String
    }

    private fun findLocalNetworkInfo(): Map<String, Any?> {
        // Prefer an active SoftAP/hotspot interface (non-client RFC1918 IPv4) on DBS phones
        // where `wlan0` is connected to venue Wi-Fi while hotspot runs on `wlan1`/`ap0`/`swlan0`.
        val hotspotAp = try {
            hotspotManager.detectActiveHotspotGatewayIp()
        } catch (_: Exception) {
            null
        }
        if (hotspotAp != null) {
            return mapOf(
                "ip" to hotspotAp.ip,
                "interfaceName" to hotspotAp.interfaceName,
                "kind" to "hotspot",
            )
        }
        return try {
            val interfaces = NetworkInterface.getNetworkInterfaces()
                ?: return mapOf("ip" to null, "interfaceName" to null, "kind" to "other")
            var bestIp: String? = null
            var bestInterfaceName: String? = null
            var bestScore = 0
            for (intf in interfaces) {
                if (!intf.isUp || intf.isLoopback) continue
                val intfName = intf.name ?: continue
                for (addr in intf.inetAddresses) {
                    if (addr !is Inet4Address) continue
                    if (addr.isLoopbackAddress || addr.isLinkLocalAddress || addr.isAnyLocalAddress) continue
                    val host = addr.hostAddress ?: continue
                    if (host.startsWith("127.") || host.startsWith("169.254.")) continue
                    val score = rankInterfaceScore(intfName, addr.isSiteLocalAddress)
                    if (score > bestScore) {
                        bestScore = score
                        bestIp = host
                        bestInterfaceName = intfName
                    }
                }
            }
            mapOf(
                "ip" to bestIp,
                "interfaceName" to bestInterfaceName,
                "kind" to classifyInterfaceKind(bestInterfaceName),
            )
        } catch (_: Exception) {
            mapOf("ip" to null, "interfaceName" to null, "kind" to "other")
        }
    }

    private fun openHotspotSettings(): Boolean {
        val host: Context = activity ?: context
        val intents = listOf(
            Intent(Intent.ACTION_MAIN).apply {
                setClassName("com.android.settings", "com.android.settings.TetherSettings")
            },
            Intent(Settings.ACTION_WIRELESS_SETTINGS),
            Intent(Settings.ACTION_WIFI_SETTINGS),
        )
        for (intent in intents) {
            try {
                if (activity == null) {
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                host.startActivity(intent)
                return true
            } catch (_: Exception) {
                // Fall back to next settings destination.
            }
        }
        return false
    }

    private fun openExternalUrl(url: String): Boolean {
        if (!url.startsWith("https://") && !url.startsWith("http://")) {
            return false
        }
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
                if (activity == null) {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            }
            val host = activity ?: context
            host.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun readAppVersionName(): String? {
        return try {
            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.packageManager.getPackageInfo(
                    context.packageName,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                context.packageManager.getPackageInfo(context.packageName, 0)
            }
            pkgInfo.versionName
        } catch (_: Exception) {
            null
        }
    }

    private fun readSystemHttpProxy(): String? {
        try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            val proxy = cm?.defaultProxy
            val host = proxy?.host?.trim().orEmpty()
            val port = proxy?.port ?: -1
            if (host.isNotEmpty() && port in 1..65535) {
                return "$host:$port"
            }
            if (cm != null) {
                @Suppress("DEPRECATION")
                val candidates = cm.allNetworks.toMutableList()
                cm.activeNetwork?.let { active ->
                    if (!candidates.contains(active)) {
                        candidates.add(active)
                    }
                }
                for (network in candidates) {
                    val caps = cm.getNetworkCapabilities(network) ?: continue
                    if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                    val vpnProxy = cm.getLinkProperties(network)?.httpProxy ?: continue
                    val vpnHost = vpnProxy.host?.trim().orEmpty()
                    val vpnPort = vpnProxy.port
                    if (vpnHost.isNotEmpty() && vpnPort in 1..65535) {
                        return "$vpnHost:$vpnPort"
                    }
                }
            }
        } catch (_: Exception) {
        }
        try {
            val propHost = System.getProperty("http.proxyHost")?.trim().orEmpty()
            val propPort = System.getProperty("http.proxyPort")?.trim()?.toIntOrNull() ?: -1
            if (propHost.isNotEmpty() && propPort in 1..65535) {
                return "$propHost:$propPort"
            }
        } catch (_: Exception) {
        }
        try {
            val global = Settings.Global.getString(
                context.contentResolver,
                Settings.Global.HTTP_PROXY,
            )?.trim().orEmpty()
            if (global.isNotEmpty() && global != ":0" && global.contains(':')) {
                return global
            }
        } catch (_: Exception) {
        }
        return null
    }

    private fun extractByteArray(raw: Any?): ByteArray = when (raw) {
        is ByteArray -> raw
        is List<*> -> ByteArray(raw.size) { index ->
            (raw[index] as? Number)?.toByte() ?: 0
        }
        else -> ByteArray(0)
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
